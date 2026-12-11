# Grid for OpenClaw

Connect a personal OpenClaw installation to a Grid account. Approval happens on
the phone. The plugin receives encrypted location updates in a dedicated Matrix
room and exposes one tool, `grid_get_location`. Receiving an update does not run
an LLM or post a chat message.

This is an unpublished integration. Deploy the linked-agent GAUTH backend and
its required Synapse agent-room policy, enable `AGENT_LINKING_ENABLED`, and
install the matching Grid app build before using it. It currently supports
Grid-hosted accounts, one Grid owner per OpenClaw installation, and Node 24+.

## Install and connect

```sh
cd integrations/openclaw
npm ci
openclaw plugins install --link .
openclaw plugins enable grid
openclaw gateway restart
openclaw grid connect --name "My assistant"
```

If OpenClaw uses a plugin allowlist, include `grid`. If your agent uses a tool
allowlist, include `grid_get_location`. The command displays a QR code in the
computer's terminal. On the phone:

1. Open **Settings → Linked agents → Connect an agent**.
2. Scan the computer's QR code.
3. Compare the six-digit code on both screens and approve location access.

The existing add-friend scanner also recognizes these pairing codes. Pairing
expires after five minutes. The QR contains only a random pairing identifier;
the secret that claims the bot session stays on the computer. The bot receives
its own Matrix account and encryption device, never the owner's login token.
The dedicated room preserves `Grid:Direct` naming and adds `app.mygrid.agent`
metadata. It disables federation. The server rejects older clients' unmarked
contact broadcasts and checks current permission before accepting each marked
location send, so per-agent pause also applies at the server.

Keep the OpenClaw gateway running to receive updates. Its existing profile state
directory contains a private `grid/` directory for credentials, encryption keys,
and the latest location. Preserve this directory across restarts. The receiver
uses a process lock to protect the crypto database. Do not share it between hosts
or separate OpenClaw installations.

For a different deployment, configure `plugins.entries.grid.config`:

```json
{
  "authUrl": "https://gauth.mygrid.app",
  "stateDir": "/absolute/private/path/grid"
}
```

Both server URLs must use HTTPS. `stateDir` is optional; its parent directories
must also be private. All agents allowed to use this plugin in the installation
can access the connected owner's location.

## What the agent sees

An available result has `status: "last_known"`, latitude, longitude,
`accuracy_m`, `captured_at`, `received_at`, `age_seconds`, and `stale`.
`stale` becomes true after five minutes. The tool always checks current GAUTH
permission before returning cached coordinates. If that check fails, or access
is paused or removed, it returns a status without coordinates.

The phone's sharing mode, global pause, home pause, accuracy threshold, operating
system, and connectivity determine freshness. The tool does not wake the phone
or request a new GPS fix. Grid sends coordinates, accuracy and timestamps;
battery, charging state, speed and heading are excluded from agent messages.
Grid also excludes its normal avatar and map-marker exchanges from these rooms.
The receiver ignores plaintext messages, other senders/rooms, malformed fixes,
pre-connection captures and older retried fixes. Arbitrary message text never
becomes tool output.

## Manage access

Agents appear with an **Agent** badge in Contacts; tapping one opens Linked
agents. That screen offers pause/resume, removal, and the last location this
phone successfully sent, with capture/send times and a map preview. A successful
send is not proof that the agent read the update.

Removal blocks new sends on that phone immediately and revokes all Matrix
sessions for the bot account. An offline removal stays pending and retries;
until the server receives it, the agent may still read updates already delivered.
Removing or pausing cannot erase copies an agent or AI provider already retained.
To reconnect, remove the old connection in Grid and run the connect command again.

## Developer validation

```sh
npm test
```

Unit tests cover filtering, freshness, permission denial, persistent private
storage, room validation, and plugin registration. The live check uses real
PostgreSQL, Synapse, the production GAUTH JWT verifier/routes, and the actual
OpenClaw receiver. It exercises pairing, encrypted delivery, pause, crypto-store
restart, rejection of a revoked Matrix token, and HTTP 403 for legacy unmarked
sends and sends during pause:

```sh
NODE_EXTRA_CA_CERTS=/path/to/test.crt \
GRID_AGENT_TEST_FIXTURE=/path/to/fixture.json \
node test/live-matrix.js
```

The companion GAUTH repository's `tests/run_agent_test_server.py` creates that
fixture; its `docs/linked-agents.md` describes the isolated server setup. The
synthetic phone in this test uses the Matrix bot SDK. Before release, also test
the Flutter app on physical iOS and Android devices: camera approval/cancel,
first fix, locked-phone updates, global/home/agent pause, offline removal and
retry, force-quit/relaunch, and last-sent preview.

Validated locally with OpenClaw 2026.7.1-2 and Synapse 1.126.0. This integration
does not yet implement MCP, custom-homeserver enrollment, or agent group rooms.
