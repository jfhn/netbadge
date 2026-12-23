--!strict
-- Declarative Noctalia v5 bar widget for Netbadge.
-- Displays all active VPN providers side-by-side by default, or a single pinned provider
-- via the per-widget `provider` setting. Caches bar orientation outside state watchers.

local model = require("./model.luau")
local providers = require("./providers/init.luau")

type Snapshot = model.Snapshot
type ProviderMeta = { id: string, displayName: string, glyph: string }

local panelId = "jfhn/netbadge:panel"
local isVertical = barWidget.isVertical()
local providerList: { ProviderMeta } = noctalia.state.get("providers") or {}
local snapshots: { [string]: Snapshot } = {}
local nonceCounter = 0

local function nextNonce(): string
	nonceCounter += 1
	return `{noctalia.nowMs()}-{nonceCounter}`
end

local function widgetProviderFilter(): string
	local value = noctalia.getConfig("provider")
	if type(value) == "string" and value ~= "" then
		return value
	end
	return "all"
end

local function showLabelsSetting(): boolean
	return noctalia.getConfig("show_labels") ~= false
end

local function visibleSnapshots(): { Snapshot }
	local filter = widgetProviderFilter()
	local result: { Snapshot } = {}

	if filter ~= "all" then
		local snap = snapshots[filter]
		if snap ~= nil and snap.status.kind ~= "unavailable" then
			table.insert(result, snap)
		end
		return result
	end

	for _, meta in providerList do
		local snap = snapshots[meta.id]
		if snap ~= nil and snap.status.kind ~= "unavailable" then
			table.insert(result, snap)
		end
	end
	return result
end

local function tooltipSummary(snap: Snapshot): (string, string)
	local st = snap.status
	local act = snap.action
	local title = if st.kind == "ready" and st.name ~= snap.displayName
		then `{snap.displayName} ({st.name})`
		else snap.displayName

	if act ~= nil then
		return title, model.actionNote(act)
	elseif st.kind == "failed" then
		return title, st.error
	elseif st.kind == "loading" then
		return title, `Asking {snap.displayName}…`
	elseif st.kind == "unavailable" then
		return title, st.reason
	end

	-- Ready
	if st.connection == "on" then
		local total = #st.devices
		local hasOffline = false
		local onlineCount = 0
		for _, dev in st.devices do
			if dev.online == true then
				onlineCount += 1
			elseif dev.online == false then
				hasOffline = true
			end
		end
		if hasOffline and total > 0 then
			return title, `{st.note} · {onlineCount}/{total} online`
		end
		return title, st.note
	end
	return title, st.note
end

local function render()
	local visible = visibleSnapshots()
	local showLabels = showLabelsSetting()

	if #visible == 0 then
		barWidget.render(ui.row({ align = "center" }, {
			ui.glyph({ name = "network-off", size = 14, color = "on_surface_variant", opacity = 0.55 }),
		}))
		barWidget.setTooltip("Netbadge: No VPN provider active")
		return
	end

	local multi = #visible > 1
	local tooltipRows: { { key: string, value: string } } = {}
	local children: { any } = {}

	for idx, snap in visible do
		local st = snap.status
		local act = snap.action
		local failed = st.kind == "failed"
		local connected = st.kind == "ready" and st.connection == "on" and act == nil
		local isOff = st.kind == "ready" and st.connection == "off" and act == nil
		local dimmed = not connected and not failed

		local glyphColor = if failed then "error" elseif connected then "primary" else "on_surface_variant"
		local textColor = if failed then "error" else "on_surface"

		local k, v = tooltipSummary(snap)
		table.insert(tooltipRows, { key = k, value = v })

		if isVertical then
			table.insert(
				children,
				ui.glyph({
					key = `glyph:{snap.id}`,
					name = snap.glyph,
					size = 14,
					color = glyphColor,
					opacity = if dimmed then 0.55 else 1,
				})
			)
		else
			if idx > 1 then
				table.insert(
					children,
					ui.box({
						key = `sep:{snap.id}`,
						width = 1,
						height = 12,
						fill = "outline_variant/0.5",
					})
				)
			end

			local label = ""
			if showLabels then
				if act ~= nil then
					label = model.actionLabel(act)
				elseif failed then
					label = "!"
				elseif st.kind == "ready" then
					-- In multi-provider mode, an off VPN stays visible as a dimmed icon without noisy text.
					if not (isOff and multi) then
						label = st.label
					end
				end
			end

			local segChildren: { any } = {
				ui.glyph({ name = snap.glyph, size = 14, color = glyphColor }),
			}
			if label ~= "" then
				table.insert(
					segChildren,
					ui.label({
						text = label,
						color = textColor,
						maxWidth = 140,
						maxLines = 1,
					})
				)
			end

			table.insert(
				children,
				ui.row({
					key = `seg:{snap.id}`,
					gap = 5,
					align = "center",
					opacity = if dimmed then 0.55 else 1,
				}, segChildren)
			)
		end
	end

	local container = if isVertical then ui.column else ui.row
	barWidget.render(container({ gap = if isVertical then 6 else 8, align = "center" }, children))
	barWidget.setTooltip(tooltipRows)
end

-- Seed from existing shared state and watch for updates.
for _, provider in providers do
	local initial = noctalia.state.get(`snapshot.{provider.id}`)
	if type(initial) == "table" then
		snapshots[provider.id] = initial
	end
	noctalia.state.watch(`snapshot.{provider.id}`, function(value: any)
		if type(value) == "table" then
			snapshots[provider.id] = value
			render()
		end
	end)
end

noctalia.state.watch("providers", function(value: any)
	if type(value) == "table" then
		providerList = value
		render()
	end
end)

noctalia.setUpdateInterval(5000)
render()

function update()
	-- Refresh cached orientation outside state-watch callbacks (v5.4.1 quirk).
	local nextVertical = barWidget.isVertical()
	if nextVertical ~= isVertical then
		isVertical = nextVertical
	end
	render()
end

function onClick()
	local filter = widgetProviderFilter()
	if filter ~= "all" then
		noctalia.state.set("panel_intent", {
			provider = filter,
			nonce = nextNonce(),
			atMs = noctalia.nowMs(),
		})
	end
	noctalia.togglePanel(panelId)
end

function onRightClick()
	local filter = widgetProviderFilter()
	noctalia.state.set("refresh", {
		provider = if filter ~= "all" then filter else nil,
		nonce = nextNonce(),
	})
end
