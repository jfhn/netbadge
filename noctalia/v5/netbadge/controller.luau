--!strict
-- Per-provider state machine: owns polling, epoch-based stale-read protection, action locking,
-- chained post-switch connect, and bounded verification retries. Pure with respect to Noctalia
-- through the injected `Host` table, so it can be deterministically unit-tested.

local model = require("./model.luau")

type Config = model.Config
type Run = model.Run
type Command = model.Command
type Status = model.Status
type Action = model.Action
type Snapshot = model.Snapshot
type Provider = model.Provider

export type Host = {
	nowMs: () -> number,
	commandExists: (program: string) -> boolean,
	runAsync: (argv: { string }, onResult: (Run) -> (), timeoutMs: number) -> boolean,
	decodeJson: model.JsonDecode,
	onPublish: (snapshot: Snapshot) -> (),
	notifyError: (title: string, body: string) -> (),
}

export type Controller = {
	provider: Provider,
	tick: (self: Controller) -> (),
	requestRefresh: (self: Controller) -> (),
	startAction: (self: Controller, action: Action) -> boolean,
	onConfigChanged: (self: Controller) -> (),
	snapshot: (self: Controller) -> Snapshot,
}

local maxVerifyAttempts = 5
local verifyRetryDelayMs = 1000
local unavailablePollMs = 30000
local maxBackoffMs = 30000

local function actionGoal(providerName: string, action: Action): string
	if action.kind == "switch" then
		return `switch to {action.networkName}`
	elseif action.kind == "up" then
		return `turn {providerName} on`
	end
	return `turn {providerName} off`
end

local function create(provider: Provider, host: Host, getConfig: () -> Config): Controller
	local epoch = 0
	local phase: "idle" | "reading" | "acting" | "verifying" = "idle"
	local status: Status = { kind = "loading" }
	local action: Action? = nil
	local actionRun: Run? = nil
	local lastError: string? = nil
	local verifyAttempts = 0
	local verifyInFlight = false
	local consecutiveFailures = 0
	local nextPollMs = 0
	local refreshWanted = false
	local revision = 0
	local lastPublishedCore: { status: Status, action: Action?, lastError: string? }? = nil

	local function buildSnapshot(): Snapshot
		return {
			id = provider.id,
			displayName = provider.displayName,
			glyph = provider.glyph,
			revision = revision,
			status = status,
			action = action,
			lastError = lastError,
		}
	end

	local function publish(force: boolean?)
		local core = { status = status, action = action, lastError = lastError }
		if not force and lastPublishedCore ~= nil and model.deepEqual(core, lastPublishedCore) then
			return
		end
		revision += 1
		lastPublishedCore = core
		host.onPublish(buildSnapshot())
	end

	local function scheduleNextPoll(failed: boolean)
		local baseMs = math.max(2000, getConfig().pollIntervalMs)
		if failed then
			consecutiveFailures += 1
			local factor = math.min(4, 2 ^ math.min(2, consecutiveFailures - 1))
			nextPollMs = host.nowMs() + math.min(maxBackoffMs, baseMs * factor)
		else
			consecutiveFailures = 0
			nextPollMs = host.nowMs() + baseMs
		end
	end

	local startRead: (forVerify: boolean) -> ()
	local runActionCommand: (act: Action, cmd: Command, actEpoch: number) -> ()

	local function spawnCommand(cmd: Command, onDone: (Run) -> ())
		local started = host.runAsync(cmd.argv, onDone, cmd.timeoutMs)
		if not started then
			onDone({
				exitCode = -1,
				stdout = "",
				stderr = `Could not start {cmd.argv[1] or provider.program}.`,
				timedOut = false,
			})
		end
	end

	local function finishRead(runs: { [string]: Run }, readEpoch: number, forVerify: boolean)
		if readEpoch ~= epoch then
			return
		end
		verifyInFlight = false

		local cfg = getConfig()
		local ok, parsed = pcall(provider.parse, runs, cfg, host.decodeJson)
		local nextStatus: Status = if ok
			then parsed :: Status
			else { kind = "failed", error = `Cannot read {provider.program} output: {tostring(parsed)}` }

		if forVerify and action ~= nil then
			local currentAction = action :: Action
			local outcome = provider.verify(currentAction, nextStatus)
			if outcome == "achieved" then
				status = nextStatus
				action = nil
				actionRun = nil
				lastError = nil
				phase = "idle"
				verifyAttempts = 0
				scheduleNextPoll(false)
				publish()
				if refreshWanted then
					refreshWanted = false
					startRead(false)
				end
				return
			elseif outcome == "connect" then
				-- E.g. Tailscale switched to a stopped account: chain `up` under the same lock.
				status = nextStatus
				local upAction: Action = { id = currentAction.id, kind = "up" }
				local upCmd = provider.command(upAction, nextStatus, cfg)
				if upCmd ~= nil then
					action = upAction
					actionRun = nil
					phase = "acting"
					verifyAttempts = 0
					publish()
					runActionCommand(upAction, upCmd, readEpoch)
					return
				end
			elseif outcome == "retry" then
				local cmdFailed = actionRun ~= nil and (actionRun.timedOut or actionRun.exitCode ~= 0)
				if not cmdFailed and verifyAttempts < maxVerifyAttempts then
					-- Avoid flashing a transient RPC-not-ready error while the unit warms up.
					if nextStatus.kind ~= "failed" then
						status = nextStatus
					end
					verifyAttempts += 1
					phase = "verifying"
					nextPollMs = host.nowMs() + verifyRetryDelayMs
					publish()
					return
				end
			end

			-- Terminal failure or unverified action: release the lock and report once.
			status = nextStatus
			local goal = actionGoal(provider.displayName, currentAction)
			local reason: string
			if actionRun ~= nil and (actionRun.timedOut or actionRun.exitCode ~= 0) then
				reason = model.failure(provider.program, actionRun)
			elseif nextStatus.kind == "failed" then
				reason = nextStatus.error
			else
				reason = `{provider.displayName} did not reach the requested state.`
			end
			action = nil
			actionRun = nil
			lastError = reason
			phase = "idle"
			verifyAttempts = 0
			scheduleNextPoll(nextStatus.kind == "failed")
			publish()
			host.notifyError(`Could not {goal}`, reason)
			if refreshWanted then
				refreshWanted = false
				startRead(false)
			end
			return
		end

		status = nextStatus

		phase = "idle"
		if nextStatus.kind ~= "failed" then
			lastError = nil
		end
		scheduleNextPoll(nextStatus.kind == "failed")
		publish()
		if refreshWanted then
			refreshWanted = false
			startRead(false)
		end
	end

	startRead = function(forVerify: boolean)
		local cfg = getConfig()
		if not provider.enabled(cfg) then
			phase = "idle"
			action = nil
			status = { kind = "unavailable", reason = "Disabled in settings." }
			nextPollMs = host.nowMs() + unavailablePollMs
			publish()
			return
		end
		if not host.commandExists(provider.program) then
			phase = "idle"
			action = nil
			status = { kind = "unavailable", reason = `{provider.program} is not installed.` }
			nextPollMs = host.nowMs() + unavailablePollMs
			publish()
			return
		end

		local readEpoch = epoch
		if forVerify then
			phase = "verifying"
			verifyInFlight = true
		else
			phase = "reading"
		end

		local steps = provider.reads(cfg)
		local runs: { [string]: Run } = {}

		local function runStep(index: number)
			if readEpoch ~= epoch then
				return
			end
			while index <= #steps do
				local step = steps[index]
				if step.when == nil or step.when(runs) then
					spawnCommand(step.command, function(run: Run)
						if readEpoch ~= epoch then
							return
						end
						runs[step.name] = run
						runStep(index + 1)
					end)
					return
				end
				index += 1
			end
			finishRead(runs, readEpoch, forVerify)
		end

		runStep(1)
	end

	runActionCommand = function(act: Action, cmd: Command, actEpoch: number)
		spawnCommand(cmd, function(run: Run)
			if actEpoch ~= epoch then
				return
			end
			actionRun = run
			startRead(true)
		end)
	end

	local self: Controller = {
		provider = provider,

		tick = function(_self: Controller)
			local now = host.nowMs()
			if phase == "verifying" then
				if not verifyInFlight and now >= nextPollMs then
					startRead(true)
				end
				return
			end
			if phase ~= "idle" then
				return
			end
			if refreshWanted or now >= nextPollMs then
				refreshWanted = false
				startRead(false)
			end
		end,

		requestRefresh = function(_self: Controller)
			if phase == "idle" then
				refreshWanted = false
				startRead(false)
			else
				refreshWanted = true
			end
		end,

		startAction = function(_self: Controller, nextAction: Action): boolean
			if action ~= nil or phase == "acting" or phase == "verifying" then
				return false
			end
			local cfg = getConfig()
			if not provider.enabled(cfg) or not host.commandExists(provider.program) then
				return false
			end
			local cmd = provider.command(nextAction, status, cfg)
			if cmd == nil then
				return false
			end

			-- Increment epoch so any in-flight pre-action read is discarded when it finishes.
			epoch += 1
			local actEpoch = epoch
			phase = "acting"
			action = nextAction
			actionRun = nil
			lastError = nil
			verifyAttempts = 0
			verifyInFlight = false
			refreshWanted = false
			publish()
			runActionCommand(nextAction, cmd, actEpoch)
			return true
		end,

		onConfigChanged = function(_self: Controller)
			if phase == "acting" or phase == "verifying" then
				refreshWanted = true
				return
			end
			epoch += 1
			phase = "idle"
			consecutiveFailures = 0
			nextPollMs = 0
			startRead(false)
		end,

		snapshot = function(_self: Controller): Snapshot
			return buildSnapshot()
		end,
	}

	return self
end

return {
	create = create,
}
