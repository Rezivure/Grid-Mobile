import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import { MatrixClient, SimpleFsStorageProvider, RustSdkCryptoStorageProvider,
  LogService } from '@vector-im/matrix-bot-sdk';
import lockfile from 'proper-lockfile';
import { locationFromEvent, privateDirectory, readState, request, secureUrl, writeState } from './state.js';

// The SDK can log event bodies on errors. Keep these out of gateway/agent logs.
LogService.setLogger({ trace() {}, debug() {}, info() {}, warn() {}, error() {} });

export async function verifyRoom(client, session) {
  const [members, marker, encryption, power] = await Promise.all([
    client.getJoinedRoomMembers(session.room_id),
    client.getRoomStateEventContent(session.room_id, 'app.mygrid.agent', ''),
    client.getRoomStateEventContent(session.room_id, 'm.room.encryption', ''),
    client.getRoomStateEventContent(session.room_id, 'm.room.power_levels', ''),
  ]);
  const botPower = power.users?.[session.user_id] ?? power.users_default ?? 0;
  if (members.length !== 2 || !members.includes(session.owner_user_id) || !members.includes(session.user_id) ||
      marker.id !== session.id || marker.owner !== session.owner_user_id || marker.agent_user_id !== session.user_id ||
      encryption.algorithm !== 'm.megolm.v1.aes-sha2' ||
      botPower >= (power.invite ?? 0) || botPower >= (power.state_default ?? 50) ||
      botPower >= (power.events?.['m.room.encrypted'] ?? power.events_default ?? 0)) {
    throw new Error('Grid room does not match the approved connection.');
  }
}

export async function runWorker(directory) {
  await privateDirectory(directory);
  // Atomic directory lock with a heartbeat and crash recovery. In particular,
  // a CLI pairing process and the gateway must not share a live crypto store.
  let release;
  try { release = await lockfile.lock(directory, { stale: 15000, retries: 0 }); }
  catch (error) { if (error.code === 'ELOCKED') return; throw error; }
  let client, session;
  const stop = async () => { client?.stop(); await release(); process.exit(0); };
  process.once('SIGTERM', stop);
  process.once('SIGINT', stop);
  try {
  while (!session) {
    session = await readState(directory, 'session.json');
    if (!session) await delay(2000);
  }
  secureUrl(session.auth_url);
  secureUrl(session.homeserver);
  const permission = await request(session.auth_url, `/agents/${session.id}/status`, { secret: session.secret });
  if (['revoked', 'revoking'].includes(permission.state)) {
    await writeState(directory, 'location.json', null, { expectedId: session.id });
    await writeState(directory, 'session.json', null, { expectedId: session.id });
    return;
  }
  const cryptoDir = join(directory, session.id);
  await privateDirectory(cryptoDir);
  client = new MatrixClient(session.homeserver, session.access_token,
    new SimpleFsStorageProvider(join(cryptoDir, 'sync.json')),
    new RustSdkCryptoStorageProvider(join(cryptoDir, 'crypto'), 0)); // StoreType.Sqlite (TS const enum)
  const who = await client.getWhoAmI();
  if (who.user_id !== session.user_id || who.device_id !== session.device_id) throw new Error('Unexpected Grid device.');
  await client.joinRoom(session.room_id);
  await verifyRoom(client, session);
  let receiving = Promise.resolve();
  const receive = async (roomId, event) => {
    try {
      const previous = await readState(directory, 'location.json');
      const location = locationFromEvent(session, roomId, event,
        previous?.id === session.id ? previous.location : null);
      if (!location) return;
      const status = await request(session.auth_url, `/agents/${session.id}/status`, { secret: session.secret });
      if (status.state !== 'active' || !status.sharing_enabled) return;
      await verifyRoom(client, session);
      await writeState(directory, 'location.json', { id: session.id, location });
    } catch { /* Fail closed; no raw SDK error or message body is logged. */ }
  };
  client.on('room.decrypted_event', (roomId, event) => {
    // EventEmitter does not await listeners. Serialize disk writes so an older
    // network response cannot overwrite a newer fix from the same sync batch.
    receiving = receiving.then(() => receive(roomId, event));
  });
  await client.start({ room: { rooms: [session.room_id], timeline: { limit: 10 } } });
  await request(session.auth_url, `/agent-pairings/${session.id}/complete`, { secret: session.secret });
  // A dedicated process owns the crypto database, including across CLI/gateway
  // restarts. Killing it closes every native handle before another worker starts.
  for (;;) {
    await delay(15000);
    let status;
    try { status = await request(session.auth_url, `/agents/${session.id}/status`, { secret: session.secret }); }
    catch { continue; } // Permission reads fail closed while the connection recovers.
    if (['revoked', 'revoking'].includes(status.state)) {
      await writeState(directory, 'location.json', null, { expectedId: session.id });
      await writeState(directory, 'session.json', null, { expectedId: session.id });
      client.stop();
      return;
    }
    const current = await readState(directory, 'session.json');
    if (current?.id !== session.id) { client.stop(); return; }
  }
  } finally { client?.stop(); await release(); }
}

if (resolve(process.argv[1] ?? '') === fileURLToPath(import.meta.url)) {
  runWorker(process.argv[2]).then(() => process.exit(0)).catch(() => process.exit(1));
}
