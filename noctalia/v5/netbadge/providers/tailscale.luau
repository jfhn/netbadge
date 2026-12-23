--!strict
-- Pure Tailscale provider. Preserves Netbadge v4 semantics:
-- - `tailscale switch` may exit non-zero after selecting a stopped account; judge by status.
-- - Switching to a stopped account chains `tailscale up` under the same action lock.
-- - Denied network listing keeps status and devices visible, while locking toggle/switch.

local model = require("../model.luau")

type Config = model.Config
type Run = model.Run
type Status = model.Status
type Network = model.Network
type Networks = model.Networks
type Device = model.Device
type Action = model.Action
type Command = model.Command
type ReadStep = model.ReadStep
type VerifyOutcome = model.VerifyOutcome
type JsonDecode = model.JsonDecode

local states: { [string]: { connection: "on" | "off" | "pending", label: string?, note: string } } = {
	Running = { connection = "on", label = nil, note = "Connected" },
	Stopped = { connection = "off", label = "Off", note = "Tailscale is off" },
	NoState = { connection = "pending", label = "Starting", note = "Tailscale is starting" },
	Starting = { connection = "pending", label = "Starting", note = "Tailscale is starting" },
	NeedsLogin = {
		connection = "pending",
		label = "Login needed",
		note = "Log in with `tailscale up` in a terminal",
	},
	NeedsMachineAuth = {
		connection = "pending",
		label = "Not approved",
		note = "An admin must approve this device",
	},
}

local function endsWith(text: string, suffix: string): boolean
	return #text >= #suffix and string.sub(text, -#suffix) == suffix
end

local function shortDnsName(dnsName: string?, hostName: string?): string
	if type(dnsName) == "string" and dnsName ~= "" then
		local dot = string.find(dnsName, ".", 1, true)
		local first = if dot then string.sub(dnsName, 1, dot - 1) else dnsName
		if first ~= "" then
			return first
		end
	end
	if type(hostName) == "string" and hostName ~= "" then
		return hostName
	end
	return "unknown"
end

local function makeDevice(node: any, isSelf: boolean): Device
	local ips = if type(node.TailscaleIPs) == "table" then node.TailscaleIPs else {}
	local ip = if type(ips[1]) == "string" and ips[1] ~= "" then ips[1] else nil
	local name = shortDnsName(node.DNSName, node.HostName)
	local online = node.Online == true
	local lastSeenEpoch = if online then nil else model.parseIsoEpoch(node.LastSeen)
	local link: model.Link? = nil
	if not isSelf and online and type(node.CurAddr) == "string" and node.CurAddr ~= "" then
		link = { via = nil }
	end
	return {
		id = `device:{ip or name}`,
		name = name,
		ip = ip,
		isSelf = isSelf,
		online = online,
		os = if type(node.OS) == "string" and node.OS ~= "" then node.OS else nil,
		lastSeenEpoch = lastSeenEpoch,
		link = link,
	}
end

local function isShownPeer(peer: any): boolean
	if type(peer) ~= "table" then
		return false
	end
	if not peer.InNetworkMap then
		return false
	end
	if type(peer.TailscaleIPs) ~= "table" or #peer.TailscaleIPs == 0 then
		return false
	end
	if peer.ShareeNode then
		return false
	end
	if type(peer.DNSName) == "string" and endsWith(peer.DNSName, ".mullvad.ts.net.") then
		return false
	end
	return true
end

local provider: model.Provider = {
	id = "tailscale",
	displayName = "Tailscale",
	glyph = "network",
	program = "tailscale",

	enabled = function(config: Config): boolean
		return config.tailscaleEnabled
	end,

	reads = function(_config: Config): { ReadStep }
		return {
			{
				name = "status",
				command = { argv = { "tailscale", "status", "--json" }, timeoutMs = 10000 },
			},
			{
				name = "networks",
				command = { argv = { "tailscale", "switch", "--list", "--json" }, timeoutMs = 10000 },
				when = function(runs)
					local statusRun = runs.status
					return statusRun ~= nil
						and not statusRun.timedOut
						and not statusRun.stdoutTruncated
						and statusRun.exitCode == 0
				end,
			},
		}
	end,

	parse = function(runs: { [string]: Run }, _config: Config, decode: JsonDecode): Status
		local statusRun = runs.status
		if statusRun == nil then
			return { kind = "failed", error = "Missing tailscale status result." }
		end
		if statusRun.timedOut or statusRun.stdoutTruncated or statusRun.exitCode ~= 0 then
			return { kind = "failed", error = model.failure("tailscale", statusRun) }
		end

		local parsed, decodeErr = decode(statusRun.stdout)
		if type(parsed) ~= "table" then
			return {
				kind = "failed",
				error = `Cannot read tailscale status: {decodeErr or "invalid JSON"}`,
			}
		end

		local backendState = parsed.BackendState
		local state = if type(backendState) == "string" then states[backendState] else nil
		if state == nil then
			return { kind = "failed", error = `Unknown Tailscale state "{tostring(backendState)}".` }
		end

		local networksRun = runs.networks
		local networks: Networks
		local locked: string? = nil
		if networksRun == nil or networksRun.timedOut or networksRun.stdoutTruncated or networksRun.exitCode ~= 0 then
			local errMsg = if networksRun ~= nil
				then model.failure("tailscale", networksRun)
				else "Cannot list Tailscale networks."
			networks = { kind = "denied", error = errMsg }
			locked = "Operator permission required (`sudo tailscale set --operator=$USER`)."
		else
			local rawList, netErr = decode(networksRun.stdout)
			if netErr ~= nil then
				networks = { kind = "denied", error = `Cannot read networks: {netErr}` }
				locked = "Cannot list Tailscale networks."
			else
				-- Note: `json.decode("null")` returns nil with no error -> valid empty list.
				local list: { Network } = {}
				if type(rawList) == "table" then
					for _, entry in rawList do
						if type(entry) == "table" then
							local nickname = if type(entry.nickname) == "string" then entry.nickname else ""
							local tailnet = if type(entry.tailnet) == "string" then entry.tailnet else ""
							local account = if type(entry.account) == "string" then entry.account else ""
							local named = nickname ~= "" and nickname ~= account
							local netName = if named
								then nickname
								elseif tailnet ~= "" then tailnet
								else account
							local detail = if named then tailnet else account
							table.insert(list, {
								id = tostring(entry.id or netName),
								name = netName,
								detail = if detail == netName then "" else detail,
								selected = entry.selected == true,
							})
						end
					end
				end
				networks = { kind = "listed", all = list }
			end
		end

		local selected: Network? = nil
		if networks.kind == "listed" then
			for _, net in networks.all do
				if net.selected then
					selected = net
					break
				end
			end
		end

		local devices: { Device } = {}
		if state.connection == "on" then
			if type(parsed.Self) == "table" then
				table.insert(devices, makeDevice(parsed.Self, true))
			end
			if type(parsed.Peer) == "table" then
				for _, peer in parsed.Peer do
					if isShownPeer(peer) then
						table.insert(devices, makeDevice(peer, false))
					end
				end
			end
			table.sort(devices, model.compareDevices)
		end

		local currentTailnet = if type(parsed.CurrentTailnet) == "table"
				and type(parsed.CurrentTailnet.Name) == "string"
				and parsed.CurrentTailnet.Name ~= ""
			then parsed.CurrentTailnet.Name
			else nil
		local name = if selected ~= nil then selected.name elseif currentTailnet ~= nil then currentTailnet else "Tailscale"

		return {
			kind = "ready",
			connection = state.connection,
			name = name,
			label = state.label or name,
			note = state.note,
			locked = locked,
			networks = networks,
			devices = devices,
		}
	end,

	command = function(action: Action, _status: Status, _config: Config): Command?
		if action.kind == "switch" then
			return { argv = { "tailscale", "switch", action.networkId }, timeoutMs = 15000 }
		elseif action.kind == "up" then
			return { argv = { "tailscale", "up" }, timeoutMs = 15000 }
		elseif action.kind == "down" then
			return { argv = { "tailscale", "down" }, timeoutMs = 15000 }
		end
		return nil
	end,

	verify = function(action: Action, status: Status): VerifyOutcome
		if status.kind ~= "ready" then
			return "failed"
		end
		if action.kind == "switch" then
			local networks = status.networks
			if networks ~= nil and networks.kind == "listed" then
				for _, net in networks.all do
					if net.selected and net.id == action.networkId then
						if status.connection == "off" then
							return "connect"
						end
						return "achieved"
					end
				end
			end
			return "failed"
		elseif action.kind == "up" then
			return if status.connection == "on" then "achieved" else "failed"
		elseif action.kind == "down" then
			return if status.connection == "off" then "achieved" else "failed"
		end
		return "failed"
	end,
}

return provider
