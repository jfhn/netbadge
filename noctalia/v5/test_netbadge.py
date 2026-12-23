#!/usr/bin/env python3
"""Unit tests for Netbadge v5 (Luau providers, controller, widget, and panel).

Usage:
    python3 noctalia/v5/test_netbadge.py [path-to-luau]

If no Luau binary path is passed, searches `luau` on PATH.
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent / "netbadge"


def find_luau() -> str:
    if len(sys.argv) >= 2:
        return sys.argv[1]
    found = shutil.which("luau")
    if found:
        return found
    raise SystemExit(
        "Luau interpreter not found. Pass its path as an argument: "
        "python3 noctalia/v5/test_netbadge.py /path/to/luau"
    )


def strip_strict(source: str) -> str:
    return source.replace("--!strict", "")


def build_module_loader(files: dict[str, Path]) -> str:
    parts = ["local __modules = {}\n"]
    for mod_key, path in files.items():
        code = strip_strict(path.read_text(encoding="utf-8"))
        parts.append(
            f"__modules[{mod_key!r}] = function()\n{code}\nend\n"
        )
    parts.append(
        """
local __cache = {}
local function normalizePath(p)
    p = p:gsub("^%.%./", "./")
    return p
end
require = function(p)
    local key = normalizePath(p)
    if __cache[key] ~= nil then
        return __cache[key]
    end
    local loader = __modules[key]
    if loader == nil then
        error("unknown module: " .. tostring(p) .. " (normalized: " .. tostring(key) .. ")")
    end
    local value = loader()
    __cache[key] = value
    return value
end
"""
    )
    return "".join(parts)


def run_luau(luau_bin: str, name: str, script: str) -> None:
    with tempfile.NamedTemporaryFile("w", suffix=".luau", delete=False, encoding="utf-8") as f:
        f.write(script)
        tmp_path = Path(f.name)
    try:
        proc = subprocess.run([luau_bin, str(tmp_path)], capture_output=True, text=True)
        if proc.returncode != 0:
            raise AssertionError(
                f"Test suite '{name}' failed (exit {proc.returncode}):\n"
                f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
            )
        print(f"ok - {name}")
    finally:
        tmp_path.unlink(missing_ok=True)


JSON_HELPER = r"""
-- Minimal JSON decoder for unit tests (handles objects, arrays, strings, numbers, bools, null).
local function jsonDecode(str)
    if type(str) ~= "string" then return nil, "not a string" end
    local pos = 1
    local len = #str
    local function skipWs()
        while pos <= len do
            local c = str:sub(pos, pos)
            if c == " " or c == "\t" or c == "\n" or c == "\r" then
                pos += 1
            else
                break
            end
        end
    end
    local parseValue
    local function parseString()
        pos += 1
        local out = {}
        while pos <= len do
            local c = str:sub(pos, pos)
            if c == '"' then
                pos += 1
                return table.concat(out)
            elseif c == "\\" then
                pos += 1
                local esc = str:sub(pos, pos)
                local map = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
                table.insert(out, map[esc] or esc)
                pos += 1
            else
                table.insert(out, c)
                pos += 1
            end
        end
        return nil, "unterminated string"
    end
    local function parseArray()
        pos += 1
        local arr = {}
        skipWs()
        if str:sub(pos, pos) == "]" then
            pos += 1
            return arr
        end
        while pos <= len do
            local val, err = parseValue()
            if err then return nil, err end
            table.insert(arr, val)
            skipWs()
            local c = str:sub(pos, pos)
            if c == "]" then
                pos += 1
                return arr
            elseif c == "," then
                pos += 1
            else
                return nil, "expected ',' or ']'"
            end
        end
        return nil, "unterminated array"
    end
    local function parseObject()
        pos += 1
        local obj = {}
        skipWs()
        if str:sub(pos, pos) == "}" then
            pos += 1
            return obj
        end
        while pos <= len do
            skipWs()
            if str:sub(pos, pos) ~= '"' then return nil, "expected key" end
            local key, kerr = parseString()
            if kerr then return nil, kerr end
            skipWs()
            if str:sub(pos, pos) ~= ":" then return nil, "expected ':'" end
            pos += 1
            local val, verr = parseValue()
            if verr then return nil, verr end
            obj[key] = val
            skipWs()
            local c = str:sub(pos, pos)
            if c == "}" then
                pos += 1
                return obj
            elseif c == "," then
                pos += 1
            else
                return nil, "expected ',' or '}'"
            end
        end
        return nil, "unterminated object"
    end
    parseValue = function()
        skipWs()
        local c = str:sub(pos, pos)
        if c == '"' then return parseString()
        elseif c == "[" then return parseArray()
        elseif c == "{" then return parseObject()
        elseif str:sub(pos, pos + 3) == "true" then pos += 4; return true
        elseif str:sub(pos, pos + 4) == "false" then pos += 5; return false
        elseif str:sub(pos, pos + 3) == "null" then pos += 4; return nil
        else
            local numStr = str:match("^%-?%d+%.?%d*[eE]?[%+%-]?%d*", pos)
            if numStr and #numStr > 0 then
                pos += #numStr
                return tonumber(numStr)
            end
            return nil, "unexpected token at " .. tostring(pos)
        end
    end
    local value, err = parseValue()
    if err then return nil, err end
    return value, nil
end
"""


def test_providers_and_model(luau_bin: str) -> None:
    loader = build_module_loader(
        {
            "./model.luau": ROOT / "model.luau",
            "./tailscale.luau": ROOT / "providers/tailscale.luau",
            "./easytier.luau": ROOT / "providers/easytier.luau",
        }
    )
    body = r"""
local model = require("./model.luau")
local tailscale = require("./tailscale.luau")
local easytier = require("./easytier.luau")

local cfg = {
    tailscaleEnabled = true,
    easytierEnabled = true,
    easytierName = "Home",
    easytierUnit = "easytier.service",
    easytierRpc = "",
    pollIntervalMs = 5000,
}

-- 1. model.failure never leaks stdout
local leaked = model.failure("easytier-cli", { exitCode = 1, stdout = "SECRET_KEY=abc", stderr = "", timedOut = false })
assert(not leaked:find("SECRET_KEY"), "stdout leaked into failure: " .. leaked)
assert(model.failure("tailscale", { exitCode = 0, stdout = "", stderr = "", timedOut = true }):find("in time"))
assert(model.failure("tailscale", { exitCode = 0, stdout = "", stderr = "", timedOut = false, stdoutTruncated = true }):find("capture limit"))

-- 2. ISO timestamp parsing (Z, timezone offset, nanoseconds, zero time)
assert(model.parseIsoEpoch("0001-01-01T00:00:00Z") == nil)
local tUtc = model.parseIsoEpoch("2026-08-06T09:51:29.509314949Z")
local tOff = model.parseIsoEpoch("2026-08-06T11:51:29.509314949+02:00")
assert(tUtc ~= nil and tUtc == tOff, "timezone offset mismatch")
assert(model.formatRelativeTime(tUtc, tUtc + 30) == "just now")
assert(model.formatRelativeTime(tUtc, tUtc + 3600 * 3) == "3h ago")

-- 3. Tailscale: running lists self first, then online sorted, then offline, filtering junk
local tsRunning = {
    exitCode = 0, timedOut = false, stderr = "",
    stdout = [[{
        "BackendState": "Running",
        "CurrentTailnet": { "Name": "me@example.com" },
        "Self": { "HostName": "host", "DNSName": "laptop.tail1.ts.net.", "OS": "linux", "TailscaleIPs": ["100.64.0.1"], "Online": true, "LastSeen": "0001-01-01T00:00:00Z", "InNetworkMap": true },
        "Peer": {
            "a": { "HostName": "host", "DNSName": "zebra.tail1.ts.net.", "OS": "linux", "TailscaleIPs": ["100.64.0.2"], "Online": true, "LastSeen": "0001-01-01T00:00:00Z", "InNetworkMap": true, "CurAddr": "1.2.3.4:41641" },
            "b": { "HostName": "host", "DNSName": "attic.tail1.ts.net.", "OS": "windows", "TailscaleIPs": ["100.64.0.3"], "Online": false, "LastSeen": "2026-12-19T22:39:44.1Z", "InNetworkMap": true },
            "c": { "HostName": "host", "DNSName": "", "OS": "android", "TailscaleIPs": ["100.64.0.4"], "Online": true, "LastSeen": "0001-01-01T00:00:00Z", "InNetworkMap": true },
            "leftover": { "HostName": "", "DNSName": "", "OS": "", "TailscaleIPs": null, "Online": false, "InNetworkMap": false },
            "sharee": { "HostName": "friend", "DNSName": "friend.tail2.ts.net.", "OS": "linux", "TailscaleIPs": ["100.64.0.5"], "Online": true, "InNetworkMap": true, "ShareeNode": true },
            "mullvad": { "HostName": "mv", "DNSName": "de-ber-wg-001.mullvad.ts.net.", "OS": "linux", "TailscaleIPs": ["100.64.0.6"], "Online": true, "InNetworkMap": true }
        }
    }]]
}
local tsNets = {
    exitCode = 0, timedOut = false, stderr = "",
    stdout = [[ [
        { "id": "1a2b", "nickname": "personal", "tailnet": "me@example.com", "account": "me@example.com", "selected": true },
        { "id": "3c4d", "nickname": "me@example.org", "tailnet": "vpn.example.org", "account": "me@example.org", "selected": false }
    ] ]]
}
local st = tailscale.parse({ status = tsRunning, networks = tsNets }, cfg, jsonDecode)
assert(st.kind == "ready" and st.connection == "on" and st.name == "personal" and st.locked == nil)
assert(#st.devices == 4)
assert(st.devices[1].name == "laptop" and st.devices[1].isSelf == true)
assert(st.devices[2].name == "host" and st.devices[2].online == true)
assert(st.devices[3].name == "zebra" and st.devices[3].link ~= nil and st.devices[3].link.via == nil)
assert(st.devices[4].name == "attic" and st.devices[4].online == false and st.devices[4].lastSeenEpoch ~= nil)

-- 4. Tailscale: denied networks preserves name, sets locked
local stDenied = tailscale.parse({
    status = tsRunning,
    networks = { exitCode = 1, stdout = "", stderr = "Access denied\n", timedOut = false },
}, cfg, jsonDecode)
assert(stDenied.kind == "ready" and stDenied.name == "me@example.com")
assert(stDenied.networks.kind == "denied" and stDenied.locked ~= nil)

-- 5. Tailscale: null networks list and stopped account verify -> "connect"
local stNull = tailscale.parse({ status = tsRunning, networks = { exitCode = 0, stdout = "null", stderr = "", timedOut = false } }, cfg, jsonDecode)
assert(stNull.networks.kind == "listed" and #stNull.networks.all == 0)
local stOff = tailscale.parse({
    status = { exitCode = 0, stdout = '{"BackendState":"Stopped","CurrentTailnet":null,"Self":{},"Peer":null}', stderr = "", timedOut = false },
    networks = tsNets,
}, cfg, jsonDecode)
assert(stOff.connection == "off" and stOff.name == "personal" and stOff.label == "Off" and #stOff.devices == 0)
assert(tailscale.verify({ id = "1", kind = "switch", networkId = "1a2b", networkName = "personal" }, stOff) == "connect")
assert(tailscale.verify({ id = "1", kind = "switch", networkId = "1a2b", networkName = "personal" }, st) == "achieved")

-- 6. EasyTier: never reads `node`
for _, step in easytier.reads(cfg) do
    for _, arg in step.command.argv do
        assert(arg ~= "node", "easytier provider must never invoke `node`")
    end
end

-- 7. EasyTier: peers + routes parsing, relay loss suppressed, p2p 0.00 latency ignored
local etPeers = {
    exitCode = 0, timedOut = false, stderr = "",
    stdout = [[ [
        { "cidr": "10.144.144.2/24", "ipv4": "10.144.144.2", "hostname": "laptop", "cost": "Local", "lat_ms": "-", "loss_rate": "-", "id": "1001" },
        { "cidr": "10.144.144.1/24", "ipv4": "10.144.144.1", "hostname": "relay-box", "cost": "p2p", "lat_ms": "15.51", "loss_rate": "0.0%", "id": "1002" },
        { "cidr": "10.144.144.3/24", "ipv4": "10.144.144.3", "hostname": "phone", "cost": "relay(2)", "lat_ms": "94.00", "loss_rate": "0.0%", "id": "1003" }
    ] ]]
}
local etRoutes = {
    exitCode = 0, timedOut = false, stderr = "",
    stdout = [[ [
        { "ipv4": "10.144.144.2/24", "hostname": "laptop", "next_hop_hostname": "Local" },
        { "ipv4": "10.144.144.1/24", "hostname": "relay-box", "next_hop_hostname": "DIRECT" },
        { "ipv4": "10.144.144.3/24", "hostname": "phone", "next_hop_hostname": "relay-box" }
    ] ]]
}
local etSt = easytier.parse({ peer = etPeers, route = etRoutes }, cfg, jsonDecode)
assert(etSt.kind == "ready" and etSt.connection == "on" and etSt.name == "Home" and etSt.networks == nil)
assert(etSt.note == "2 peers · relay-box 16 ms", "unexpected note: " .. etSt.note)
assert(#etSt.devices == 3)
assert(etSt.devices[1].name == "laptop" and etSt.devices[1].isSelf)
assert(etSt.devices[2].name == "relay-box" and etSt.devices[2].link.via == nil and etSt.devices[2].link.latencyMs == 15.51)
assert(etSt.devices[3].name == "phone" and etSt.devices[3].link.via == "relay-box" and etSt.devices[3].link.loss == nil)

-- 8. EasyTier: RPC refused + unit inactive -> Off
local etOff = easytier.parse({
    peer = { exitCode = 1, stdout = "", stderr = "connection refused", timedOut = false },
    unit = { exitCode = 0, stdout = "LoadState=loaded\nActiveState=inactive\nSubState=dead\n", stderr = "", timedOut = false },
}, cfg, jsonDecode)
assert(etOff.kind == "ready" and etOff.connection == "off" and etOff.label == "Off" and etOff.locked == nil)

-- 9. EasyTier: custom RPC locks local unit toggling
local remoteCfg = table.clone(cfg)
remoteCfg.easytierRpc = "127.0.0.1:15999"
local etRemote = easytier.parse({ peer = etPeers, route = etRoutes }, remoteCfg, jsonDecode)
assert(etRemote.locked ~= nil)
assert(easytier.command({ id = "1", kind = "down" }, etRemote, remoteCfg) == nil)
"""
    run_luau(luau_bin, "model + providers (tailscale & easytier)", JSON_HELPER + loader + body)


def test_controller(luau_bin: str) -> None:
    loader = build_module_loader(
        {
            "./model.luau": ROOT / "model.luau",
            "./controller.luau": ROOT / "controller.luau",
            "./tailscale.luau": ROOT / "providers/tailscale.luau",
            "./easytier.luau": ROOT / "providers/easytier.luau",
        }
    )
    body = r"""
local controllerMod = require("./controller.luau")
local tailscale = require("./tailscale.luau")
local easytier = require("./easytier.luau")

local now = 1000
local cfg = {
    tailscaleEnabled = true,
    easytierEnabled = true,
    easytierName = "Home",
    easytierUnit = "easytier.service",
    easytierRpc = "",
    pollIntervalMs = 5000,
}

-- Test A: Stale read discarded when an action starts mid-read, plus chained switch -> up
local pending = {}
local published = {}
local errors = {}
local tsCtrl = controllerMod.create(tailscale, {
    nowMs = function() return now end,
    commandExists = function() return true end,
    runAsync = function(argv, cb) table.insert(pending, { argv = argv, cb = cb }); return true end,
    decodeJson = jsonDecode,
    onPublish = function(snap) table.insert(published, snap) end,
    notifyError = function(t, b) table.insert(errors, t .. ": " .. b) end,
}, function() return cfg end)

tsCtrl:tick()
assert(#pending == 1 and pending[1].argv[2] == "status")
-- Start a switch while the initial status read is still in-flight!
local started = tsCtrl:startAction({ id = "req-1", kind = "switch", networkId = "n2", networkName = "work" })
assert(started == true)
assert(#pending == 2 and pending[2].argv[2] == "switch" and pending[2].argv[3] == "n2")
-- Complete the STALE read from before the action: must be ignored!
local staleCb = table.remove(pending, 1).cb
staleCb({ exitCode = 0, stdout = '{"BackendState":"Stopped"}', stderr = "", timedOut = false })
assert(#pending == 1, "stale read must not start networks step")
assert(tsCtrl:snapshot().action ~= nil and tsCtrl:snapshot().action.kind == "switch")

-- Complete switch (exits 1 because target account is stopped), then verify reads -> returns "connect" -> chains `up`
table.remove(pending, 1).cb({ exitCode = 1, stdout = "", stderr = "", timedOut = false })
assert(pending[1].argv[2] == "status")
table.remove(pending, 1).cb({ exitCode = 0, stdout = '{"BackendState":"Stopped","CurrentTailnet":null,"Self":{},"Peer":null}', stderr = "", timedOut = false })
assert(pending[1].argv[2] == "switch")
table.remove(pending, 1).cb({ exitCode = 0, stdout = '[{"id":"n2","nickname":"work","tailnet":"work.ts","account":"a","selected":true}]', stderr = "", timedOut = false })
-- Must have chained `tailscale up` automatically under the same lock!
assert(#pending == 1 and pending[1].argv[2] == "up")
table.remove(pending, 1).cb({ exitCode = 0, stdout = "", stderr = "", timedOut = false })
table.remove(pending, 1).cb({ exitCode = 0, stdout = '{"BackendState":"Running","CurrentTailnet":{"Name":"work.ts"},"Self":{"HostName":"h","DNSName":"h.work.ts.","OS":"linux","TailscaleIPs":["100.64.0.1"],"Online":true,"LastSeen":"0001-01-01T00:00:00Z","InNetworkMap":true},"Peer":{}}', stderr = "", timedOut = false })
table.remove(pending, 1).cb({ exitCode = 0, stdout = '[{"id":"n2","nickname":"work","tailnet":"work.ts","account":"a","selected":true}]', stderr = "", timedOut = false })
assert(tsCtrl:snapshot().action == nil and tsCtrl:snapshot().status.connection == "on" and #errors == 0)

-- Test B: EasyTier `up` retries without flashing failed while RPC warms up
local etPending = {}
local etSnaps = {}
local etCtrl = controllerMod.create(easytier, {
    nowMs = function() return now end,
    commandExists = function() return true end,
    runAsync = function(argv, cb) table.insert(etPending, { argv = argv, cb = cb }); return true end,
    decodeJson = jsonDecode,
    onPublish = function(snap) table.insert(etSnaps, snap) end,
    notifyError = function() end,
}, function() return cfg end)

assert(etCtrl:startAction({ id = "et-1", kind = "up" }) == true)
assert(etPending[1].argv[2] == "start" and etPending[1].argv[3] == "easytier.service")
table.remove(etPending, 1).cb({ exitCode = 0, stdout = "", stderr = "", timedOut = false })
-- First verify read: unit active, RPC not ready yet -> must retry without flashing failed!
table.remove(etPending, 1).cb({ exitCode = 1, stdout = "", stderr = "refused", timedOut = false })
table.remove(etPending, 1).cb({ exitCode = 0, stdout = "LoadState=loaded\nActiveState=active\nSubState=running\n", stderr = "", timedOut = false })
assert(etCtrl:snapshot().action ~= nil and etCtrl:snapshot().status.kind ~= "failed")
-- Advance clock 1s and tick -> second verify succeeds!
now += 1000
etCtrl:tick()
table.remove(etPending, 1).cb({ exitCode = 0, stdout = '[{"cidr":"10.144.144.2/24","ipv4":"10.144.144.2","hostname":"laptop","cost":"Local","id":"1"}]', stderr = "", timedOut = false })
table.remove(etPending, 1).cb({ exitCode = 0, stdout = '[]', stderr = "", timedOut = false })
assert(etCtrl:snapshot().action == nil and etCtrl:snapshot().status.connection == "on")
"""
    run_luau(luau_bin, "controller state machine (epoch, chained up, retry)", JSON_HELPER + loader + body)


def test_widget_and_panel(luau_bin: str) -> None:
    loader = build_module_loader(
        {
            "./model.luau": ROOT / "model.luau",
            "./tailscale.luau": ROOT / "providers/tailscale.luau",
            "./easytier.luau": ROOT / "providers/easytier.luau",
            "./providers/init.luau": ROOT / "providers/init.luau",
        }
    )
    widget_src = strip_strict((ROOT / "widget.luau").read_text(encoding="utf-8"))
    panel_src = strip_strict((ROOT / "panel.luau").read_text(encoding="utf-8"))

    script = (
        loader
        + r"""
local store = {}
local watchers = {}
local now = 1000
local copied = {}
local notifications = {}
local toggledPanels = {}
local widgetTree, widgetTooltip, panelTree = nil, nil, nil
local widgetVertical = false
local widgetCfg = { provider = "all", show_labels = true }

ui = {}
for _, kind in { "column", "row", "scroll", "box", "label", "glyph", "toggle", "button", "separator", "spacer" } do
    ui[kind] = function(props, children)
        return { kind = kind, props = props or {}, children = children or {} }
    end
end

barWidget = {
    isVertical = function() return widgetVertical end,
    render = function(tree) widgetTree = tree end,
    setTooltip = function(t) widgetTooltip = t end,
}

panel = {
    render = function(tree) panelTree = tree end,
    close = function() end,
}

noctalia = {
    nowMs = function() return now end,
    getenv = function(k) return if k == "USER" then "alice" else nil end,
    getConfig = function(k) return widgetCfg[k] end,
    togglePanel = function(id) table.insert(toggledPanels, id) end,
    openSettings = function() end,
    copyToClipboard = function(text, mime) table.insert(copied, { text = text, mime = mime }); return true end,
    notify = function(t, b) table.insert(notifications, t .. "|" .. (b or "")) end,
    notifyError = function(t, b) table.insert(notifications, "ERR:" .. t .. "|" .. (b or "")) end,
    setUpdateInterval = function() end,
    state = {
        get = function(k) return store[k] end,
        set = function(k, v)
            store[k] = v
            for _, cb in watchers[k] or {} do cb(v) end
        end,
        watch = function(k, cb)
            watchers[k] = watchers[k] or {}
            table.insert(watchers[k], cb)
        end,
    },
}

local function findNode(tree, kind, prop, expected)
    if tree == nil then return nil end
    if tree.kind == kind and (prop == nil or tree.props[prop] == expected) then return tree end
    for _, child in tree.children or {} do
        local hit = findNode(child, kind, prop, expected)
        if hit then return hit end
    end
    return nil
end

store["service_gen"] = "gen-1"
store["providers"] = {
    { id = "tailscale", displayName = "Tailscale", glyph = "network" },
    { id = "easytier", displayName = "EasyTier", glyph = "topology-star-3" },
}
store["snapshot.tailscale"] = {
    id = "tailscale", displayName = "Tailscale", glyph = "network", revision = 1,
    status = {
        kind = "ready", connection = "on", name = "work", label = "work", note = "Connected",
        networks = { kind = "listed", all = {
            { id = "n1", name = "work", detail = "vpn.example.org", selected = true },
            { id = "n2", name = "personal", detail = "tail.ts.net", selected = false },
        } },
        devices = {
            { id = "device:100.64.0.2", name = "laptop", ip = "100.64.0.2", isSelf = true, online = true },
            { id = "device:100.64.0.3", name = "attic", ip = "100.64.0.3", isSelf = false, online = false, lastSeenEpoch = os.time() - 3600 },
        },
    },
}
store["snapshot.easytier"] = {
    id = "easytier", displayName = "EasyTier", glyph = "topology-star-3", revision = 1,
    status = {
        kind = "ready", connection = "off", name = "Home", label = "Off", note = "EasyTier is off",
        networks = nil, devices = {},
    },
}

-- Load widget
do
"""
        + widget_src
        + r"""
    assert(findNode(widgetTree, "label", "text", "work") ~= nil)
    -- Off EasyTier in multi-provider bar shows dimmed glyph without "Off" text
    assert(findNode(widgetTree, "label", "text", "Off") == nil)
    assert(findNode(widgetTree, "row", "key", "seg:easytier").props.opacity < 1)
    assert(type(widgetTooltip) == "table" and #widgetTooltip == 2)
    onClick()
    assert(toggledPanels[1] == "jfhn/netbadge:panel")
end

-- Load panel
do
"""
        + panel_src
        + r"""
    onOpen()
    assert(findNode(panelTree, "row", "key", "prov:tailscale") ~= nil)
    assert(findNode(panelTree, "row", "key", "prov:easytier") ~= nil)
    -- Offline device folded by default
    assert(findNode(panelTree, "row", "key", "device:100.64.0.3") == nil)
    assert(findNode(panelTree, "row", "key", "offline:tailscale") ~= nil)

    -- Keyboard: move down through 2 networks + 1 online device + offline toggle, press space to expand
    onKey("j", true) -- net:n1
    onKey("j", true) -- net:n2
    onKey("j", true) -- device:100.64.0.2
    onKey("Return", true) -- copy IP!
    assert(#copied == 1 and copied[1].text == "100.64.0.2")

    onKey("j", true) -- offline:tailscale
    onKey("space", true) -- unfold offline
    assert(findNode(panelTree, "row", "key", "device:100.64.0.3") ~= nil)

    -- Switch to EasyTier with `l` and press `t` to toggle it on
    onKey("l", true)
    onKey("t", true)
    assert(store["request.easytier"] ~= nil and store["request.easytier"].kind == "up")
end
"""
    )
    run_luau(luau_bin, "widget + panel (multi-provider bar, hybrid panel, keyboard)", script)


def main() -> None:
    luau_bin = find_luau()
    test_providers_and_model(luau_bin)
    test_controller(luau_bin)
    test_widget_and_panel(luau_bin)


if __name__ == "__main__":
    main()
