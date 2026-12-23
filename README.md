# Netbadge

A desktop shell plugin that shows which VPN networks you are on, toggles them, switches
accounts, and lists peers/devices.

| Shell | VPN providers |
| --- | --- |
| [Noctalia](https://github.com/noctalia-dev/noctalia) Shell v5 | Tailscale, EasyTier (simultaneous) |
| [Noctalia](https://github.com/noctalia-dev/noctalia) Shell v4 | Tailscale |

## Features (Noctalia v5)

- **Multi-provider bar widget:** shows all active VPN providers side-by-side (e.g. Tailscale +
  EasyTier) with distinct icons. Off VPNs stay visible as a dimmed icon; failed ones show `!` in
  the error color. You can also add multiple widget instances and pin each one to a single
  provider via the widget's `provider` setting.
- **Hybrid panel:** fixed provider rows at the top keep every VPN's status and toggle switch
  visible at once. Clicking a provider row (or pressing `h`/`l`/`Tab`) switches the list below
  between providers without disconnecting the other VPN.
- **Tailscale:** switches between logged-in accounts, automatically brings up a stopped account
  after switching, lists devices with online ones first, and folds offline devices into a
  collapsible drawer.
- **EasyTier:** shows live mesh peers with `direct` vs `via <relay>` routing and latency
  (omitting fake loss metrics on relayed peers), never touches `easytier-cli node` (so local
  private keys are never read), and supports toggling `easytier.service` via systemd/Polkit.
- **Keyboard friendly:** `j`/`k` or `↑`/`↓` move through rows, `h`/`l` or `←`/`→` or `Tab`
  switch providers, `Enter`/`Space` switch network / copy IP / expand offline devices, `t`
  toggles the selected VPN, and `Escape` closes the panel.

## Install

### Noctalia v5

```sh
noctalia/v5/install.sh
```

Then add the **Netbadge** widget to your bar in **Settings > Bar**, and customize provider names
or options in **Settings > Plugins > Netbadge**.

### Noctalia v4

```sh
noctalia/v4/install.sh
```

Then restart Noctalia and enable Netbadge in **Settings > Plugins**.

## Tailscale setup

Networks are the accounts you have logged in to:

```sh
sudo tailscale login --operator=$USER
tailscale set --nickname=work
```

Tailscale stores the operator per network. On a network without one, the panel cannot list
accounts or switch away. Fix that once while on that network:

```sh
sudo tailscale set --operator=$USER
```

## EasyTier setup

Netbadge talks to `easytier-cli -o json peer` and `route` (read-only, no root needed).

- **Display name:** set `EasyTier display name` in **Settings > Plugins > Netbadge** (default
  `EasyTier`, e.g. `Home`).
- **On/off toggle:** by default Netbadge runs `systemctl start|stop easytier.service`, which
  prompts via Noctalia's Polkit agent. Leave `EasyTier systemd unit` empty in plugin settings
  for read-only mode. Note that stopping EasyTier disconnects services routed over `et0`.
- **Optional passwordless toggle:** to skip the Polkit password prompt for your user and unit
  only, run:

```sh
noctalia/v5/setup-easytier-polkit.sh
```

This writes a narrowly scoped rule to `/etc/polkit-1/rules.d/50-netbadge-easytier.rules`
allowing only your active local session to `start` or `stop` that single unit.

## Test

```sh
# Noctalia v5 lint
noctalia plugins lint noctalia/v5/netbadge

# Noctalia v5 Luau unit tests (requires `luau` CLI on PATH or as argument)
python3 noctalia/v5/test_netbadge.py

# Noctalia v4 tests
node --test noctalia/v4/test_*.js
```
