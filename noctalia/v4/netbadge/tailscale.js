.pragma library
// Turns the output of the tailscale CLI into a Status, which the bar and the panel draw. A Status
// says nothing about Tailscale, so another VPN service can produce the same shape. This file uses
// no Qt, so node can test it.
//
// Status   = { kind: "loading" }
//          | { kind: "failed", error }
//          | { kind: "ready", connection, name, label, note, networks: Networks, devices: [Device] }
//            connection: "on" | "off" | "pending"   pending is neither, like an expired login
//            name: the network's name   label: the bar's text   note: explains it in the panel
// Networks = { kind: "listed", all: [Network] } | { kind: "denied", error }
// Network  = { id, name, detail, selected }   detail tells networks with similar names apart
// Device   = { name, os, ip, online, isSelf, lastSeen }
//            lastSeen: an ISO date, or "" if online or unknown

// The BackendState values of `tailscale status --json`. A null label shows the network's name.
const states = {
  "Running": { "connection": "on", "label": null, "note": "Connected" },
  "Stopped": { "connection": "off", "label": "Off", "note": "Tailscale is off" },
  "NoState": { "connection": "pending", "label": "Starting", "note": "Tailscale is starting" },
  "Starting": { "connection": "pending", "label": "Starting", "note": "Tailscale is starting" },
  "NeedsLogin": { "connection": "pending", "label": "Login needed", "note": "Log in with `tailscale up` in a terminal" },
  "NeedsMachineAuth": { "connection": "pending", "label": "Not approved", "note": "An admin must approve this device" }
};

// A run is { exitCode, stdout, stderr }. The commands run under `timeout`, which exits with 124.
function failure(run) {
  if (run.exitCode === 124)
    return "tailscale did not finish in time.";
  return run.stderr.trim() || run.stdout.trim() || "tailscale failed with exit code " + run.exitCode + ".";
}

// networksRun is only read when statusRun succeeded.
function parse(statusRun, networksRun) {
  if (statusRun.exitCode !== 0)
    return { "kind": "failed", "error": failure(statusRun) };
  const status = JSON.parse(statusRun.stdout);
  const state = states[status.BackendState];
  if (state === undefined)
    return { "kind": "failed", "error": "Unknown Tailscale state \"" + status.BackendState + "\"." };

  // Listing the networks needs operator rights, and each network has its own operator setting.
  // So this can fail on one network while the status above still works.
  const networks = networksRun.exitCode !== 0 ? { "kind": "denied", "error": failure(networksRun) } : {
    "kind": "listed",
    "all": (JSON.parse(networksRun.stdout) ?? []).map(entry => {
      // Without a nickname, Tailscale repeats the account there.
      const named = entry.nickname && entry.nickname !== entry.account;
      const name = (named ? entry.nickname : entry.tailnet) || entry.account;
      const detail = named ? entry.tailnet : entry.account;
      return {
        "id": entry.id,
        "name": name,
        "detail": detail === name ? "" : detail,
        "selected": entry.selected
      };
    })
  };
  const selected = networks.kind === "listed" ? networks.all.find(network => network.selected) : undefined;

  const device = (node, isSelf) => ({
        // The MagicDNS name, because it is unique and is what ssh takes. HostName may repeat.
        "name": node.DNSName.split(".")[0] || node.HostName,
        "os": node.OS,
        "ip": node.TailscaleIPs[0],
        "online": node.Online,
        "isSelf": isSelf,
        "lastSeen": node.Online || node.LastSeen.startsWith("0001-") ? "" : node.LastSeen
      });
  // A peer outside the network map is a leftover connection without a name or an address. The
  // other two kinds are hidden by plain `tailscale status` too: people who only use a device
  // shared with them, and Mullvad's hundreds of exit nodes.
  const shown = peer => peer.InNetworkMap && peer.TailscaleIPs?.length > 0 && !peer.ShareeNode && !peer.DNSName.endsWith(".mullvad.ts.net.");
  const peers = Object.values(status.Peer ?? {}).filter(shown).map(peer => device(peer, false));
  peers.sort((a, b) => b.online - a.online || a.name.localeCompare(b.name));

  const name = selected?.name ?? status.CurrentTailnet?.Name ?? "Tailscale";
  return {
    "kind": "ready",
    "connection": state.connection,
    "name": name,
    "label": state.label ?? name,
    "note": state.note,
    "networks": networks,
    "devices": state.connection === "on" ? [device(status.Self, true)].concat(peers) : []
  };
}

// Whether the status shows what an action was meant to do. The exit code cannot tell:
// `tailscale switch` exits with 1 after switching to a network that is off.
function achieved(action, status) {
  if (status.kind !== "ready")
    return false;
  switch (action.kind) {
  case "switch":
    return status.networks.kind === "listed" && status.networks.all.some(network => network.selected && network.id === action.network.id);
  case "up":
    return status.connection === "on";
  case "down":
    return status.connection === "off";
  }
  throw new Error("Unknown action: " + action.kind);
}
