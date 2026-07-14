# OmniPanel Agent

**Read-only server-intelligence agent for game communities — by [SiloTek](https://silotek.dev).**

Streams live players, characters, economy, item / money / weapon transfers and deaths
from your game server to your [OmniPanel](https://omnipanel.silotek.dev) dashboard over a
protected API key. It is **read-only by design**: the agent never writes to your game
database and never stores your database password.

- 🎯 Live players, sessions and map positions
- 🧑‍🤝‍🧑 Character profiles, economy and inventory
- 📜 Connection, transfer and death logs
- 🔒 Read-only, API-key authenticated, tuned for 150–200 player servers

---

## Requirements

- A game server running a supported framework
- An OmniPanel account — <https://omnipanel.silotek.dev>

> The current list of supported frameworks is shown in **OmniPanel → Server → Setup**
> when you create your server. New adapters are added over time.

## Installation

1. Download this resource and place it in your server's `resources` folder, in a folder
   named **`OmniPanel`**.
2. In OmniPanel, open **Server → Setup**, create your server and copy the generated
   credentials block.
3. Copy `credentials.example.lua` to `credentials.lua` and paste your values:

   ```lua
   Config.ApiBaseUrl = "https://omnipanel.silotek.dev/api/agent"
   Config.ServerId   = "your-server-id"
   Config.ApiKey     = "omni_live_..."
   ```

4. Add the resource to your `server.cfg`:

   ```cfg
   ensure OmniPanel
   ```

5. Start (or restart) your server. On boot you should see:

   ```text
   [OmniPanel] OmniPanel agent v1.0.1 — SiloTek · read-only telemetry
   ```

## Configuration

All runtime options live in [`config.lua`](config.lua) and can be edited and reloaded
safely. API credentials do **not** go here — they belong in `credentials.lua`.

| Setting | Default | Purpose |
| --- | --- | --- |
| `HeartbeatIntervalSeconds` | `45` | Keeps the server marked **online** and pulls module toggles |
| `PlayerSnapshotIntervalSeconds` | `30` | Online players, sessions and live map positions |
| `LogFlushIntervalSeconds` | `10` | Batches connection / transfer / death logs |
| `WeaponCacheIntervalSeconds` | `90` | Per-player weapon cache refresh (staggered) |
| `EnableConnectionLogs` | `true` | Connect / disconnect logging |
| `EnableTransferLogs` | `true` | Item / money / weapon transfer logging |
| `EnableDeathLogs` | `true` | Death logging with cause / killer / location |
| `Debug` | `false` | Verbose per-request console logging |

Log modules can also be toggled live from **OmniPanel → Server → Settings**; the panel's
setting always wins.

## Security

- The agent reads through read-only framework exports — it never issues database writes.
- Your API key is sent as a Bearer token over HTTPS and is stored **hashed** on the panel.
- Keep `credentials.lua` private. It is gitignored here and must never be shared,
  committed, or reused across servers.

## Support

- 📖 Documentation — <https://silotek.dev/omnipanel>
- 💬 Community & support — <https://silotek.dev>
- 🖥️ Managed hosting with OmniPanel bundled — <https://hosting.silotek.dev>

## License

© 2026 SiloTek. All rights reserved. See [LICENSE](LICENSE).
This source is provided for use with the OmniPanel service and may not be redistributed,
resold or repurposed without written permission.
