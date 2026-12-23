--!strict
-- Shared data types and pure helpers for Netbadge v5.
-- Uses no Noctalia runtime globals so providers and controllers are pure and unit-testable.

export type Run = {
	exitCode: number,
	stdout: string,
	stderr: string,
	timedOut: boolean,
	stdoutTruncated: boolean?,
	stderrTruncated: boolean?,
}

export type Command = {
	argv: { string },
	timeoutMs: number,
}

export type Config = {
	tailscaleEnabled: boolean,
	easytierEnabled: boolean,
	easytierName: string,
	easytierUnit: string,
	easytierRpc: string,
	pollIntervalMs: number,
}

export type Network = {
	id: string,
	name: string,
	detail: string,
	selected: boolean,
}

export type Networks = { kind: "listed", all: { Network } } | { kind: "denied", error: string }

export type Link = {
	-- nil means direct (p2p); a non-empty string names the relay hop (e.g. "relay-box").
	via: string?,
	latencyMs: number?,
	-- Only set when meaningful (never fabricated for relayed peers).
	loss: number?,
}

export type Device = {
	id: string,
	name: string,
	ip: string?,
	isSelf: boolean,
	-- nil means presence is unknown for this provider (e.g. plain WireGuard).
	online: boolean?,
	os: string?,
	lastSeenEpoch: number?,
	link: Link?,
}

export type Status =
	{ kind: "loading" }
	| { kind: "unavailable", reason: string }
	| { kind: "failed", error: string }
	| {
		kind: "ready",
		connection: "on" | "off" | "pending",
		name: string,
		label: string,
		note: string,
		locked: string?,
		networks: Networks?,
		devices: { Device },
	}

export type Action =
	{ id: string, kind: "up" }
	| { id: string, kind: "down" }
	| { id: string, kind: "switch", networkId: string, networkName: string }

export type Snapshot = {
	id: string,
	displayName: string,
	glyph: string,
	revision: number,
	status: Status,
	action: Action?,
	lastError: string?,
}

export type ReadStep = {
	name: string,
	command: Command,
	-- Optional gate evaluated with previous runs; returning false skips this step.
	when: ((runs: { [string]: Run }) -> boolean)?,
}

export type VerifyOutcome = "achieved" | "connect" | "retry" | "failed"
export type JsonDecode = (text: string) -> (any, string?)

export type Provider = {
	id: string,
	displayName: string,
	glyph: string,
	program: string,
	enabled: (config: Config) -> boolean,
	reads: (config: Config) -> { ReadStep },
	parse: (runs: { [string]: Run }, config: Config, decode: JsonDecode) -> Status,
	command: (action: Action, status: Status, config: Config) -> Command?,
	verify: (action: Action, status: Status) -> VerifyOutcome,
}

local M = {}

function M.trim(value: string?): string
	if value == nil then
		return ""
	end
	return (string.gsub(value, "^%s*(.-)%s*$", "%1"))
end

-- Formats a CLI failure without ever echoing stdout, so sensitive output cannot reach toasts.
function M.failure(program: string, run: Run): string
	if run.timedOut or run.exitCode == 124 then
		return `{program} did not finish in time.`
	end
	if run.stdoutTruncated then
		return `{program} output exceeded the capture limit.`
	end
	local stderr = M.trim(run.stderr)
	if stderr ~= "" then
		return stderr
	end
	return `{program} failed with exit code {run.exitCode}.`
end

-- Converts a Gregorian UTC date to Unix epoch days (Howard Hinnant's civil-to-days algorithm).
local function daysFromCivil(year: number, month: number, day: number): number
	local y = if month <= 2 then year - 1 else year
	local era = math.floor(y / 400)
	local yoe = y - era * 400
	local m = month + (if month > 2 then -3 else 9)
	local doy = math.floor((153 * m + 2) / 5) + day - 1
	local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
	return era * 146097 + doe - 719468
end

-- Parses an RFC3339 / ISO-8601 timestamp (Z or +/-HH:MM, optional fractional seconds) to UTC epoch.
function M.parseIsoEpoch(iso: string?): number?
	if iso == nil or iso == "" or string.sub(iso, 1, 5) == "0001-" then
		return nil
	end
	local yearS, monthS, dayS, hourS, minS, secS, tail =
		string.match(iso, "^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)(.*)$")
	if yearS == nil then
		return nil
	end
	local year, month, day = tonumber(yearS), tonumber(monthS), tonumber(dayS)
	local hour, min, sec = tonumber(hourS), tonumber(minS), tonumber(secS)
	if not (year and month and day and hour and min and sec) then
		return nil
	end
	-- Strip optional fractional seconds (.123456789)
	local tz = string.gsub(tail or "", "^%.%d+", "")
	local offsetSeconds = 0
	if tz == "" or tz == "Z" or tz == "z" then
		offsetSeconds = 0
	else
		local sign, offH, offM = string.match(tz, "^([%+%-])(%d%d):?(%d%d)$")
		if sign == nil then
			return nil
		end
		local hNum, mNum = tonumber(offH), tonumber(offM)
		if hNum == nil or mNum == nil then
			return nil
		end
		offsetSeconds = (hNum * 3600 + mNum * 60) * (if sign == "+" then 1 else -1)
	end
	local days = daysFromCivil(year, month, day)
	return days * 86400 + hour * 3600 + min * 60 + sec - offsetSeconds
end

function M.formatRelativeTime(epoch: number?, nowEpoch: number): string
	if epoch == nil then
		return ""
	end
	local delta = nowEpoch - epoch
	if delta < 60 then
		return "just now"
	elseif delta < 3600 then
		return `{math.floor(delta / 60)}m ago`
	elseif delta < 86400 then
		return `{math.floor(delta / 3600)}h ago`
	elseif delta < 30 * 86400 then
		return `{math.floor(delta / 86400)}d ago`
	elseif delta < 365 * 86400 then
		return `{math.floor(delta / (30 * 86400))}mo ago`
	end
	return `{math.floor(delta / (365 * 86400))}y ago`
end

function M.formatLink(link: Link?): string
	if link == nil then
		return ""
	end
	local parts: { string } = {}
	if link.via ~= nil and link.via ~= "" then
		table.insert(parts, `via {link.via}`)
	else
		table.insert(parts, "direct")
	end
	if link.latencyMs ~= nil then
		table.insert(parts, `{math.round(link.latencyMs)} ms`)
	end
	if link.loss ~= nil and link.loss > 0 then
		local rounded = if link.loss >= 1 then string.format("%.0f%%", link.loss) else string.format("%.1f%%", link.loss)
		table.insert(parts, `{rounded} loss`)
	end
	return table.concat(parts, ", ")
end

local function onlineRank(online: boolean?): number
	if online == true then
		return 0
	elseif online == nil then
		return 1
	end
	return 2
end

-- Strict weak ordering: self first, then online, unknown, offline; ties by lowercase name, ip, id.
function M.compareDevices(a: Device, b: Device): boolean
	if a.isSelf ~= b.isSelf then
		return a.isSelf
	end
	local ra, rb = onlineRank(a.online), onlineRank(b.online)
	if ra ~= rb then
		return ra < rb
	end
	local na, nb = string.lower(a.name), string.lower(b.name)
	if na ~= nb then
		return na < nb
	end
	local ia, ib = a.ip or "", b.ip or ""
	if ia ~= ib then
		return ia < ib
	end
	return a.id < b.id
end

function M.deepEqual(a: any, b: any): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	for k, v in a do
		if not M.deepEqual(v, b[k]) then
			return false
		end
	end
	for k in b do
		if a[k] == nil then
			return false
		end
	end
	return true
end

function M.actionLabel(action: Action): string
	if action.kind == "switch" then
		return action.networkName
	elseif action.kind == "up" then
		return "Connecting"
	end
	return "Disconnecting"
end

function M.actionNote(action: Action): string
	if action.kind == "switch" then
		return "Switching…"
	elseif action.kind == "up" then
		return "Connecting…"
	end
	return "Disconnecting…"
end

return M
