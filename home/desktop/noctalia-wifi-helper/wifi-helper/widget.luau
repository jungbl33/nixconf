--!nonstrict

local PANEL_ID = "jungbl33/wifi-helper:wifi-panel"
local current = {
	connected = false,
	ssid = "",
	signal = 0,
	security = "",
}
local inFlight = false

local function helperBin()
	local cmd = noctalia.getConfig("helper_command")
	if type(cmd) == "string" and cmd ~= "" then
		return cmd
	end
	return "noctalia-wifi-helper"
end

local function isMemoryOnly()
	return noctalia.getConfig("memory_only") == true
end

local function render()
	local connected = current.connected == true and type(current.ssid) == "string" and current.ssid ~= ""
	barWidget.setGlyph(if connected then "wifi" else "wifi-off")
	barWidget.setText("")
	barWidget.setGlyphColor(if connected then "on_surface" else "on_surface_variant")

	local rows = {}
	if connected then
		table.insert(rows, { key = "Wi-Fi", value = current.ssid })
		table.insert(rows, { key = "Signal", value = tostring(current.signal or 0) .. "%" })
		if type(current.security) == "string" and current.security ~= "" then
			table.insert(rows, { key = "Security", value = current.security })
		end
	else
		table.insert(rows, { key = "Wi-Fi", value = "Disconnected" })
	end
	if isMemoryOnly() then
		table.insert(rows, { key = "Mode", value = "Memory only (guest)" })
	end
	barWidget.setTooltip(rows)
end

local function refresh()
	if inFlight then
		return
	end
	inFlight = true
	noctalia.runAsync({ helperBin(), "status" }, function(result)
		inFlight = false
		if result and result.exitCode == 0 and type(result.stdout) == "string" and result.stdout ~= "" then
			local ok, decoded = pcall(noctalia.json.decode, result.stdout)
			if ok and type(decoded) == "table" then
				current = decoded
			end
		end
		render()
	end, 8000)
end

noctalia.setUpdateInterval(15000)
noctalia.state.watch("wifi_changed", function()
	refresh()
end)
render()
refresh()

function update()
	refresh()
end

function onClick()
	noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
	refresh()
end
