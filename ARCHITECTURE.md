# Architecture

Each shell gets its own front-end under `<shell>/<version>/`. Today that is only `noctalia/v4/`,
and Tailscale is the only VPN service.

## Noctalia v4

`noctalia/v4/netbadge/` is the plugin. `noctalia/v4/install.sh` symlinks it into
`~/.config/noctalia/plugins/`.

- `tailscale.js` is the place to start reading. Its header describes `Status`, the data the bar
  and the panel draw. `parse` builds one from the output of `tailscale status --json` and
  `tailscale switch --list --json`. It uses no Qt, so `test_tailscale.js` runs it under node.
- `Main.qml` lives as long as the shell and runs every `tailscale` command. It reads the status
  every 5 seconds, when the panel opens, and after each change. `action` is the running change,
  and only one runs at a time.
- `BarWidget.qml` shows the network's name and toggles the panel.
- `Panel.qml` draws the networks and the devices, and handles the keys. It only calls `Main`.

Data flows one way: CLI → `Tailscale.parse` → `Main.status` → bar and panel. A change goes through
`Main.choose` or `Main.setOn` → CLI → a new read.

## Adding a VPN service

The bar and the panel know nothing about Tailscale. A second service needs its own file next to
`tailscale.js` that produces a `Status`, and its own commands in `Main.qml`. How `Main.qml`
chooses between two services is still open.
