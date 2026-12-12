import { chmod, mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import lockfile from 'proper-lockfile';

export async function privateDirectory(directory) {
  await mkdir(directory, { recursive: true, mode: 0o700 });
  await chmod(directory, 0o700);
}

export async function readState(directory, name) {
  try { return JSON.parse(await readFile(join(directory, name), 'utf8')); }
  catch (error) {
    if (error.code === 'ENOENT') return null;
    throw new Error('Could not read Grid private state. Check its permissions and integrity.');
  }
}

export async function writeState(directory, name, value, { expectedId } = {}) {
  await privateDirectory(directory);
  const release = await lockfile.lock(join(directory, name), { realpath: false, retries: 3 });
  try {
    if (expectedId !== undefined && (await readState(directory, name))?.id !== expectedId) return;
    const temporary = join(directory, `.${name}.${randomUUID()}`);
    await writeFile(temporary, JSON.stringify(value), { mode: 0o600, flag: 'wx' });
    await rename(temporary, join(directory, name));
  } finally { await release(); }
}

export function secureUrl(value) {
  const url = new URL(value);
  if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash) {
    throw new Error('Grid requires an HTTPS server URL without credentials.');
  }
  return url.href.replace(/\/$/, '');
}

export async function discoverAgentApi(homeserver, fetcher = fetch) {
  const server = new URL(secureUrl(homeserver));
  if (server.pathname !== '/') throw new Error('Use the HTTPS client homeserver address without a path.');
  const base = server.origin + '/_grid/v1';
  const response = await fetcher(base + '/capabilities', {
    redirect: 'error', signal: AbortSignal.timeout(15000),
  });
  if (!response.ok) throw new Error('This homeserver does not have Grid Backend agent support.');
  const capabilities = await response.json();
  if (capabilities.version !== 1 || capabilities.modules?.agents?.version !== 1) {
    throw new Error('This homeserver uses an unsupported Grid agent API.');
  }
  if (!capabilities.modules.agents.enabled) throw new Error('Agent linking is disabled by this server’s operator.');
  return base;
}

export async function request(base, path, body) {
  const response = await fetch(secureUrl(base) + path, {
    method: 'POST', redirect: 'error', signal: AbortSignal.timeout(15000),
    headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  });
  if (!response.ok) throw new Error(`Grid request failed (${response.status}). Retry or scan a new code.`);
  try { return await response.json(); }
  catch { throw new Error('Grid returned an unreadable response. Please retry.'); }
}

// Read only the paired owner's decrypted location. Never pass arbitrary Matrix
// message text into an agent prompt, and never let an old retry replace a new fix.
export function locationFromEvent(session, roomId, event, previous, now = Date.now()) {
  const c = event.content;
  if (roomId !== session.room_id || event.sender !== session.owner_user_id ||
      event.type !== 'm.room.message' || c?.msgtype !== 'm.location') return null;
  const match = /^geo:(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)(?:;u=\d+(?:\.\d+)?)?$/.exec(c.geo_uri);
  const captured = Date.parse(c.captured_at);
  const accuracy = c.accuracy;
  if (!match || !Number.isFinite(captured) || captured > now + 60000 ||
      captured < Date.parse(session.approved_at) ||
      typeof accuracy !== 'number' || !Number.isFinite(accuracy) || accuracy < 0 || accuracy > 100) return null;
  const latitude = Number(match[1]), longitude = Number(match[2]);
  if (Math.abs(latitude) > 90 || Math.abs(longitude) > 180 ||
      (previous && captured <= Date.parse(previous.captured_at))) return null;
  return { latitude, longitude, accuracy_m: accuracy, captured_at: new Date(captured).toISOString(),
    received_at: new Date(now).toISOString() };
}

export async function getLocation(directory, call = request, now = Date.now()) {
  const session = await readState(directory, 'session.json');
  if (!session) return { status: 'not_linked', message: 'Run openclaw grid connect and approve in Grid.' };
  let status;
  try { status = await call(session.auth_url, `/agents/${session.id}/status`, { secret: session.secret }); }
  catch { return { status: 'unavailable', message: 'Could not verify Grid sharing permission.' }; }
  if (status.state !== 'active' || !status.sharing_enabled) {
    return { status: status.state === 'active' ? 'paused' : status.state };
  }
  const cached = await readState(directory, 'location.json');
  if (!cached || cached.id !== session.id) return { status: 'waiting_for_location' };
  const age = Math.max(0, Math.floor((now - Date.parse(cached.location.captured_at)) / 1000));
  return { status: 'last_known', ...cached.location, age_seconds: age, stale: age > 300 };
}
