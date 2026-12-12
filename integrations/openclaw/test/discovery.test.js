import assert from 'node:assert/strict';
import test from 'node:test';
import { discoverAgentApi } from '../state.js';

test('discovery stays on the configured HTTPS homeserver and sends no token', async () => {
  const base = await discoverAgentApi('https://matrix.example.org', async (url, options) => {
    assert.equal(url, 'https://matrix.example.org/_grid/v1/capabilities');
    assert.equal(options.redirect, 'error');
    assert.equal(options.headers, undefined);
    return new Response(JSON.stringify({ version: 1, modules: { agents: { version: 1, enabled: true } },
      api_url: 'https://untrusted.example' }));
  });
  assert.equal(base, 'https://matrix.example.org/_grid/v1');
});

test('plain, disabled and incompatible servers cannot start pairing', async () => {
  for (const response of [new Response('Not found', { status: 404 }),
    new Response(JSON.stringify({ version: 1, modules: { agents: { version: 1, enabled: false } } })),
    new Response(JSON.stringify({ version: 2, modules: {} }))]) {
    await assert.rejects(discoverAgentApi('https://matrix.example.org', async () => response));
  }
  for (const url of ['http://example.org', 'https://user:secret@example.org', 'https://example.org/path']) {
    await assert.rejects(discoverAgentApi(url, () => { throw new Error('must not fetch'); }));
  }
});
