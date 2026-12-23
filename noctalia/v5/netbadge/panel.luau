--!strict
-- Hybrid Header-as-Tabs panel for Netbadge v5.
-- Fixed provider rows on top keep every VPN's status and toggle visible at once;
-- selecting a provider switches the scrollable body below. Supports full keyboard navigation.

local model = require("./model.luau")
local providers = require("./providers/init.luau")

type Snapshot = model.Snapshot
type Network = model.Network
type Device = model.Device
type ProviderMeta = { id: string, displayName: string, glyph: string }

type BodyRow =
	{ key: string, kind: "network", network: Network }
	| { key: string, kind: "device", device: Device }
	| { key: string, kind: "offline_toggle", count: number }

local clear = "#00000000"
local intentFreshMs = 3000

local isOpen = false
local providerList: { ProviderMeta } = noctalia.state.get("providers") or {}
local snapshots: { [string]: Snapshot } = {}
local serviceGen: string = tostring(noctalia.state.get("service_gen") or "")
local selectedId: string? = nil
local cursorKey: string? = nil
local hoveredKey: string? = nil
local offlineExpanded: { [string]: boolean } = {}
local lastIntentNonce: string? = nil
local reqSeq = 0

local function nextId(): string
	reqSeq += 1
	return `{noctalia.nowMs()}-{reqSeq}`
end

local function visibleProviders(): { Snapshot }
	local result: { Snapshot } = {}
	for _, meta in providerList do
		local snap = snapshots[meta.id]
		if snap ~= nil and snap.status.kind ~= "unavailable" then
			table.insert(result, snap)
		end
	end
	return result
end

local function ensureSelection(visible: { Snapshot }): Snapshot?
	if #visible == 0 then
		selectedId = nil
		return nil
	end
	if selectedId ~= nil then
		for _, snap in visible do
			if snap.id == selectedId then
				return snap
			end
		end
	end
	selectedId = visible[1].id
	return visible[1]
end

local function sendRequest(providerId: string, payload: { [string]: any })
	if serviceGen == "" then
		serviceGen = tostring(noctalia.state.get("service_gen") or "")
	end
	local req: { [string]: any } = {
		id = nextId(),
		gen = serviceGen,
	}
	for k, v in payload do
		req[k] = v
	end
	noctalia.state.set(`request.{providerId}`, req)
end

local function triggerRefresh(providerId: string?)
	noctalia.state.set("refresh", {
		provider = providerId,
		nonce = nextId(),
	})
end

local function toggleProvider(snap: Snapshot, wantOn: boolean)
	if snap.action ~= nil then
		return
	end
	local st = snap.status
	if st.kind ~= "ready" or st.locked ~= nil or st.connection == "pending" then
		return
	end
	sendRequest(snap.id, { kind = if wantOn then "up" else "down" })
end

local function chooseNetwork(snap: Snapshot, net: Network)
	if snap.action ~= nil or snap.status.kind ~= "ready" then
		return
	end
	if not net.selected then
		sendRequest(snap.id, { kind = "switch", networkId = net.id, networkName = net.name })
	elseif snap.status.connection == "off" then
		sendRequest(snap.id, { kind = "up" })
	end
end

local function copyDeviceIp(device: Device)
	if device.ip == nil or device.ip == "" then
		return
	end
	if noctalia.copyToClipboard(device.ip, "text/plain") then
		noctalia.notify(`Copied {device.ip}`, device.name)
	else
		noctalia.notifyError("Clipboard", `Could not copy {device.ip}.`)
	end
end

-- Splits devices into active (self / online / unknown) and offline buckets.
local function splitDevices(devices: { Device }): ({ Device }, { Device })
	local active: { Device } = {}
	local offline: { Device } = {}
	for _, dev in devices do
		if dev.isSelf or dev.online ~= false then
			table.insert(active, dev)
		else
			table.insert(offline, dev)
		end
	end
	return active, offline
end

-- Builds the ordered list of keyboard-navigable rows for the currently selected provider.
local function buildBodyRows(snap: Snapshot?): { BodyRow }
	local rows: { BodyRow } = {}
	if snap == nil or snap.status.kind ~= "ready" then
		return rows
	end
	local st = snap.status
	if st.networks ~= nil and st.networks.kind == "listed" then
		for _, net in st.networks.all do
			table.insert(rows, { key = `net:{net.id}`, kind = "network", network = net })
		end
	end
	local active, offline = splitDevices(st.devices)
	for _, dev in active do
		table.insert(rows, { key = dev.id, kind = "device", device = dev })
	end
	if #offline > 0 then
		table.insert(rows, { key = `offline:{snap.id}`, kind = "offline_toggle", count = #offline })
		if offlineExpanded[snap.id] == true then
			for _, dev in offline do
				table.insert(rows, { key = dev.id, kind = "device", device = dev })
			end
		end
	end
	return rows
end

local function deviceDetail(dev: Device, nowEpoch: number): string
	if dev.isSelf then
		return "this device"
	end
	local parts: { string } = {}
	if dev.os ~= nil and dev.os ~= "" then
		table.insert(parts, dev.os)
	end
	local linkText = model.formatLink(dev.link)
	if linkText ~= "" then
		table.insert(parts, linkText)
	end
	if dev.online == false and dev.lastSeenEpoch ~= nil then
		local rel = model.formatRelativeTime(dev.lastSeenEpoch, nowEpoch)
		if rel ~= "" then
			table.insert(parts, rel)
		end
	end
	return table.concat(parts, " · ")
end

local render: () -> ()

local function providerSubtitle(snap: Snapshot): (string, string)
	local act = snap.action
	if act ~= nil then
		return model.actionNote(act), "on_surface_variant"
	end
	local st = snap.status
	if st.kind == "loading" then
		return `Asking {snap.displayName}…`, "on_surface_variant"
	elseif st.kind == "failed" then
		return st.error, "error"
	elseif st.kind == "unavailable" then
		return st.reason, "on_surface_variant"
	end
	if st.connection == "on" then
		local active, offline = splitDevices(st.devices)
		if #offline > 0 then
			return `{st.note} · {#active} of {#st.devices} online`, "on_surface_variant"
		end
	end
	return st.note, "on_surface_variant"
end

local function providerTitle(snap: Snapshot): string
	local act = snap.action
	if act ~= nil and act.kind == "switch" then
		return act.networkName
	end
	if snap.status.kind == "ready" then
		return snap.status.name
	end
	return snap.displayName
end

local function renderProviderRow(snap: Snapshot, selected: boolean, multi: boolean): any
	local st = snap.status
	local act = snap.action
	local failed = st.kind == "failed"
	local connected = st.kind == "ready" and st.connection == "on" and act == nil
	local subtitle, subColor = providerSubtitle(snap)
	local title = providerTitle(snap)

	local showToggle = st.kind == "ready" and st.connection ~= "pending" and st.locked == nil
	local toggleChecked = if act ~= nil then act.kind ~= "down" else (st.kind == "ready" and st.connection == "on")
	local toggleEnabled = act == nil and st.kind == "ready" and st.locked == nil

	local rowKey = `prov:{snap.id}`
	local isHovered = hoveredKey == rowKey
	local bg = if multi and selected
		then "primary/0.12"
		elseif multi and isHovered then "surface_variant/0.6"
		else clear
	local borderCol = if multi and selected then "primary/0.45" else clear

	local nameChildren: { any } = {
		ui.label({
			text = title,
			fontSize = if multi then 14 else 16,
			fontWeight = "bold",
			color = "on_surface",
			maxLines = 1,
		}),
	}
	if multi and title ~= snap.displayName then
		table.insert(
			nameChildren,
			ui.row({ fill = "on_surface/0.07", radius = 4, paddingH = 5, paddingV = 1 }, {
				ui.label({
					text = snap.displayName,
					fontSize = 10,
					color = "on_surface_variant",
					maxLines = 1,
				}),
			})
		)
	end

	local rowChildren: { any } = {}
	if multi then
		table.insert(
			rowChildren,
			ui.box({
				width = 3,
				height = 24,
				radius = 2,
				fill = if selected then "primary" else clear,
			})
		)
	end

	table.insert(
		rowChildren,
		ui.glyph({
			name = snap.glyph,
			size = 18,
			color = if failed then "error" elseif connected then "primary" else "on_surface_variant",
			opacity = if connected or failed then 1 else 0.65,
		})
	)

	table.insert(
		rowChildren,
		ui.column({ flexGrow = 1, gap = 1 }, {
			ui.row({ gap = 6, align = "center" }, nameChildren),
			ui.label({
				text = subtitle,
				fontSize = 11.5,
				color = subColor,
				maxLines = if failed then 2 else 1,
			}),
		})
	)

	if showToggle then
		table.insert(
			rowChildren,
			ui.toggle({
				key = `toggle:{snap.id}`,
				checked = toggleChecked,
				enabled = toggleEnabled,
				onChange = function(val: string)
					toggleProvider(snap, val == "true")
				end,
			})
		)
	elseif st.kind == "ready" and st.locked ~= nil then
		table.insert(
			rowChildren,
			ui.glyph({
				name = "lock",
				size = 15,
				color = "on_surface_variant",
				opacity = 0.55,
			})
		)
	end

	local props: { [string]: any } = {
		key = rowKey,
		gap = 10,
		paddingH = if multi then 10 else 4,
		paddingV = if multi then 8 else 4,
		align = "center",
		radius = 9,
		fill = bg,
		border = borderCol,
		borderWidth = if multi then 1 else 0,
		tooltip = if st.kind == "ready" and st.locked ~= nil then st.locked else nil,
	}
	if multi then
		props.onClick = function()
			if selectedId ~= snap.id then
				selectedId = snap.id
				cursorKey = nil
				render()
			end
		end
		props.onHover = function(entered: string)
			if entered == "true" then
				hoveredKey = rowKey
				render()
			elseif hoveredKey == rowKey then
				hoveredKey = nil
				render()
			end
		end
	end

	return ui.row(props, rowChildren)
end

local function renderActionRow(
	key: string,
	glyphName: string,
	glyphColor: string,
	name: string,
	detail: string,
	trailing: string,
	dimmed: boolean,
	onClick: () -> ()
): any
	local focused = cursorKey == key or hoveredKey == key
	local rowChildren: { any } = {
		ui.glyph({
			name = glyphName,
			size = 13,
			color = glyphColor,
		}),
		ui.label({
			text = name,
			fontSize = 13,
			fontWeight = "medium",
			color = "on_surface",
			opacity = if dimmed then 0.6 else 1,
			maxLines = 1,
		}),
	}
	if detail ~= "" then
		table.insert(
			rowChildren,
			ui.label({
				text = detail,
				fontSize = 11.5,
				color = "on_surface_variant",
				opacity = if dimmed then 0.55 else 0.78,
				flexGrow = 1,
				maxLines = 1,
			})
		)
	else
		table.insert(rowChildren, ui.spacer({ flexGrow = 1 }))
	end
	if trailing ~= "" then
		table.insert(
			rowChildren,
			ui.label({
				text = trailing,
				fontSize = 11.5,
				color = "on_surface_variant",
				opacity = if dimmed then 0.55 else 0.9,
				maxLines = 1,
			})
		)
	end

	return ui.row({
		key = key,
		gap = 8,
		paddingH = 8,
		paddingV = 6,
		align = "center",
		radius = 7,
		fill = if focused then "surface_variant" else clear,
		onClick = onClick,
		onHover = function(entered: string)
			if entered == "true" then
				hoveredKey = key
				render()
			elseif hoveredKey == key then
				hoveredKey = nil
				render()
			end
		end,
	}, rowChildren)
end

render = function()
	if not isOpen then
		return
	end

	local visible = visibleProviders()
	local current = ensureSelection(visible)
	local multi = #visible > 1
	local nowEpoch = os.time()

	-- Empty state: neither Tailscale nor EasyTier installed/enabled.
	if current == nil then
		panel.render(ui.column({ flexGrow = 1, gap = 10, align = "stretch" }, {
			ui.row({ align = "center", gap = 8 }, {
				ui.glyph({ name = "network-off", size = 18, color = "on_surface_variant" }),
				ui.label({ text = "Netbadge", fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
				ui.button({
					key = "open-settings",
					glyph = "settings",
					glyphSize = 15,
					variant = "ghost",
					controlSize = "sm",
					tooltip = "Plugin settings",
					onClick = noctalia.openSettings,
				}),
			}),
			ui.label({
				text = "No VPN provider is installed or enabled. Install tailscale or easytier-cli, or check plugin settings.",
				fontSize = 12.5,
				color = "on_surface_variant",
				maxLines = 3,
			}),
		}))
		return
	end

	-- Keep cursor valid across polling refreshes.
	local bodyRows = buildBodyRows(current)
	if cursorKey ~= nil then
		local found = false
		for _, row in bodyRows do
			if row.key == cursorKey then
				found = true
				break
			end
		end
		if not found then
			cursorKey = if #bodyRows > 0 then bodyRows[1].key else nil
		end
	end

	-- Top pinned provider rows + settings shortcut.
	local headerNodes: { any } = {}
	if multi then
		for _, snap in visible do
			table.insert(headerNodes, renderProviderRow(snap, snap.id == current.id, true))
		end
	else
		table.insert(
			headerNodes,
			ui.row({ gap = 6, align = "center" }, {
				ui.column({ flexGrow = 1 }, { renderProviderRow(current, true, false) }),
				ui.button({
					key = "open-settings",
					glyph = "settings",
					glyphSize = 15,
					variant = "ghost",
					controlSize = "sm",
					tooltip = "Plugin settings",
					onClick = noctalia.openSettings,
				}),
			})
		)
	end

	-- Selected provider body content.
	local bodyNodes: { any } = {}
	local st = current.status

	if st.kind == "ready" then
		if st.networks ~= nil and st.networks.kind == "denied" then
			local errSingleLine = model.trim(string.gsub(st.networks.error, "%s+", " "))
			local needsOperator = string.find(string.lower(errSingleLine), "operator", 1, true) ~= nil
				or string.find(string.lower(errSingleLine), "profiles access denied", 1, true) ~= nil
			if needsOperator then
				local user = noctalia.getenv("USER") or "$USER"
				local fixCmd = `sudo tailscale set --operator={user}`
				table.insert(
					bodyNodes,
					ui.row({
						key = "denied:operator",
						gap = 8,
						paddingH = 10,
						paddingV = 8,
						align = "center",
						radius = 8,
						fill = "error/0.12",
					}, {
						ui.column({ flexGrow = 1, gap = 2 }, {
							ui.label({
								text = "Account switching & toggle locked",
								fontSize = 12,
								fontWeight = "semibold",
								color = "error",
								maxLines = 1,
							}),
							ui.label({
								text = `Run once: {fixCmd}`,
								fontSize = 11,
								color = "on_surface_variant",
								maxLines = 1,
							}),
						}),
						ui.button({
							key = "copy-operator-cmd",
							text = "Copy",
							glyph = "copy",
							variant = "secondary",
							controlSize = "sm",
							onClick = function()
								if noctalia.copyToClipboard(fixCmd, "text/plain") then
									noctalia.notify("Copied command", fixCmd)
								end
							end,
						}),
					})
				)
			else
				table.insert(
					bodyNodes,
					ui.label({
						text = `Cannot list networks: {errSingleLine}`,
						fontSize = 12,
						color = "error",
						maxLines = 2,
					})
				)
			end
		elseif st.networks ~= nil and st.networks.kind == "listed" and #st.networks.all > 0 then
			table.insert(
				bodyNodes,
				ui.label({
					text = "Networks",
					fontSize = 11.5,
					fontWeight = "semibold",
					color = "primary",
				})
			)
			for _, net in st.networks.all do
				local switching = current.action ~= nil
					and current.action.kind == "switch"
					and current.action.networkId == net.id
				table.insert(
					bodyNodes,
					renderActionRow(
						`net:{net.id}`,
						if switching then "loader-2" elseif net.selected then "circle-check" else "circle",
						if net.selected or switching then "primary" else "on_surface_variant",
						net.name,
						"",
						net.detail,
						false,
						function()
							chooseNetwork(current, net)
						end
					)
				)
			end
		end

		local active, offline = splitDevices(st.devices)
		if #st.devices > 0 then
			local heading: string
			if #offline > 0 then
				heading = `Devices · {#active} of {#st.devices} online`
			elseif st.networks == nil then
				local remote = 0
				for _, d in active do
					if not d.isSelf then
						remote += 1
					end
				end
				heading = if remote == 0
					then "Peers · none reachable"
					elseif remote == 1 then "Peers · 1 reachable"
					else `Peers · {remote} reachable`
			else
				heading = `Devices · {#active} online`
			end

			table.insert(
				bodyNodes,
				ui.row({ paddingV = 2 }, {
					ui.label({
						text = heading,
						fontSize = 11.5,
						fontWeight = "semibold",
						color = "primary",
					}),
				})
			)

			for _, dev in active do
				table.insert(
					bodyNodes,
					renderActionRow(
						dev.id,
						"circle-filled",
						"primary",
						dev.name,
						deviceDetail(dev, nowEpoch),
						dev.ip or "",
						false,
						function()
							copyDeviceIp(dev)
						end
					)
				)
			end

			if #offline > 0 then
				local expanded = offlineExpanded[current.id] == true
				table.insert(
					bodyNodes,
					renderActionRow(
						`offline:{current.id}`,
						if expanded then "chevron-down" else "chevron-right",
						"on_surface_variant",
						`{#offline} offline`,
						if expanded then "Hide" else "Show",
						"",
						true,
						function()
							offlineExpanded[current.id] = not expanded
							render()
						end
					)
				)
				if expanded then
					for _, dev in offline do
						table.insert(
							bodyNodes,
							renderActionRow(
								dev.id,
								"circle",
								"on_surface_variant",
								dev.name,
								deviceDetail(dev, nowEpoch),
								dev.ip or "",
								true,
								function()
									copyDeviceIp(dev)
								end
							)
						)
					end
				end
			end
		elseif st.connection == "off" and (st.networks == nil or st.networks.kind ~= "listed" or #st.networks.all == 0) then
			table.insert(
				bodyNodes,
				ui.label({
					text = if st.locked ~= nil
						then st.locked
						else `{current.displayName} is off. Use the toggle above to connect.`,
					fontSize = 12,
					color = "on_surface_variant",
					maxLines = 2,
				})
			)
		end
	elseif st.kind == "failed" then
		table.insert(
			bodyNodes,
			ui.row({ gap = 8, align = "center" }, {
				ui.label({
					text = "Click retry or check plugin settings.",
					fontSize = 12,
					color = "on_surface_variant",
					flexGrow = 1,
					maxLines = 2,
				}),
				ui.button({
					key = "retry",
					text = "Retry",
					glyph = "refresh",
					variant = "secondary",
					controlSize = "sm",
					onClick = function()
						triggerRefresh(current.id)
					end,
				}),
			})
		)
	end

	local rootChildren: { any } = {
		ui.column({ gap = 4 }, headerNodes),
	}

	if #bodyNodes > 0 then
		-- Explicit height prevents Noctalia's flex column from expanding ui.scroll past the footer.
		local scrollHeight = if multi then math.max(160, 480 - #visible * 60 - 48) else 390
		table.insert(rootChildren, ui.separator({ thickness = 1, color = "outline_variant/0.4", spacing = 2 }))
		-- Keep a single stable scroll key across provider switches so wheel scrolling stays bound.
		table.insert(
			rootChildren,
			ui.scroll({
				key = "body-scroll",
				height = scrollHeight,
				gap = 2,
				revealKey = cursorKey,
			}, bodyNodes)
		)
	else
		table.insert(rootChildren, ui.spacer({ flexGrow = 1 }))
	end

	-- Compact footer bar in multi-provider mode with settings button and key hint.
	if multi then
		table.insert(rootChildren, ui.separator({ thickness = 1, color = "outline_variant/0.35", spacing = 2 }))
		table.insert(
			rootChildren,
			ui.row({ align = "center", gap = 6 }, {
				ui.label({
					text = "j/k move · h/l switch VPN · Enter act · t toggle",
					fontSize = 10.5,
					color = "on_surface_variant",
					opacity = 0.7,
					flexGrow = 1,
					maxLines = 1,
				}),
				ui.button({
					key = "open-settings",
					glyph = "settings",
					glyphSize = 14,
					variant = "ghost",
					controlSize = "sm",
					tooltip = "Plugin settings",
					onClick = noctalia.openSettings,
				}),
			})
		)
	end

	-- Noctalia's panel surface already applies Style::panelPadding, so root uses flexGrow only.
	panel.render(ui.column({ flexGrow = 1, gap = 8, align = "stretch" }, rootChildren))
end

local function activateRow(snap: Snapshot, row: BodyRow)
	if row.kind == "network" then
		chooseNetwork(snap, row.network)
	elseif row.kind == "device" then
		copyDeviceIp(row.device)
	elseif row.kind == "offline_toggle" then
		offlineExpanded[snap.id] = not (offlineExpanded[snap.id] == true)
		render()
	end
end

local function moveProvider(delta: number)
	local visible = visibleProviders()
	if #visible <= 1 then
		return
	end
	local idx = 1
	for i, snap in visible do
		if snap.id == selectedId then
			idx = i
			break
		end
	end
	local nextIdx = ((idx - 1 + delta) % #visible) + 1
	selectedId = visible[nextIdx].id
	cursorKey = nil
	hoveredKey = nil
	render()
end

local function moveCursor(delta: number, jump: ("first" | "last")?)
	local visible = visibleProviders()
	local current = ensureSelection(visible)
	local rows = buildBodyRows(current)
	if #rows == 0 then
		cursorKey = nil
		return
	end
	if jump == "first" then
		cursorKey = rows[1].key
		render()
		return
	elseif jump == "last" then
		cursorKey = rows[#rows].key
		render()
		return
	end
	local idx = 0
	for i, row in rows do
		if row.key == cursorKey then
			idx = i
			break
		end
	end
	local nextIdx = if idx == 0
		then (if delta >= 0 then 1 else #rows)
		else math.clamp(idx + delta, 1, #rows)
	cursorKey = rows[nextIdx].key
	render()
end

-- Seed and watch shared state.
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

noctalia.state.watch("service_gen", function(value: any)
	if type(value) == "string" then
		serviceGen = value
	end
end)

function onOpen()
	isOpen = true
	cursorKey = nil
	hoveredKey = nil
	local intent = noctalia.state.get("panel_intent")
	if
		type(intent) == "table"
		and type(intent.provider) == "string"
		and type(intent.nonce) == "string"
		and intent.nonce ~= lastIntentNonce
		and type(intent.atMs) == "number"
		and (noctalia.nowMs() - intent.atMs) <= intentFreshMs
	then
		lastIntentNonce = intent.nonce
		selectedId = intent.provider
	end
	triggerRefresh(nil)
	render()
end

function onClose()
	isOpen = false
	cursorKey = nil
	hoveredKey = nil
end

function onKey(chord: string, pressed: boolean)
	if not pressed or not isOpen then
		return
	end
	if chord == "Down" or chord == "j" then
		moveCursor(1)
	elseif chord == "Up" or chord == "k" then
		moveCursor(-1)
	elseif chord == "Home" then
		moveCursor(0, "first")
	elseif chord == "End" then
		moveCursor(0, "last")
	elseif chord == "Right" or chord == "l" or chord == "Tab" then
		moveProvider(1)
	elseif chord == "Left" or chord == "h" or chord == "Shift+Tab" then
		moveProvider(-1)
	elseif chord == "t" then
		local current = ensureSelection(visibleProviders())
		if current ~= nil and current.status.kind == "ready" then
			toggleProvider(current, current.status.connection ~= "on")
		end
	elseif chord == "Return" or chord == "KP_Enter" or chord == "space" then
		local current = ensureSelection(visibleProviders())
		if current == nil or cursorKey == nil then
			return
		end
		for _, row in buildBodyRows(current) do
			if row.key == cursorKey then
				activateRow(current, row)
				break
			end
		end
	end
end
