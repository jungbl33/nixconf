--!nonstrict

local protocol = require("./lib/protocol.luau")

local unreadEmails = noctalia.state.get("unread_emails")
local unreadCount = noctalia.state.get("unread_count")
local status = noctalia.state.get("status") or "starting"
local account = noctalia.state.get("account") or noctalia.getConfig("account") or protocol.DEFAULT_ACCOUNT
local emailBody = noctalia.state.get("email_body")

local isOpen = false
local selectedEmail = nil
local hoveredId = nil
local lastBodyRequestAt = 0

local function formatShortTimestamp(iso)
	local ts = protocol.parseIsoTimestamp(iso)
	if ts == nil then
		return type(iso) == "string" and string.sub(iso, 1, 10) or ""
	end
	if noctalia.formatTime("%Y-%m-%d", ts) == noctalia.formatTime("%Y-%m-%d") then
		return noctalia.formatTime("%H:%M", ts)
	end
	return noctalia.formatTime("%b %d", ts)
end

local function formatDetailTimestamp(iso)
	local ts = protocol.parseIsoTimestamp(iso)
	if ts == nil then
		return type(iso) == "string" and iso or ""
	end
	return noctalia.formatTime("%Y-%m-%d %H:%M", ts)
end

local function openInAerc(emailId)
	local cmd = protocol.trim(noctalia.getConfig("open_command"))
	if cmd == "" then
		cmd = protocol.DEFAULT_OPEN_COMMAND
	end
	if type(emailId) == "string" and emailId ~= "" then
		noctalia.runAsync({ cmd, emailId })
	else
		noctalia.runAsync({ cmd })
	end
	panel.close()
end

local render

local function selectEmail(email)
	selectedEmail = email
	hoveredId = nil
	-- Clear a stale error state for this email so the detail view shows loading
	-- immediately while the fresh body request is in flight.
	if type(emailBody) == "table" and emailBody.id == email.id and emailBody.status == "error" then
		emailBody = nil
	end
	lastBodyRequestAt = math.max(lastBodyRequestAt + 1, noctalia.nowMs())
	noctalia.state.set("body_request", {
		id = email.id,
		requestedAt = lastBodyRequestAt,
	})
	render()
end

function onRowHover(state, key)
	if state == "true" then
		hoveredId = key
	elseif hoveredId == key then
		hoveredId = nil
	end
	if isOpen and selectedEmail == nil then
		render()
	end
end

function onSyncClicked()
	noctalia.state.set("sync_requested_at", noctalia.nowMs())
end

function onOpenAercClicked()
	openInAerc(nil)
end

function onBackClicked()
	selectedEmail = nil
	hoveredId = nil
	render()
end

local function statusSubtitle()
	local base = if type(unreadCount) ~= "number"
		then "Syncing…"
		elseif unreadCount > 0 then tostring(unreadCount) .. " unread"
		else "All caught up"
	if status == "connected" then
		return base
	end
	return base .. " · " .. tostring(status)
end

local function renderListView()
	local list = type(unreadEmails) == "table" and unreadEmails or {}
	local count = type(unreadCount) == "number" and unreadCount or #list

	local header = ui.row({ gap = 8, align = "center" }, {
		ui.glyph({ name = "mail", size = 18, color = "primary" }),
		ui.column({ gap = 1, flexGrow = 1 }, {
			ui.label({ text = "Fastmail", fontSize = 15, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
			ui.label({ text = statusSubtitle(), fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
		}),
		ui.button({
			glyph = "refresh",
			glyphSize = 14,
			variant = "ghost",
			controlSize = "sm",
			tooltip = "Sync now",
			onClick = "onSyncClicked",
		}),
		ui.button({
			glyph = "external-link",
			glyphSize = 14,
			variant = "ghost",
			controlSize = "sm",
			tooltip = "Open aerc",
			onClick = "onOpenAercClicked",
		}),
	})

	if #list == 0 then
		local emptyGlyph = "mail-check"
		local emptyTitle = "No unread mail"
		local emptySubtitle = tostring(account)
		if type(unreadCount) ~= "number" then
			emptyGlyph = "refresh"
			emptyTitle = "Syncing inbox…"
		elseif unreadCount > 0 then
			emptyGlyph = "mail"
			emptyTitle = tostring(unreadCount) .. " unread in Inbox"
			emptySubtitle = "Sync or open aerc to view messages"
		end
		return ui.column({ gap = 10, padding = 4 }, {
			header,
			ui.separator({}),
			ui.column({ gap = 6, padding = 20, align = "center" }, {
				ui.glyph({ name = emptyGlyph, size = 28, color = "on_surface_variant" }),
				ui.label({ text = emptyTitle, fontSize = 14, fontWeight = "semibold", color = "on_surface" }),
				ui.label({ text = emptySubtitle, fontSize = 12, color = "on_surface_variant" }),
			}),
		})
	end

	local rows = {}
	for _, item in ipairs(list) do
		local email = item
		local isHovered = hoveredId == email.id
		local ts = formatShortTimestamp(email.receivedAt)
		local children = {
			ui.row({ gap = 6, align = "center" }, {
				ui.label({
					text = tostring(email.sender or "Fastmail"),
					fontSize = 12,
					fontWeight = "semibold",
					color = "primary",
					maxLines = 1,
					flexGrow = 1,
				}),
				ui.label({
					text = ts,
					fontSize = 11,
					color = "on_surface_variant",
					maxLines = 1,
				}),
				ui.button({
					key = "open-" .. tostring(email.id),
					glyph = "external-link",
					glyphSize = 12,
					variant = "ghost",
					controlSize = "sm",
					tooltip = "Open in aerc",
					onClick = function()
						openInAerc(email.id)
					end,
				}),
			}),
			ui.label({
				text = tostring(email.subject or "(No subject)"),
				fontSize = 13,
				fontWeight = "bold",
				color = "on_surface",
				maxLines = 2,
			}),
		}

		if type(email.preview) == "string" and email.preview ~= "" then
			table.insert(children, ui.label({
				text = email.preview,
				fontSize = 12,
				color = "on_surface_variant",
				maxLines = 2,
			}))
		end

		table.insert(
			rows,
			ui.column({
				key = email.id,
				gap = 3,
				paddingH = 10,
				paddingV = 8,
				radius = 10,
				fill = isHovered and "surface_container_high" or "surface_container",
				onHover = "onRowHover",
				onClick = function()
					selectEmail(email)
				end,
			}, children)
		)
	end

	local sections = {
		header,
		ui.separator({}),
		ui.scroll({ key = "inbox-list-scroll", flexGrow = 1, gap = 6 }, rows),
	}

	if count > #list then
		table.insert(
			sections,
			ui.label({
				text = "+" .. tostring(count - #list) .. " more unread in aerc",
				fontSize = 11,
				color = "on_surface_variant",
				textAlign = "center",
			})
		)
	end

	return ui.column({ gap = 8, padding = 4 }, sections)
end

local function renderDetailView()
	local email = selectedEmail
	local matchingBody = (type(emailBody) == "table" and emailBody.id == email.id) and emailBody or nil

	local senderText = (matchingBody and matchingBody.sender) or email.sender or "Fastmail"
	local subjectText = (matchingBody and matchingBody.subject) or email.subject or "(No subject)"
	local whenText = formatDetailTimestamp((matchingBody and matchingBody.receivedAt) or email.receivedAt)

	local header = ui.row({ gap = 8, align = "center" }, {
		ui.button({
			glyph = "arrow-left",
			glyphSize = 14,
			variant = "ghost",
			controlSize = "sm",
			tooltip = "Back to list",
			onClick = "onBackClicked",
		}),
		ui.label({
			text = tostring(senderText),
			fontSize = 13,
			fontWeight = "semibold",
			color = "primary",
			maxLines = 1,
			flexGrow = 1,
		}),
		ui.button({
			text = "Open in aerc",
			glyph = "external-link",
			glyphSize = 13,
			fontSize = 12,
			variant = "primary",
			controlSize = "sm",
			onClick = function()
				openInAerc(email.id)
			end,
		}),
	})

	local metaParts = {}
	if whenText ~= "" then
		table.insert(metaParts, whenText)
	end
	if matchingBody and type(matchingBody.to) == "string" and matchingBody.to ~= "" then
		table.insert(metaParts, "To: " .. matchingBody.to)
	end

	local bodyContent = {}
	if matchingBody == nil or matchingBody.status == "loading" then
		table.insert(bodyContent, ui.label({ text = "Loading message…", fontSize = 12, color = "on_surface_variant" }))
	elseif matchingBody.status == "error" then
		table.insert(
			bodyContent,
			ui.label({
				text = "Could not load full body: " .. tostring(matchingBody.error or "unknown error"),
				fontSize = 12,
				color = "error",
			})
		)
		if type(email.preview) == "string" and email.preview ~= "" then
			table.insert(bodyContent, ui.label({ text = email.preview, fontSize = 13, color = "on_surface" }))
		end
	else
		table.insert(
			bodyContent,
			ui.label({
				text = tostring(matchingBody.text or email.preview or "(No text content)"),
				fontSize = 13,
				color = "on_surface",
			})
		)
	end

	local metaNodes = {
		header,
		ui.separator({}),
		ui.label({
			text = tostring(subjectText),
			fontSize = 14,
			fontWeight = "bold",
			color = "on_surface",
			maxLines = 3,
		}),
	}

	if #metaParts > 0 then
		table.insert(
			metaNodes,
			ui.label({
				text = table.concat(metaParts, " · "),
				fontSize = 11,
				color = "on_surface_variant",
				maxLines = 2,
			})
		)
	end

	table.insert(
		metaNodes,
		ui.scroll({
			key = "inbox-detail-scroll",
			flexGrow = 1,
			padding = 10,
			radius = 10,
			fill = "surface_container",
		}, bodyContent)
	)

	return ui.column({ gap = 8, padding = 4 }, metaNodes)
end

render = function()
	if not isOpen then
		return
	end
	if selectedEmail ~= nil then
		panel.render(renderDetailView())
	else
		panel.render(renderListView())
	end
end

noctalia.state.watch("unread_emails", function(value)
	unreadEmails = value
	render()
end)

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

noctalia.state.watch("email_body", function(value)
	emailBody = value
	if selectedEmail ~= nil then
		render()
	end
end)

function onOpen(context)
	isOpen = true
	unreadEmails = noctalia.state.get("unread_emails")
	unreadCount = noctalia.state.get("unread_count")
	status = noctalia.state.get("status") or status
	account = noctalia.state.get("account") or account
	emailBody = noctalia.state.get("email_body")
	hoveredId = nil
	selectedEmail = nil

	if type(context) == "string" and context ~= "" and type(unreadEmails) == "table" then
		for _, item in ipairs(unreadEmails) do
			if item.id == context then
				selectEmail(item)
				return
			end
		end
	end

	render()
end

function onClose()
	isOpen = false
	hoveredId = nil
	selectedEmail = nil
end
