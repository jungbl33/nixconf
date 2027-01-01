--!nonstrict

local EAP_OPTIONS = { "peap", "ttls" }
local PHASE2_OPTIONS = { "mschapv2", "pap" }

local state = {
	open = false,
	loading = false,
	busy = false,
	status = { connected = false, ssid = "", signal = 0, security = "" },
	networks = {},
	selected = nil,
	errorMsg = "",
	infoMsg = "",
	-- Form fields
	password = "",
	identity = "",
	anonIdentity = "",
	domainMatch = "",
	eapIndex = 1,
	phase2Index = 1,
	skipCaCert = false,
	tempChoice = false,
	formKeyRev = 0,
}

local function helperBin()
	local cmd = noctalia.getConfig("helper_command")
	if type(cmd) == "string" and cmd ~= "" then
		return cmd
	end
	return "noctalia-wifi-helper"
end

local function forceMemoryOnly()
	return noctalia.getConfig("memory_only") == true
end

local render

local function refreshAll(doRescan)
	state.loading = true
	state.errorMsg = ""
	if state.open then
		render()
	end

	noctalia.runAsync({ helperBin(), "status" }, function(res)
		if res and res.exitCode == 0 and type(res.stdout) == "string" and res.stdout ~= "" then
			local ok, decoded = pcall(noctalia.json.decode, res.stdout)
			if ok and type(decoded) == "table" then
				state.status = decoded
			end
		end
		if state.open then
			render()
		end
	end, 8000)

	local scanArgv = { helperBin(), "scan" }
	if doRescan then
		table.insert(scanArgv, "--rescan")
	end
	noctalia.runAsync(scanArgv, function(res)
		state.loading = false
		if res and type(res.stdout) == "string" and res.stdout ~= "" then
			local ok, decoded = pcall(noctalia.json.decode, res.stdout)
			if ok and type(decoded) == "table" then
				if type(decoded.networks) == "table" then
					state.networks = decoded.networks
				end
				if type(decoded.error) == "string" and decoded.error ~= "" then
					state.errorMsg = decoded.error
				end
			else
				state.errorMsg = "Failed to parse scan output"
			end
		elseif not res or res.exitCode ~= 0 then
			state.errorMsg = (res and res.stderr ~= "" and res.stderr) or "Wi-Fi scan failed"
		end
		if state.open then
			render()
		end
	end, 25000)
end

local function selectNetwork(net)
	state.selected = net
	state.password = ""
	state.identity = ""
	state.anonIdentity = ""
	state.domainMatch = ""
	state.eapIndex = 1
	state.phase2Index = 1
	-- Verify server certificates by default everywhere; never auto-skip CA
	-- verification based on SSID substring matching.
	state.skipCaCert = false
	state.errorMsg = ""
	state.infoMsg = ""
	state.formKeyRev += 1
	render()
end

local function connectSelected()
	local net = state.selected
	if not net or state.busy then
		return
	end
	local mode = net.mode or "wpa"
	if mode == "wpa" and state.password == "" then
		state.errorMsg = "Enter a passphrase"
		render()
		return
	end
	if mode == "eap" and (state.identity == "" or state.password == "") then
		state.errorMsg = "Enter both identity and password"
		render()
		return
	end

	local secretPath = nil
	if mode == "wpa" or mode == "eap" then
		local runtimeDir = noctalia.getenv("XDG_RUNTIME_DIR")
		if type(runtimeDir) ~= "string" or runtimeDir == "" then
			state.errorMsg = "XDG_RUNTIME_DIR is unavailable"
			render()
			return
		end
		secretPath = runtimeDir .. "/noctalia-wifi-secret-" .. tostring(noctalia.nowMs()) .. ".tmp"
		local ok, err = noctalia.writeFile(secretPath, state.password)
		if not ok then
			state.errorMsg = "Failed to stage credential: " .. tostring(err or "unknown error")
			render()
			return
		end
	end

	local argv = {
		helperBin(),
		"connect",
		"--ssid=" .. net.ssid,
		"--mode=" .. mode,
	}
	if forceMemoryOnly() or state.tempChoice then
		table.insert(argv, "--memory-only")
	end
	if mode == "eap" then
		table.insert(argv, "--eap=" .. (EAP_OPTIONS[state.eapIndex] or "peap"))
		table.insert(argv, "--phase2=" .. (PHASE2_OPTIONS[state.phase2Index] or "mschapv2"))
		table.insert(argv, "--identity=" .. state.identity)
		if state.anonIdentity ~= "" then
			table.insert(argv, "--anon-identity=" .. state.anonIdentity)
		end
		if state.skipCaCert then
			table.insert(argv, "--skip-ca-cert")
		elseif state.domainMatch ~= "" then
			table.insert(argv, "--domain-suffix-match=" .. state.domainMatch)
		end
	end
	if secretPath then
		table.insert(argv, "--secret-file=" .. secretPath)
	end

	state.busy = true
	state.errorMsg = ""
	state.infoMsg = "Connecting to " .. net.ssid .. "…"
	render()

	local launched = noctalia.runAsync(argv, function(res)
		if secretPath then
			noctalia.removeFile(secretPath)
		end
		state.busy = false
		state.password = ""
		state.formKeyRev += 1

		local ok = false
		local errText = ""
		if res and type(res.stdout) == "string" and res.stdout ~= "" then
			local parsedOk, decoded = pcall(noctalia.json.decode, res.stdout)
			if parsedOk and type(decoded) == "table" then
				ok = decoded.ok == true
				if type(decoded.error) == "string" then
					errText = decoded.error
				end
			end
		end
		if ok then
			state.infoMsg = "Connected to " .. net.ssid
			state.selected = nil
			noctalia.state.set("wifi_changed", noctalia.nowMs())
			refreshAll(false)
		else
			state.infoMsg = ""
			state.errorMsg = if errText ~= ""
				then errText
				elseif res and res.timedOut then "Connection timed out"
				elseif res and res.stderr ~= "" then res.stderr
				else "Connection failed"
			if state.open then
				render()
			end
		end
	end, 35000)

	if not launched then
		if secretPath then
			noctalia.removeFile(secretPath)
		end
		state.busy = false
		state.infoMsg = ""
		state.errorMsg = "Failed to launch wifi helper"
		render()
	end
end

local function disconnectCurrent()
	if state.busy then
		return
	end
	state.busy = true
	state.errorMsg = ""
	state.infoMsg = "Disconnecting…"
	render()

	local argv = { helperBin(), "disconnect" }
	if forceMemoryOnly() then
		table.insert(argv, "--memory-only")
	end
	noctalia.runAsync(argv, function(res)
		state.busy = false
		if res and res.exitCode == 0 then
			state.infoMsg = "Disconnected"
			noctalia.state.set("wifi_changed", noctalia.nowMs())
			refreshAll(false)
		else
			state.infoMsg = ""
			state.errorMsg = (res and res.stderr ~= "" and res.stderr) or "Disconnect failed"
			if state.open then
				render()
			end
		end
	end, 15000)
end

local function renderConnectForm(net)
	local rev = tostring(state.formKeyRev)
	local mode = net.mode or "wpa"
	local rows = {
		ui.row({ gap = 6, align = "center", justify = "space_between" }, {
			ui.label({
				text = net.ssid,
				fontSize = 14,
				fontWeight = "semibold",
				color = "on_surface",
				maxLines = 1,
				flexGrow = 1,
			}),
			ui.button({
				key = "back-btn",
				text = "Back",
				glyph = "arrow-left",
				glyphSize = 12,
				fontSize = 12,
				variant = "ghost",
				controlSize = "sm",
				enabled = not state.busy,
				onClick = function()
					state.selected = nil
					state.password = ""
					state.errorMsg = ""
					render()
				end,
			}),
		}),
		ui.label({
			text = "Security: " .. tostring(net.security or mode),
			fontSize = 11,
			color = "on_surface_variant",
		}),
	}

	if mode == "wpa" then
		table.insert(
			rows,
			ui.input({
				key = "wpa-pass-" .. rev,
				value = "",
				placeholder = "Passphrase",
				password = true,
				focus = true,
				controlSize = "sm",
				enabled = not state.busy,
				onChange = function(val)
					state.password = val
				end,
				onSubmit = function(val)
					state.password = val
					connectSelected()
				end,
			})
		)
	elseif mode == "eap" then
		table.insert(
			rows,
			ui.input({
				key = "eap-id-" .. rev,
				value = state.identity,
				placeholder = "Identity (e.g. intra login)",
				focus = true,
				controlSize = "sm",
				enabled = not state.busy,
				onChange = function(val)
					state.identity = val
				end,
			})
		)
		table.insert(
			rows,
			ui.input({
				key = "eap-pass-" .. rev,
				value = "",
				placeholder = "Password",
				password = true,
				controlSize = "sm",
				enabled = not state.busy,
				onChange = function(val)
					state.password = val
				end,
				onSubmit = function(val)
					state.password = val
					connectSelected()
				end,
			})
		)
		table.insert(
			rows,
			ui.row({ gap = 8, align = "center" }, {
				ui.column({ gap = 2, flexGrow = 1 }, {
					ui.label({ text = "EAP", fontSize = 11, color = "on_surface_variant" }),
					ui.select({
						key = "eap-method-" .. rev,
						options = EAP_OPTIONS,
						selectedIndex = state.eapIndex - 1,
						controlSize = "sm",
						enabled = not state.busy,
						onChange = function(idx)
							local parsed = tonumber(idx)
							if parsed then
								state.eapIndex = parsed + 1
							end
						end,
					}),
				}),
				ui.column({ gap = 2, flexGrow = 1 }, {
					ui.label({ text = "Phase 2", fontSize = 11, color = "on_surface_variant" }),
					ui.select({
						key = "eap-phase2-" .. rev,
						options = PHASE2_OPTIONS,
						selectedIndex = state.phase2Index - 1,
						controlSize = "sm",
						enabled = not state.busy,
						onChange = function(idx)
							local parsed = tonumber(idx)
							if parsed then
								state.phase2Index = parsed + 1
							end
						end,
					}),
				}),
			})
		)
		table.insert(
			rows,
			ui.row({ gap = 8, align = "center", justify = "space_between" }, {
				ui.label({
					text = "Skip CA cert (42 campus / system-ca-certs=no)",
					fontSize = 12,
					color = "on_surface",
					flexGrow = 1,
				}),
				ui.toggle({
					key = "eap-skip-ca",
					checked = state.skipCaCert,
					enabled = not state.busy,
					onChange = function(val)
						state.skipCaCert = (val == "true")
						render()
					end,
				}),
			})
		)
		if state.skipCaCert then
			table.insert(
				rows,
				ui.label({
					key = "eap-skip-ca-warn",
					text = "Warning: RADIUS server certificate verification is disabled.",
					fontSize = 11,
					color = "error",
					maxLines = 2,
				})
			)
		else
			table.insert(
				rows,
				ui.input({
					key = "eap-domain-" .. rev,
					value = state.domainMatch,
					placeholder = "RADIUS domain suffix match (recommended)",
					controlSize = "sm",
					enabled = not state.busy,
					onChange = function(val)
						state.domainMatch = val
					end,
				})
			)
		end
		table.insert(
			rows,
			ui.input({
				key = "eap-anon-" .. rev,
				value = state.anonIdentity,
				placeholder = "Anonymous identity (optional)",
				controlSize = "sm",
				enabled = not state.busy,
				onChange = function(val)
					state.anonIdentity = val
				end,
			})
		)
	end

	if forceMemoryOnly() then
		table.insert(
			rows,
			ui.label({
				text = "Memory-only connection: discarded on logout or reboot.",
				fontSize = 11,
				color = "on_surface_variant",
				maxLines = 2,
			})
		)
	else
		table.insert(
			rows,
			ui.row({ gap = 8, align = "center", justify = "space_between" }, {
				ui.label({
					text = "Temporary (memory only)",
					fontSize = 12,
					color = "on_surface",
					flexGrow = 1,
				}),
				ui.toggle({
					key = "temp-memory-only",
					checked = state.tempChoice,
					enabled = not state.busy,
					onChange = function(val)
						state.tempChoice = (val == "true")
						render()
					end,
				}),
			})
		)
	end

	table.insert(
		rows,
		ui.button({
			key = "connect-submit",
			text = if state.busy then "Connecting…" else "Connect",
			glyph = "wifi",
			glyphSize = 13,
			fontSize = 12,
			variant = "primary",
			controlSize = "sm",
			enabled = not state.busy,
			onClick = function()
				connectSelected()
			end,
		})
	)

	return ui.column({ gap = 8, paddingH = 6, paddingV = 6 }, rows)
end

render = function()
	local title = if forceMemoryOnly() then "Guest Wi-Fi" else "Wi-Fi Helper (42 / Temp)"
	local subtitle = if state.status.connected and state.status.ssid ~= ""
		then "Connected: " .. state.status.ssid
		elseif state.loading then "Scanning…"
		else "Not connected"

	local headerButtons = {
		ui.button({
			key = "rescan-btn",
			glyph = "refresh",
			glyphSize = 13,
			variant = "ghost",
			controlSize = "sm",
			tooltip = "Rescan Wi-Fi networks",
			enabled = not state.loading and not state.busy,
			onClick = function()
				refreshAll(true)
			end,
		}),
	}
	if state.status.connected then
		table.insert(
			headerButtons,
			ui.button({
				key = "disconnect-btn",
				text = "Disconnect",
				glyph = "wifi-off",
				glyphSize = 12,
				fontSize = 11,
				variant = "outline",
				controlSize = "sm",
				enabled = not state.busy,
				onClick = function()
					disconnectCurrent()
				end,
			})
		)
	end

	local children = {
		ui.row({ gap = 8, align = "center", justify = "space_between", paddingH = 4 }, {
			ui.column({ gap = 2, flexGrow = 1 }, {
				ui.label({
					text = title,
					fontSize = 14,
					fontWeight = "bold",
					color = "on_surface",
					maxLines = 1,
				}),
				ui.label({
					text = subtitle,
					fontSize = 11,
					color = "on_surface_variant",
					maxLines = 1,
				}),
			}),
			ui.row({ gap = 4, align = "center" }, headerButtons),
		}),
		ui.separator({}),
	}

	if state.errorMsg ~= "" then
		table.insert(
			children,
			ui.label({
				key = "err-banner",
				text = state.errorMsg,
				fontSize = 12,
				color = "error",
				maxLines = 3,
			})
		)
	elseif state.infoMsg ~= "" then
		table.insert(
			children,
			ui.label({
				key = "info-banner",
				text = state.infoMsg,
				fontSize = 12,
				color = "primary",
				maxLines = 2,
			})
		)
	end

	if state.selected then
		table.insert(children, renderConnectForm(state.selected))
	else
		local listRows = {}
		for _, net in ipairs(state.networks) do
			local badge = if net.mode == "eap"
				then "802.1X"
				elseif net.mode == "owe" then "OWE"
				elseif net.mode == "open" then "Open"
				else "WPA"
			table.insert(
				listRows,
				ui.row({
					key = "net-" .. net.ssid,
					gap = 8,
					paddingH = 10,
					paddingV = 8,
					radius = 8,
					fill = if net.in_use then "surface_container_high" else "surface_container",
					align = "center",
					onClick = function()
						if not state.busy then
							selectNetwork(net)
						end
					end,
				}, {
					ui.glyph({
						name = if net.in_use then "check" else "wifi",
						size = 14,
						color = if net.in_use then "primary" else "on_surface",
					}),
					ui.column({ gap = 1, flexGrow = 1 }, {
						ui.label({
							text = net.ssid,
							fontSize = 13,
							fontWeight = if net.in_use then "semibold" else "medium",
							color = "on_surface",
							maxLines = 1,
						}),
						ui.label({
							text = badge .. " · " .. tostring(net.signal or 0) .. "%",
							fontSize = 11,
							color = "on_surface_variant",
							maxLines = 1,
						}),
					}),
				})
			)
		end

		if #listRows == 0 then
			table.insert(
				listRows,
				ui.label({
					text = if state.loading then "Scanning nearby networks…" else "No Wi-Fi networks found",
					fontSize = 12,
					color = "on_surface_variant",
					textAlign = "center",
				})
			)
		end

		table.insert(children, ui.scroll({ flexGrow = 1, gap = 6 }, listRows))
	end

	panel.render(ui.column({ gap = 8, padding = 8 }, children))
end

function onOpen()
	state.open = true
	state.selected = nil
	state.errorMsg = ""
	state.infoMsg = ""
	render()
	refreshAll(true)
end

function onClose()
	state.open = false
	state.password = ""
end
