# Architecture

Each shell gets its own front-end under `<shell>/<version>/`: `noctalia/v5/` (Luau VMs,
multi-provider) and `noctalia/v4/` (Quickshell/QML, Tailscale only).

## Noctalia v5

`noctalia/v5/netbadge/` is a `plugin_api = 42` Luau plugin with three isolated VM entry points
communicating solely through `noctalia.state`:

- `model.luau`: strict shared types (`Status`, `Link`, `Device`, `Network`, `Action`, `Snapshot`,
  `Provider`) and pure helpers (`failure`, `parseIsoEpoch`, `formatRelativeTime`, `formatLink`,
  `compareDevices`, `deepEqual`). `failure()` never echoes `stdout` so sensitive output cannot
  leak into toasts.
- `providers/tailscale.luau` and `providers/easytier.luau`: pure provider modules with no
  Noctalia runtime globals. Each defines `reads(config)`, `parse(runs, config, decode)`,
  `command(action, status, config)`, and `verify(action, status)`.
  - EasyTier reads only `peer` and `route` (plus `systemctl show` on RPC error) and deliberately
    never calls `easytier-cli node`, which contains `local_private_key`.
- `providers/init.luau`: explicit ordered list of providers.
- `controller.luau`: host-injected per-provider state machine owning polling, backoff, an
  independent action lock, monotonic `epoch` stale-read protection, chained post-switch `up`,
  and bounded post-start verification retries.
- `service.luau` (`[[service]]`): instantiates one controller per provider, ticks them every
  second, publishes `providers`, `service_gen`, and per-provider `snapshot.<id>` keys, and
  handles `request.<id>` (ignoring stale requests from earlier service generations) and
  `refresh`.
- `widget.luau` (`[[widget]]`): declarative `barWidget.render()` showing all active providers or
  a single pinned provider (`[[widget.setting]]`). Caches `barWidget.isVertical()` outside state
  watchers.
- `panel.luau` (`[[panel]]`): hybrid header-as-tabs UI keeping every provider's status and
  toggle visible at the top, with the selected provider's networks and devices below in
  `ui.scroll` (`revealKey` + stable row keys).

Data flows one way: CLI → `provider.parse` → `controller` → `noctalia.state` (`snapshot.<id>`)
→ `widget.luau` & `panel.luau`. Mutations flow `panel.luau` → `request.<id>` → `service.luau`
→ `controller` → CLI → verification read → new snapshot.

### Adding a VPN provider (v5)

1. Add one pure module under `noctalia/v5/netbadge/providers/<name>.luau` implementing
   `model.Provider`.
2. Register it in `providers/init.luau` and add its enable/options settings to `plugin.toml` +
   `translations/en.json` + `service.luau:readConfig()`.
3. Add parser/controller tests to `noctalia/v5/test_netbadge.py`.

`widget.luau` and `panel.luau` need no changes for providers fitting `model.Status`.

## Noctalia v4

`noctalia/v4/netbadge/` is preserved intact for Quickshell-based Noctalia v4:

- `tailscale.js`: pure parser producing `Status`, tested under Node (`test_tailscale.js`).
- `Main.qml`: runs every `tailscale` command and holds the single action lock.
- `BarWidget.qml` and `Panel.qml`: draw the bar badge and panel against `Main`.
