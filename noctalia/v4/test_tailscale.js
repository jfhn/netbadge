// Run with: node --test noctalia/v4/test_tailscale.js
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const source = fs.readFileSync(path.join(__dirname, "netbadge", "tailscale.js"), "utf8").replace(".pragma library", "");
const tailscale = vm.runInNewContext(source + "\n({ parse, achieved })");
const parse = (status, networks) => JSON.parse(JSON.stringify(tailscale.parse(status, networks)));

const ok = value => ({ exitCode: 0, stdout: JSON.stringify(value), stderr: "" });
const failed = stderr => ({ exitCode: 1, stdout: "", stderr });
const node = (DNSName, OS, ip, Online, LastSeen = "0001-01-01T00:00:00Z") => ({ HostName: "host", DNSName, OS, TailscaleIPs: [ip, "fd7a::1"], Online, LastSeen, InNetworkMap: true });

const running = ok({
  BackendState: "Running",
  CurrentTailnet: { Name: "me@example.com" },
  Self: node("laptop.tail1.ts.net.", "linux", "100.64.0.1", true),
  Peer: {
    a: node("zebra.tail1.ts.net.", "linux", "100.64.0.2", true),
    b: node("attic.tail1.ts.net.", "windows", "100.64.0.3", false, "2026-12-19T22:39:44.1Z"),
    c: node("", "android", "100.64.0.4", true),
    leftover: { HostName: "", DNSName: "", OS: "", TailscaleIPs: null, Online: false, LastSeen: "0001-01-01T00:00:00Z", InNetworkMap: false },
    sharee: { ...node("friend.tail2.ts.net.", "linux", "100.64.0.5", true), ShareeNode: true },
    mullvad: node("de-ber-wg-001.mullvad.ts.net.", "linux", "100.64.0.6", true),
  },
});
const networks = ok([
  { id: "1a2b", nickname: "personal", tailnet: "me@example.com", account: "me@example.com", selected: true },
  { id: "3c4d", nickname: "me@example.org", tailnet: "vpn.example.org", account: "me@example.org", selected: false },
]);

test("a running network lists itself first, then online devices, then offline ones", () => {
  assert.deepEqual(parse(running, networks), {
    kind: "ready",
    connection: "on",
    name: "personal",
    label: "personal",
    note: "Connected",
    networks: {
      kind: "listed",
      all: [
        { id: "1a2b", name: "personal", detail: "me@example.com", selected: true },
        { id: "3c4d", name: "vpn.example.org", detail: "me@example.org", selected: false },
      ],
    },
    devices: [
      { name: "laptop", os: "linux", ip: "100.64.0.1", online: true, isSelf: true, lastSeen: "" },
      { name: "host", os: "android", ip: "100.64.0.4", online: true, isSelf: false, lastSeen: "" },
      { name: "zebra", os: "linux", ip: "100.64.0.2", online: true, isSelf: false, lastSeen: "" },
      { name: "attic", os: "windows", ip: "100.64.0.3", online: false, isSelf: false, lastSeen: "2026-12-19T22:39:44.1Z" },
    ],
  });
});

test("the name survives when listing the networks is denied", () => {
  const status = parse(running, failed("Access denied\n"));
  assert.equal(status.name, "me@example.com");
  assert.deepEqual(status.networks, { kind: "denied", error: "Access denied" });
});

test("a network without a nickname shows its account once", () => {
  const account = "me@example.com";
  const status = parse(running, ok([{ id: "1a2b", nickname: account, tailnet: account, account, selected: true }]));
  assert.deepEqual(status.networks.all, [{ id: "1a2b", name: account, detail: "", selected: true }]);
  assert.deepEqual(parse(running, ok(null)).networks, { kind: "listed", all: [] });
});

test("a stopped network keeps its name and shows no devices", () => {
  const status = parse(ok({ BackendState: "Stopped", CurrentTailnet: null, Self: {}, Peer: null }), networks);
  assert.deepEqual([status.connection, status.name, status.label, status.devices], ["off", "personal", "Off", []]);
});

test("a failed or unknown status is a failure", () => {
  assert.deepEqual(parse(failed("failed to connect to local tailscaled"), null), { kind: "failed", error: "failed to connect to local tailscaled" });
  assert.deepEqual(parse({ exitCode: 124, stdout: "", stderr: "" }, networks), { kind: "failed", error: "tailscale did not finish in time." });
  assert.deepEqual(parse(ok({ BackendState: "Dancing" }), networks), { kind: "failed", error: 'Unknown Tailscale state "Dancing".' });
});

test("an action is judged by the status it leads to", () => {
  const personal = parse(running, networks);
  const off = parse(ok({ BackendState: "Stopped" }), networks);
  for (const [action, status, expected] of [
    [{ kind: "switch", network: { id: "1a2b" } }, personal, true],
    [{ kind: "switch", network: { id: "1a2b" } }, off, true],
    [{ kind: "switch", network: { id: "3c4d" } }, personal, false],
    [{ kind: "switch", network: { id: "1a2b" } }, parse(running, failed("Access denied")), false],
    [{ kind: "up" }, personal, true],
    [{ kind: "up" }, off, false],
    [{ kind: "down" }, off, true],
    [{ kind: "down" }, parse(failed("down"), networks), false],
  ])
    assert.equal(tailscale.achieved(action, status), expected, JSON.stringify(action));
});
