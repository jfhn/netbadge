--!strict
-- Pure EasyTier provider.
-- Deliberately never invokes `easytier-cli node`, which includes local_private_key in its
-- config field. `peer` + `route` already provide self info, all live peers, latency, loss,
-- and relay hops. When RPC is unreachable, `systemctl show` distinguishes "off" from "failed".

local model = require("../model.luau")

type Config = model.Config
type Run = model.Run
type Status = model.Status
type Device = model.Device
type Link = model.Link
type Action = model.Action
type Command = model.Command
type ReadStep = model.ReadStep
type VerifyOutcome = model.VerifyOutcome
type JsonDecode = model.JsonDecode

local function stripCidr(addr: string?): string?
	if type(addr) ~= "string" then
		return nil
	end
	local trimmed = model.trim(addr)
	if trimmed == "" or trimmed == "-" then
		return nil
	end
	local slash = string.find(trimmed, "/", 1, true)
	return if slash then string.sub(trimmed, 1, slash - 1) else trimmed
end

local function parseNumber(raw: any): number?
	if type(raw) == "number" then
		return raw
	end
	if type(raw) ~= "string" then
		return nil
	end
	local cleaned = model.trim(string.gsub(raw, "%%$", ""))
	if cleaned == "" or cleaned == "-" then
		return nil
	end
	return tonumber(cleaned)
end

local function parseSystemctlProps(stdout: string): { [string]: string }
	local props: { [string]: string } = {}
	for line in string.gmatch(stdout, "[^\r\n]+") do
		local key, val = string.match(line, "^([^=]+)=(.*)$")
		if key ~= nil and val ~= nil then
			props[key] = model.trim(val)
		end
	end
	return props
end

local function cliArgs(config: Config, subcommand: string): { string }
	local argv = { "easytier-cli", "-o", "json" }
	local rpc = model.trim(config.easytierRpc)
	if rpc ~= "" then
		table.insert(argv, "-p")
		table.insert(argv, rpc)
	end
	table.insert(argv, subcommand)
	return argv
end

local function managedUnit(config: Config): string?
	local unit = model.trim(config.easytierUnit)
	local rpc = model.trim(config.easytierRpc)
	-- Never toggle a local systemd unit when pointing at a custom/remote RPC portal.
	if unit == "" or rpc ~= "" then
		return nil
	end
	return unit
end

local function displayNameFor(config: Config): string
	local custom = model.trim(config.easytierName)
	return if custom ~= "" then custom else "EasyTier"
end

local provider: model.Provider = {
	id = "easytier",
	displayName = "EasyTier",
	glyph = "topology-star-3",
	program = "easytier-cli",

	enabled = function(config: Config): boolean
		return config.easytierEnabled
	end,

	reads = function(config: Config): { ReadStep }
		local unit = managedUnit(config)
		return {
			{
				name = "peer",
				command = { argv = cliArgs(config, "peer"), timeoutMs = 5000 },
			},
			{
				name = "route",
				command = { argv = cliArgs(config, "route"), timeoutMs = 5000 },
				when = function(runs)
					local peerRun = runs.peer
					return peerRun ~= nil
						and not peerRun.timedOut
						and not peerRun.stdoutTruncated
						and peerRun.exitCode == 0
				end,
			},
			{
				name = "unit",
				command = {
					argv = {
						"/usr/bin/systemctl",
						"show",
						unit or "",
						"--property=LoadState,ActiveState,SubState",
					},
					timeoutMs = 5000,
				},
				when = function(runs)
					if unit == nil then
						return false
					end
					local peerRun = runs.peer
					return peerRun == nil or peerRun.timedOut or peerRun.exitCode ~= 0
				end,
			},
		}
	end,

	parse = function(runs: { [string]: Run }, config: Config, decode: JsonDecode): Status
		local name = displayNameFor(config)
		local unit = managedUnit(config)
		local locked: string? = if unit == nil
			then "Set easytier_unit in plugin settings to enable toggling."
			else nil

		local peerRun = runs.peer
		if peerRun == nil then
			return { kind = "failed", error = "Missing easytier-cli peer result." }
		end

		if peerRun.timedOut or peerRun.stdoutTruncated or peerRun.exitCode ~= 0 then
			local unitRun = runs.unit
			if unit ~= nil and unitRun ~= nil and not unitRun.timedOut and unitRun.exitCode == 0 then
				local props = parseSystemctlProps(unitRun.stdout)
				local loadState = props.LoadState or ""
				local activeState = props.ActiveState or ""
				local subState = props.SubState or ""
				if loadState == "not-found" then
					return {
						kind = "failed",
						error = `EasyTier RPC unreachable and systemd unit "{unit}" was not found.`,
					}
				elseif activeState == "inactive" then
					return {
						kind = "ready",
						connection = "off",
						name = name,
						label = "Off",
						note = "EasyTier is off",
						locked = locked,
						networks = nil,
						devices = {},
					}
				elseif activeState == "activating" then
					return {
						kind = "ready",
						connection = "pending",
						name = name,
						label = "Starting",
						note = "EasyTier is starting",
						locked = locked,
						networks = nil,
						devices = {},
					}
				elseif activeState == "deactivating" then
					return {
						kind = "ready",
						connection = "pending",
						name = name,
						label = "Stopping",
						note = "EasyTier is stopping",
						locked = locked,
						networks = nil,
						devices = {},
					}
				elseif activeState == "failed" then
					local detail = if subState ~= "" then ` ({subState})` else ""
					return { kind = "failed", error = `EasyTier service failed{detail}.` }
				elseif activeState == "active" then
					return { kind = "failed", error = "EasyTier service is active, but RPC is unreachable." }
				end
			end
			if peerRun.timedOut then
				return { kind = "failed", error = "easytier-cli did not finish in time." }
			end
			return { kind = "failed", error = "Cannot reach EasyTier RPC portal." }
		end

		local peersRaw, peerErr = decode(peerRun.stdout)
		if type(peersRaw) ~= "table" then
			return { kind = "failed", error = `Cannot read EasyTier peers: {peerErr or "invalid JSON"}` }
		end

		-- Detect multi-instance wrapper shape ({ instance_id, instance_name, result }).
		if #peersRaw > 0 and type(peersRaw[1]) == "table" and peersRaw[1].instance_id ~= nil and peersRaw[1].result ~= nil then
			return {
				kind = "failed",
				error = "Multiple EasyTier instances on one RPC portal are not supported yet.",
			}
		end

		-- Optional route lookup for relay next-hop hostnames.
		local nextHopByIp: { [string]: string } = {}
		local nextHopByHost: { [string]: string } = {}
		local routeRun = runs.route
		if routeRun ~= nil and not routeRun.timedOut and not routeRun.stdoutTruncated and routeRun.exitCode == 0 then
			local routesRaw = decode(routeRun.stdout)
			if type(routesRaw) == "table" then
				for _, route in routesRaw do
					if type(route) == "table" then
						local nextHop = if type(route.next_hop_hostname) == "string"
							then model.trim(route.next_hop_hostname)
							else ""
						if nextHop ~= "" and nextHop ~= "DIRECT" and nextHop ~= "Local" and nextHop ~= "-" then
							local rIp = stripCidr(route.ipv4)
							if rIp ~= nil then
								nextHopByIp[rIp] = nextHop
							end
							if type(route.hostname) == "string" and route.hostname ~= "" then
								nextHopByHost[route.hostname] = nextHop
							end
						end
					end
				end
			end
		end

		local devices: { Device } = {}
		local bestDirectHost: string? = nil
		local bestDirectLat: number? = nil
		local remoteCount = 0

		for _, row in peersRaw do
			if type(row) == "table" then
				local cost = if type(row.cost) == "string" then model.trim(row.cost) else ""
				local isSelf = string.lower(cost) == "local"
				local ip = stripCidr(row.ipv4) or stripCidr(row.cidr)
				local host = if type(row.hostname) == "string" and model.trim(row.hostname) ~= ""
					then model.trim(row.hostname)
					else (ip or "unknown")
				local rawId = if row.id ~= nil and tostring(row.id) ~= "" then tostring(row.id) else (ip or host)

				local link: Link? = nil
				if not isSelf then
					remoteCount += 1
					local lat = parseNumber(row.lat_ms)
					-- Upstream reports 0.00 when latency has not been measured yet.
					if lat ~= nil and lat <= 0 then
						lat = nil
					end
					local isP2p = string.lower(cost) == "p2p"
					if isP2p then
						local loss = parseNumber(row.loss_rate)
						link = { via = nil, latencyMs = lat, loss = loss }
						if lat ~= nil and (bestDirectLat == nil or lat < bestDirectLat) then
							bestDirectLat = lat
							bestDirectHost = host
						end
					else
						-- Relayed peers report fake 0.0% loss in upstream EasyTier (unwrap_or(0)).
						local via = (if ip ~= nil then nextHopByIp[ip] else nil) or nextHopByHost[host] or "relay"
						link = { via = via, latencyMs = lat, loss = nil }
					end
				end

				table.insert(devices, {
					id = `device:{rawId}`,
					name = host,
					ip = ip,
					isSelf = isSelf,
					online = true,
					os = nil,
					lastSeenEpoch = nil,
					link = link,
				})
			end
		end

		table.sort(devices, model.compareDevices)

		local note: string
		if remoteCount == 0 then
			note = "No peers reachable"
		else
			local peerWord = if remoteCount == 1 then "peer" else "peers"
			if bestDirectHost ~= nil and bestDirectLat ~= nil then
				note = `{remoteCount} {peerWord} · {bestDirectHost} {math.round(bestDirectLat)} ms`
			else
				note = `{remoteCount} {peerWord}`
			end
		end

		return {
			kind = "ready",
			connection = "on",
			name = name,
			label = name,
			note = note,
			locked = locked,
			networks = nil,
			devices = devices,
		}
	end,

	command = function(action: Action, _status: Status, config: Config): Command?
		local unit = managedUnit(config)
		if unit == nil then
			return nil
		end
		if action.kind == "up" then
			return { argv = { "/usr/bin/systemctl", "start", unit }, timeoutMs = 60000 }
		elseif action.kind == "down" then
			return { argv = { "/usr/bin/systemctl", "stop", unit }, timeoutMs = 60000 }
		end
		return nil
	end,

	verify = function(action: Action, status: Status): VerifyOutcome
		if action.kind == "up" then
			if status.kind == "ready" then
				if status.connection == "on" then
					return "achieved"
				elseif status.connection == "pending" then
					return "retry"
				end
				return "failed"
			end
			-- Type=simple services become active slightly before the RPC portal starts listening.
			return "retry"
		elseif action.kind == "down" then
			if status.kind == "ready" then
				if status.connection == "off" then
					return "achieved"
				elseif status.connection == "pending" then
					return "retry"
				end
			end
			return "failed"
		end
		return "failed"
	end,
}

return provider
