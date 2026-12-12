import { fork } from 'node:child_process';
import { once } from 'node:events';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import QRCode from 'qrcode';
import { discoverAgentApi, getLocation, privateDirectory, readState, request, secureUrl, writeState } from './state.js';

const workerPath = fileURLToPath(new URL('./worker.js', import.meta.url));
function launch(directory) { return fork(workerPath, [directory], { stdio: 'ignore' }); }
async function stopWorker(worker) {
  if (!worker || worker.exitCode !== null || worker.signalCode !== null) return;
  const exited = once(worker, 'exit');
  worker.kill();
  await exited;
}

export async function connect(directory, authUrl, name, output = console.log) {
  await privateDirectory(directory);
  const existing = await readState(directory, 'session.json');
  if (existing) {
    const status = await request(existing.auth_url, `/agents/${existing.id}/status`, { secret: existing.secret });
    if (status.state !== 'revoked') {
      throw new Error('Remove the existing connection in Grid → Settings → Linked agents before reconnecting.');
    }
    await writeState(directory, 'session.json', null);
    await writeState(directory, 'location.json', null);
  }
  const pairing = await request(authUrl, '/agent-pairings', { name });
  output(await QRCode.toString(pairing.qr, { type: 'terminal', small: true }));
  output(`In Grid, open Settings → Linked agents → Connect agent.\nScan this code and check that both screens show ${pairing.confirmation_code}.\nPairing: ${pairing.qr}`);
  let worker;
  try {
    while (Date.now() < Date.parse(pairing.expires_at)) {
      const claimed = await request(authUrl, `/agent-pairings/${pairing.id}/claim`, { secret: pairing.secret });
      if (claimed.status === 'approved') {
        await writeState(directory, 'session.json', { ...claimed, secret: pairing.secret,
          auth_url: secureUrl(authUrl), approved_at: new Date().toISOString() });
        worker = launch(directory);
        while (Date.now() < Date.parse(pairing.expires_at)) {
          const status = await request(authUrl, `/agents/${pairing.id}/status`, { secret: pairing.secret });
          if (status.state === 'active') {
            output('Grid connected. Keep the OpenClaw gateway running to receive location updates.');
            return;
          }
          if (['revoked', 'revoking'].includes(status.state)) throw new Error('Pairing was removed in Grid.');
          await delay(3000);
        }
        break;
      }
      await delay(3000);
    }
    throw new Error('Pairing expired. Remove the incomplete connection in Grid and connect again.');
  } finally { await stopWorker(worker); }
}

export default {
  id: 'grid', name: 'Grid',
  register(api) {
    const config = api.pluginConfig ?? {};
    const hostState = api.runtime?.state?.resolveStateDir?.() ?? process.env.OPENCLAW_STATE_DIR ?? join(homedir(), '.openclaw');
    const directory = resolve(config.stateDir ?? join(hostState, 'grid'));
    let worker, timer;
    api.registerService({
      id: 'grid-location',
      start() {
        const ensure = () => {
          if (worker && worker.exitCode === null && worker.signalCode === null) return;
          worker = launch(directory);
        };
        ensure();
        timer = setInterval(ensure, 5000);
      },
      async stop() { clearInterval(timer); await stopWorker(worker); },
    });
    api.registerCli(({ program }) => {
      program.command('grid').description('Connect your Grid location')
        .command('connect').option('--name <name>', 'Name shown in Grid', 'OpenClaw')
        .option('--homeserver <url>', 'Your HTTPS Matrix client homeserver address', config.homeserver)
        .action(async ({ name, homeserver }) => {
          if (!homeserver) throw new Error('Set --homeserver to the HTTPS server shown in your Grid account.');
          await connect(directory, await discoverAgentApi(homeserver), name);
        });
    }, { commands: ['grid'] });
    api.registerTool({
      name: 'grid_get_location', label: 'Grid location',
      description: 'Read the Grid account owner’s last shared location after their approval. Always report captured_at and age_seconds; stale means older than five minutes. Never describe a stale fix as current. Does not request a fresh GPS fix.',
      parameters: { type: 'object', properties: {}, additionalProperties: false },
      async execute() {
        let result;
        try { result = await getLocation(directory); }
        catch { result = { status: 'unavailable', message: 'Could not read Grid private state.' }; }
        return { content: [{ type: 'text', text: JSON.stringify(result) }] };
      },
    });
  },
};
