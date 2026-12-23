--!strict
-- Long-lived background service for Netbadge.
-- Owns one independent controller per VPN provider, polls them on their own schedules,
-- and bridges snapshots and panel requests over noctalia.state.

local model = require("./model.luau")
local controllerMod = require("./controller.luau")
local providers = require("./providers/init.luau")

type Config = model.Config
type Action = model.Action
type Snapshot = model.Snapshot
type Controller = controllerMod.Controller

local serviceGen = `{noctalia.nowMs()}-{os.time()}`
local controllers: { [string]: Controller } = {}
local handledRequestId: { [string]: string } = {}
local lastRefreshNonce: string? = nil
local lastProviderList: { { id: string, displayName: string, glyph: string } }? = nil

local function readConfig(): Config
	local pollSeconds = tonumber(noctalia.getConfig("poll_interval_seconds")) or 5
	pollSeconds = math.clamp(math.floor(pollSeconds), 2, 60)
	return {
		tailscaleEnabled = noctalia.getConfig("tailscale_enabled") ~= false,
		easytierEnabled = noctalia.getConfig("easytier_enabled") ~= false,
		easytierName = tostring(noctalia.getConfig("easytier_name") or "EasyTier"),
		easytierUnit = tostring(noctalia.getConfig("easytier_unit") or ""),
		easytierRpc = tostring(noctalia.getConfig("easytier_rpc") or ""),
		pollIntervalMs = pollSeconds * 1000,
	}
end

local function publishProvidersList()
	local visible: { { id: string, displayName: string, glyph: string } } = {}
	for _, provider in providers do
		local ctrl = controllers[provider.id]
		if ctrl ~= nil then
			local snap = ctrl:snapshot()
			if snap.status.kind ~= "unavailable" then
				table.insert(visible, {
					id = provider.id,
					displayName = provider.displayName,
					glyph = provider.glyph,
				})
			end
		end
	end
	if lastProviderList == nil or not model.deepEqual(visible, lastProviderList) then
		lastProviderList = visible
		noctalia.state.set("providers", visible)
	end
end

local function buildHost(providerId: string): controllerMod.Host
	return {
		nowMs = noctalia.nowMs,
		commandExists = noctalia.commandExists,
		runAsync = function(argv, onResult, timeoutMs)
			return noctalia.runAsync(argv, function(res)
				onResult({
					exitCode = res.exitCode,
					stdout = res.stdout,
					stderr = res.stderr,
					timedOut = res.timedOut,
					stdoutTruncated = res.stdoutTruncated,
					stderrTruncated = res.stderrTruncated,
				})
			end, timeoutMs)
		end,
		decodeJson = noctalia.json.decode,
		onPublish = function(snapshot: Snapshot)
			noctalia.state.set(`snapshot.{providerId}`, snapshot)
			publishProvidersList()
		end,
		notifyError = function(title: string, body: string)
			noctalia.notifyError(title, body)
		end,
	}
end

local function parseAction(req: any): Action?
	if type(req) ~= "table" or type(req.id) ~= "string" or req.id == "" then
		return nil
	end
	if req.kind == "up" then
		return { id = req.id, kind = "up" }
	elseif req.kind == "down" then
		return { id = req.id, kind = "down" }
	elseif req.kind == "switch" and type(req.networkId) == "string" and req.networkId ~= "" then
		return {
			id = req.id,
			kind = "switch",
			networkId = req.networkId,
			networkName = if type(req.networkName) == "string" and req.networkName ~= ""
				then req.networkName
				else req.networkId,
		}
	end
	return nil
end

noctalia.state.set("service_gen", serviceGen)

for _, provider in providers do
	local ctrl = controllerMod.create(provider, buildHost(provider.id), readConfig)
	controllers[provider.id] = ctrl

	-- Watch per-provider requests; ignore anything from an older service generation so a restart
	-- never replays an already-dispatched VPN mutation.
	noctalia.state.watch(`request.{provider.id}`, function(req: any)
		if type(req) ~= "table" or req.gen ~= serviceGen then
			return
		end
		local act = parseAction(req)
		if act == nil or handledRequestId[provider.id] == act.id then
			return
		end
		handledRequestId[provider.id] = act.id
		ctrl:startAction(act)
	end)
end

noctalia.state.watch("refresh", function(payload: any)
	if type(payload) ~= "table" or type(payload.nonce) ~= "string" or payload.nonce == lastRefreshNonce then
		return
	end
	lastRefreshNonce = payload.nonce
	local target = payload.provider
	if type(target) == "string" and target ~= "" then
		local ctrl = controllers[target]
		if ctrl ~= nil then
			ctrl:requestRefresh()
		end
		return
	end
	for _, provider in providers do
		local ctrl = controllers[provider.id]
		if ctrl ~= nil then
			ctrl:requestRefresh()
		end
	end
end)

publishProvidersList()
noctalia.setUpdateInterval(1000)

-- Initial poll on startup.
for _, provider in providers do
	controllers[provider.id]:tick()
end

function update()
	for _, provider in providers do
		controllers[provider.id]:tick()
	end
end

function onConfigChanged()
	for _, provider in providers do
		controllers[provider.id]:onConfigChanged()
	end
	publishProvidersList()
end
