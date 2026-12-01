--!nonstrict

local unreadCount = noctalia.state.get("unread_count")
local status = noctalia.state.get("status") or "starting"
local account = noctalia.state.get("account") or noctalia.getConfig("account") or "me@jungbl33.com"

local function render()
	local count = type(unreadCount) == "number" and unreadCount or 0
	if count > 0 then
		barWidget.setGlyph("mail-filled")
		barWidget.setText(tostring(count))
		barWidget.setGlyphColor("primary")
	else
		barWidget.setGlyph("mail")
		barWidget.setText("")
		barWidget.setGlyphColor("on_surface")
	end

	barWidget.setTooltip({
		{ key = "Fastmail", value = account },
		{ key = "Unread", value = type(unreadCount) == "number" and tostring(unreadCount) or "—" },
		{ key = "Status", value = tostring(status) },
	})
end

noctalia.state.watch("unread_count", function(value)
	unreadCount = value
	render()
end)

noctalia.state.watch("status", function(value)
	status = value or "unknown"
	render()
end)

noctalia.state.watch("account", function(value)
	if type(value) == "string" and value ~= "" then
		account = value
		render()
	end
end)

render()

function onClick()
	local cmd = noctalia.getConfig("open_command")
	if type(cmd) == "string" and cmd ~= "" then
		noctalia.runAsync({ cmd })
	end
end

function onRightClick()
	noctalia.state.set("sync_requested_at", noctalia.nowMs())
end
