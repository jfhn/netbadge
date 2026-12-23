# Netbadge

A desktop shell plugin that shows which VPN network you are on, and switches to another one.

| Shell | VPN services |
| --- | --- |
| [Noctalia](https://github.com/noctalia-dev/noctalia) Shell v4 | Tailscale |

Other mesh VPNs, like EasyTier, and other shells may follow.

- The bar shows the network's name. It is dimmed during a switch. It reads "Off" when the VPN
  is off, and "Login needed" when the login has expired.
- Clicking it opens the panel. Clicking a network there switches to it, and turns the VPN on if
  it was off. The toggle turns the VPN on and off.
- The panel lists the network's devices, online ones first. Clicking a device copies its IP address.
- Keys work too. `j`/`k` or the arrows move the cursor. Space or Enter switches to the network or
  copies the address. Escape closes the panel.

## Install

```sh
noctalia/v4/install.sh
```

Then restart Noctalia and enable Netbadge in Settings > Plugins. That also adds it to the
right side of the bar. Keep the folder, because Noctalia loads the plugin from it.

## Tailscale

The networks are the accounts you have logged in to. These commands add one and name it:

```sh
sudo tailscale login --operator=$USER
tailscale set --nickname=work
```

Tailscale stores the operator per network. On a network without one, the panel cannot list the
networks or switch away. To fix that, run this once while on that network:

```sh
sudo tailscale set --operator=$USER
```

## Test

```sh
node --test noctalia/v4/test_*.js
```
