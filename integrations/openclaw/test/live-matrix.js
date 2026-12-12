// Opt-in real Synapse + Grid API interop check. Fixtures contain synthetic users.
// Run in its own process because the native SDK owns long-lived crypto handles.
import assert from 'node:assert/strict';
import { fork, execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import { MatrixClient, SimpleFsStorageProvider, RustSdkCryptoStorageProvider, LogService } from '@vector-im/matrix-bot-sdk';
import { connect } from '../index.js';
import { getLocation, readState } from '../state.js';

LogService.setLogger({ trace() {}, debug() {}, info() {}, warn() {}, error() {} });
const fixture = JSON.parse(await readFile(process.env.GRID_AGENT_TEST_FIXTURE, 'utf8'));
const directory = await mkdtemp(join(tmpdir(), 'grid-agent-live-'));
const phone = new MatrixClient(fixture.homeserver, fixture.owner.access_token,
  new SimpleFsStorageProvider(join(directory, 'phone-sync.json')),
  new RustSdkCryptoStorageProvider(join(directory, 'phone-crypto'), 0));
const botDir = join(directory, 'bot');
let worker, stage = 'start', originalConfig;
const configPath = process.env.GRID_AGENT_TEST_CONFIG;
const project = process.env.GRID_AGENT_TEST_PROJECT;
async function toggleAgents(enabled) {
  assert.match(project, /^grid-(backend-test|public-tests)$/);
  const config = JSON.parse(await readFile(configPath, 'utf8'));
  assert.ok(config.server_name.endsWith('.test'));
  originalConfig ??= { ...config };
  await writeFile(configPath, JSON.stringify({ ...config, agents_enabled: enabled }), { mode: 0o600 });
  execFileSync('docker', ['compose', '-p', project, '-f', resolve(dirname(configPath), '../compose.yaml'), 'restart', 'grid-api'], { stdio: 'ignore' });
  await until(async () => {
    try {
      const r = await fetch(fixture.auth_url + '/capabilities');
      return r.ok && (await r.json()).modules.agents.enabled === enabled;
    } catch { return false; }
  }, 'operator toggle');
}

async function api(method, path, body) {
  const result = await fetch(fixture.auth_url + path, { method,
    headers: { Authorization: `Bearer ${fixture.owner.access_token}`, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined });
  assert.equal(result.status, 200, `${method} ${path} returned ${result.status}`);
  return result.json();
}

async function until(check, label) {
  for (let attempt = 0; attempt < 60; attempt++) {
    const result = await check();
    if (result) return result;
    await delay(500);
  }
  throw new Error(`Timed out: ${label}`);
}

function startWorker() {
  worker = fork(fileURLToPath(new URL('../worker.js', import.meta.url)), [botDir], { stdio: 'ignore' });
}

async function stopWorker() {
  if (worker?.exitCode === null && worker.signalCode === null) {
    const done = once(worker, 'exit');
    worker.kill();
    await done;
  }
}

try {
  await phone.start();
  let id;
  const connecting = connect(botDir, fixture.auth_url, 'Integration test agent', (text) => {
    id ??= /grid-agent:\/\/pair\/([a-f0-9]{32})/.exec(text)?.[1];
  });
  // Attach a handler immediately so a fixture failure cannot mask the real error.
  connecting.catch(() => {});
  await until(() => id, 'pairing code');
  stage = 'approve and create room';
  const preview = await api('GET', `/agent-pairings/${id}`);
  assert.equal(preview.state, 'pending');
  const agent = await api('POST', `/agent-pairings/${id}/approve`);
  const ownerId = fixture.owner.user_id;
  const roomId = await phone.createRoom({ name: `Grid:Direct:${ownerId}:${agent.agent_user_id}`,
    room_version: '11', creation_content: { 'm.federate': false },
    preset: 'private_chat', is_direct: true, invite: [agent.agent_user_id],
    power_level_content_override: { users: { [ownerId]: 100, [agent.agent_user_id]: 0 },
      users_default: 0, events_default: 100, state_default: 100, invite: 100, kick: 100, ban: 100, redact: 100 },
    initial_state: [
      { type: 'm.room.encryption', state_key: '', content: { algorithm: 'm.megolm.v1.aes-sha2' } },
      { type: 'm.room.history_visibility', state_key: '', content: { history_visibility: 'joined' } },
      { type: 'app.mygrid.agent', state_key: '', content: { id, owner: ownerId, agent_user_id: agent.agent_user_id } },
    ],
  });
  await api('PUT', `/agents/${id}/room`, { room_id: roomId });
  stage = 'plugin joins and activates';
  await connecting;
  const session = await readState(botDir, 'session.json');
  assert.equal(session.user_id, agent.agent_user_id);
  assert.notEqual(session.access_token, fixture.owner.access_token);
  startWorker();
  await until(async () => (await phone.getJoinedRoomMembers(roomId)).length === 2, 'bot membership');
  await phone.crypto.onRoomJoin(roomId);
  stage = 'encrypted location';
  const captured = new Date().toISOString();
  const content = { msgtype: 'm.location', body: 'Location', geo_uri: 'geo:40.123,-73.456',
    accuracy: 8, captured_at: captured, timestamp: captured, gridv: 2 };
  // An old Grid client sends no envelope marker. Its normal contact broadcasts
  // must be rejected by Synapse even though the owner is a joined member.
  await assert.rejects(phone.sendMessage(roomId, content), error => error.statusCode === 403);
  const send = async (value) => {
    const encrypted = await phone.crypto.encryptRoomEvent(roomId, 'm.room.message', value);
    const result = await phone.doRequest('PUT',
      `/_matrix/client/v3/rooms/${encodeURIComponent(roomId)}/send/m.room.encrypted/${randomUUID()}`,
      null, { ...encrypted, 'app.mygrid.agent': id });
    return result.event_id;
  };
  const eventId = await send(content);
  const raw = await phone.doRequest('GET', `/_matrix/client/v3/rooms/${encodeURIComponent(roomId)}/event/${encodeURIComponent(eventId)}`);
  assert.equal(raw.type, 'm.room.encrypted');
  assert.equal(raw.content.geo_uri, undefined);
  let location = await until(async () => {
    const value = await getLocation(botDir);
    return value.status === 'last_known' && value;
  }, 'decrypted location');
  assert.equal(location.latitude, 40.123);
  assert.equal(location.longitude, -73.456);
  assert.equal(location.captured_at, captured);
  stage = 'pause and crypto restart';
  await api('PATCH', `/agents/${id}`, { sharing_enabled: false });
  assert.equal((await getLocation(botDir)).status, 'paused');
  await assert.rejects(send(content), error => error.statusCode === 403);
  await stopWorker();
  await api('PATCH', `/agents/${id}`, { sharing_enabled: true });
  startWorker();
  await delay(2000);
  const nextCapture = new Date().toISOString();
  await send({ msgtype: 'm.location', body: 'Location',
    geo_uri: 'geo:40.124,-73.457', accuracy: 9, captured_at: nextCapture, timestamp: nextCapture, gridv: 2 });
  location = await until(async () => {
    const value = await getLocation(botDir);
    return value.latitude === 40.124 && value;
  }, 'decryption after restart');
  assert.equal(location.captured_at, nextCapture);
  if (configPath && project) {
    stage = 'operator toggle';
    await toggleAgents(false);
    assert.equal((await getLocation(botDir)).status, 'paused');
    await assert.rejects(send(content), error => error.statusCode === 403);
    const blocked = await fetch(fixture.auth_url + '/agent-pairings', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ name: 'Disabled' }),
    });
    assert.equal(blocked.status, 503);
    await api('PATCH', `/agents/${id}`, { sharing_enabled: false });
    await toggleAgents(true);
    assert.equal((await getLocation(botDir)).status, 'paused', 'operator toggle must preserve individual pause');
    await api('PATCH', `/agents/${id}`, { sharing_enabled: true });
    assert.equal((await getLocation(botDir)).status, 'last_known');
    await toggleAgents(false); // Owners must still be able to remove links while disabled.
  }
  stage = 'revocation';
  await api('DELETE', `/agents/${id}`);
  assert.equal((await getLocation(botDir)).status, 'revoked');
  const rejected = await fetch(session.homeserver + '/_matrix/client/v3/account/whoami', {
    headers: { Authorization: `Bearer ${session.access_token}` } });
  assert.equal(rejected.status, 401, 'revoked Matrix token must fail');
  if (configPath && project) console.log('PASS: operator toggle denies sends/new pairing, preserves individual pause, and permits removal');
  console.log('PASS: QR pairing → approval → legacy sender blocked → encrypted update → server-enforced pause → crypto restart → revoke → old token rejected');
} catch (error) {
  console.error(`FAIL during ${stage}: ${error.message}`);
  process.exitCode = 1;
} finally {
  if (originalConfig) await toggleAgents(originalConfig.agents_enabled);
  await stopWorker();
  phone.stop();
  await rm(directory, { recursive: true, force: true });
  process.exit(process.exitCode ?? 0);
}
