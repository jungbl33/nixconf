--!nonstrict

local P = {}

P.JMAP_CORE = "urn:ietf:params:jmap:core"
P.JMAP_MAIL = "urn:ietf:params:jmap:mail"
P.PANEL_ID = "jungblee/fastmail-jmap:inbox-panel"
P.DEFAULT_ACCOUNT = "me@jungbl33.com"
P.DEFAULT_OPEN_COMMAND = "aerc-open-mail"
P.MAX_INBOX_ITEMS = 25
P.MAX_BODY_CHARS = 8000
P.MAX_BODY_VALUE_BYTES = 65536
P.MAX_SSE_EVENT_BYTES = 65536
P.EMAIL_PROPERTIES = { "id", "subject", "from", "preview", "receivedAt", "mailboxIds", "keywords" }
P.EMAIL_BODY_PROPERTIES = {
	"id",
	"subject",
	"from",
	"to",
	"receivedAt",
	"preview",
	"textBody",
	"htmlBody",
	"bodyValues",
}

local HTML_ENTITIES = {
	nbsp = " ",
	lt = "<",
	gt = ">",
	quot = '"',
	apos = "'",
	amp = "&",
}

function P.trim(s)
	if type(s) ~= "string" then
		return ""
	end
	return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

function P.collapseWhitespace(s)
	if type(s) ~= "string" then
		return ""
	end
	local cleaned = string.gsub(s, "[\r\n\t]+", " ")
	cleaned = string.gsub(cleaned, "%s+", " ")
	return P.trim(cleaned)
end

function P.nonEmptyString(v)
	if type(v) == "string" and v ~= "" then
		return v
	end
	return nil
end

function P.parseIsoTimestamp(iso)
	if type(iso) ~= "string" then
		return nil
	end
	local y, m, d, hh, mm, ss, rest =
		string.match(iso, "^(%d%d%d%d)%-(%d%d)%-(%d%d)[Tt ](%d%d):(%d%d):(%d%d)(.*)$")
	if y == nil then
		return nil
	end
	local suffix = string.gsub(rest or "", "^%.%d+", "")
	local offsetSec = 0
	if suffix == "" or suffix == "Z" or suffix == "z" then
		offsetSec = 0
	else
		local sign, zh, zm = string.match(suffix, "^([%+%-])(%d%d):?(%d%d)$")
		if sign == nil then
			return nil
		end
		local hNum = tonumber(zh)
		local mNum = tonumber(zm)
		if hNum == nil or mNum == nil or hNum > 23 or mNum > 59 then
			return nil
		end
		offsetSec = (hNum * 3600 + mNum * 60) * (sign == "+" and 1 or -1)
	end
	local base = os.time({
		year = tonumber(y),
		month = tonumber(m),
		day = tonumber(d),
		hour = tonumber(hh),
		min = tonumber(mm),
		sec = tonumber(ss),
	})
	if type(base) ~= "number" then
		return nil
	end
	return base - offsetSec
end

-- Replace malformed UTF-8 sequences bytewise before truncation or D-Bus delivery
-- so GLib/notify-send cannot wedge on an invalid UTF-8 payload.
function P.sanitizeUtf8(s)
	if utf8.len(s) ~= nil then
		return s
	end
	local out = {}
	local i = 1
	local len = #s
	while i <= len do
		local validCount, errPos = utf8.len(s, i)
		if validCount ~= nil then
			table.insert(out, string.sub(s, i))
			break
		end
		if errPos > i then
			table.insert(out, string.sub(s, i, errPos - 1))
		end
		table.insert(out, "?")
		i = errPos + 1
	end
	return table.concat(out)
end

function P.truncate(s, maxLen)
	if type(s) ~= "string" or maxLen <= 0 then
		return ""
	end
	local safe = P.sanitizeUtf8(s)
	local charCount = utf8.len(safe) or 0
	if charCount <= maxLen then
		return safe
	end
	if maxLen <= 3 then
		local endByte = utf8.offset(safe, maxLen + 1)
		if endByte == nil then
			return safe
		end
		return string.sub(safe, 1, endByte - 1)
	end
	local keepChars = maxLen - 3
	local endByte = utf8.offset(safe, keepChars + 1)
	if endByte == nil then
		return safe
	end
	return string.sub(safe, 1, endByte - 1) .. "..."
end

function P.expandEventSourceUrl(templateUrl, pingSeconds)
	if type(templateUrl) ~= "string" or templateUrl == "" then
		return nil
	end
	local ping = tostring(pingSeconds or 300)
	local expanded = templateUrl
	expanded = string.gsub(expanded, "{types}", "Email")
	expanded = string.gsub(expanded, "{closeafter}", "no")
	expanded = string.gsub(expanded, "{ping}", ping)
	expanded = string.gsub(expanded, "{%?types,closeafter,ping}", "?types=Email&closeafter=no&ping=" .. ping)
	return expanded
end

function P.formatSender(email)
	local fromList = email and email.from
	if type(fromList) == "table" and #fromList > 0 then
		local first = fromList[1]
		if type(first) == "table" then
			local name = P.collapseWhitespace(first.name or "")
			local addr = P.collapseWhitespace(first.email or "")
			if name ~= "" then
				return P.truncate(name, 80)
			elseif addr ~= "" then
				return P.truncate(addr, 80)
			end
		end
	end
	return "Fastmail"
end

function P.formatNotification(email)
	local sender = P.formatSender(email)
	local subject = P.collapseWhitespace((email and email.subject) or "")
	if subject == "" then
		subject = "(No subject)"
	end
	local preview = P.collapseWhitespace((email and email.preview) or "")
	local body = P.truncate(subject, 120)
	if preview ~= "" then
		body = body .. "\n" .. P.truncate(preview, 180)
	end
	return sender, body
end

function P.formatEmailListItem(email)
	local subject = P.collapseWhitespace((email and email.subject) or "")
	if subject == "" then
		subject = "(No subject)"
	end
	local preview = P.collapseWhitespace((email and email.preview) or "")
	return {
		id = email.id,
		sender = P.formatSender(email),
		subject = P.truncate(subject, 120),
		preview = P.truncate(preview, 200),
		receivedAt = P.nonEmptyString(email and email.receivedAt) or "",
	}
end

function P.buildUnreadEmailList(orderedIds, emailList, maxItems)
	local cap = math.max(1, math.floor(maxItems or P.MAX_INBOX_ITEMS))
	local byId = {}
	if type(emailList) == "table" then
		for _, email in ipairs(emailList) do
			if type(email) == "table" and type(email.id) == "string" and email.id ~= "" then
				local isSeen = type(email.keywords) == "table" and email.keywords["$seen"] == true
				if not isSeen then
					byId[email.id] = email
				end
			end
		end
	end

	local items = {}
	local seenIds = {}
	if type(orderedIds) == "table" and #orderedIds > 0 then
		for _, id in ipairs(orderedIds) do
			local email = byId[id]
			if email ~= nil and not seenIds[id] then
				seenIds[id] = true
				table.insert(items, P.formatEmailListItem(email))
				if #items >= cap then
					break
				end
			end
		end
		return items
	end

	local fallback = {}
	for _, email in pairs(byId) do
		table.insert(fallback, email)
	end
	table.sort(fallback, function(a, b)
		local ra = tostring(a.receivedAt or "")
		local rb = tostring(b.receivedAt or "")
		if ra ~= rb then
			return ra > rb
		end
		return tostring(a.id or "") < tostring(b.id or "")
	end)
	for i = 1, math.min(#fallback, cap) do
		table.insert(items, P.formatEmailListItem(fallback[i]))
	end
	return items
end

function P.formatRecipients(addrList)
	if type(addrList) ~= "table" or #addrList == 0 then
		return ""
	end
	local parts = {}
	for _, entry in ipairs(addrList) do
		if type(entry) == "table" then
			local name = P.collapseWhitespace(entry.name or "")
			local addr = P.collapseWhitespace(entry.email or "")
			if name ~= "" and addr ~= "" and name ~= addr then
				table.insert(parts, name .. " <" .. addr .. ">")
			elseif addr ~= "" then
				table.insert(parts, addr)
			elseif name ~= "" then
				table.insert(parts, name)
			end
		end
	end
	return P.truncate(table.concat(parts, ", "), 200)
end

local function validHtmlCodePoint(code)
	return code ~= nil and code >= 32 and code <= 0x10FFFF and (code < 0xD800 or code > 0xDFFF)
end

local function decodeHtmlEntity(ent)
	local lower = string.lower(ent)
	local named = HTML_ENTITIES[lower]
	if named ~= nil then
		return named
	end
	local dec = string.match(lower, "^#(%d+)$")
	if dec ~= nil then
		local code = tonumber(dec)
		if validHtmlCodePoint(code) then
			return utf8.char(code)
		end
	end
	local hex = string.match(lower, "^#x(%x+)$")
	if hex ~= nil then
		local code = tonumber(hex, 16)
		if validHtmlCodePoint(code) then
			return utf8.char(code)
		end
	end
	return "&" .. ent .. ";"
end

function P.stripHtmlToText(html)
	if type(html) ~= "string" or html == "" then
		return ""
	end
	local text = string.gsub(html, "<!%-%-.-%-%->", "")
	text = string.gsub(text, "<[sS][cC][rR][iI][pP][tT].-</[sS][cC][rR][iI][pP][tT]>", "")
	text = string.gsub(text, "<[sS][tT][yY][lL][eE].-</[sS][tT][yY][lL][eE]>", "")
	text = string.gsub(text, "<[hH][eE][aA][dD].-</[hH][eE][aA][dD]>", "")
	text = string.gsub(text, "<[bB][rR][^>]*>", "\n")
	text = string.gsub(text, "</[pP][^>]*>", "\n\n")
	text = string.gsub(text, "</[dD][iI][vV][^>]*>", "\n")
	text = string.gsub(text, "</[lL][iI][^>]*>", "\n")
	text = string.gsub(text, "</[tT][rR][^>]*>", "\n")
	text = string.gsub(text, "</[hH][1-6][^>]*>", "\n\n")
	text = string.gsub(text, "<[^>]+>", "")
	text = string.gsub(text, "&([#%w]+);", decodeHtmlEntity)
	text = string.gsub(text, "\r\n", "\n")
	text = string.gsub(text, "[ \t]+\n", "\n")
	text = string.gsub(text, "\n[ \t]+", "\n")
	text = string.gsub(text, "\n\n\n+", "\n\n")
	return P.trim(text)
end

local function extractPartTexts(parts, bodyValues, stripHtml)
	if type(parts) ~= "table" or type(bodyValues) ~= "table" then
		return ""
	end
	local chunks = {}
	for _, part in ipairs(parts) do
		local partId = type(part) == "table" and part.partId or nil
		local val = (type(partId) == "string") and bodyValues[partId] or nil
		if type(val) == "table" and type(val.value) == "string" and val.value ~= "" then
			local chunk = if stripHtml or part.type == "text/html"
				then P.stripHtmlToText(val.value)
				else P.trim(string.gsub(val.value, "\r\n", "\n"))
			if chunk ~= "" then
				table.insert(chunks, chunk)
			end
		end
	end
	return P.trim(table.concat(chunks, "\n\n"))
end

function P.extractEmailBodyText(email)
	if type(email) ~= "table" then
		return "(No text content)"
	end
	local bodyText = extractPartTexts(email.textBody, email.bodyValues, false)
	if bodyText == "" then
		bodyText = extractPartTexts(email.htmlBody, email.bodyValues, true)
	end
	if bodyText == "" then
		bodyText = P.collapseWhitespace(email.preview or "")
	end
	if bodyText == "" then
		return "(No text content)"
	end
	return P.truncate(bodyText, P.MAX_BODY_CHARS)
end

function P.filterNotifiableEmails(emails, inboxId, notifiedSet)
	local matches = {}
	if type(emails) ~= "table" or type(inboxId) ~= "string" or inboxId == "" then
		return matches
	end
	for _, email in ipairs(emails) do
		if type(email) == "table" and type(email.id) == "string" and email.id ~= "" then
			local inInbox = type(email.mailboxIds) == "table" and email.mailboxIds[inboxId] == true
			local isSeen = type(email.keywords) == "table" and email.keywords["$seen"] == true
			if inInbox and not isSeen and not notifiedSet[email.id] then
				table.insert(matches, email)
			end
		end
	end
	table.sort(matches, function(a, b)
		local ra = tostring(a.receivedAt or "")
		local rb = tostring(b.receivedAt or "")
		if ra ~= rb then
			return ra < rb
		end
		return tostring(a.id or "") < tostring(b.id or "")
	end)
	return matches
end

function P.buildNotificationQueue(emails, maxPerSync, account)
	local queue = {}
	if type(emails) ~= "table" or #emails == 0 then
		return queue
	end
	local cap = math.max(1, math.floor(maxPerSync or 25))
	local total = #emails
	local individualCount = if total <= cap then total else cap - 1

	for i = 1, individualCount do
		local email = emails[i]
		local summary, body = P.formatNotification(email)
		table.insert(queue, {
			summary = summary,
			body = body,
			ids = { email.id },
		})
	end

	if individualCount < total then
		local remainderIds = {}
		for i = individualCount + 1, total do
			table.insert(remainderIds, emails[i].id)
		end
		local summaryBody = if individualCount == 0
			then tostring(total) .. " unread emails in Inbox"
			else tostring(#remainderIds) .. " more unread emails in Inbox"
		table.insert(queue, {
			summary = "Fastmail (" .. tostring(account or "Inbox") .. ")",
			body = summaryBody,
			ids = remainderIds,
		})
	end

	return queue
end

function P.buildJmapRequest(methodCalls)
	return {
		using = { P.JMAP_CORE, P.JMAP_MAIL },
		methodCalls = methodCalls,
	}
end

local function findMethodResponse(methodResponses, expectedCallId)
	if type(methodResponses) ~= "table" then
		return nil, nil
	end
	for _, entry in ipairs(methodResponses) do
		if type(entry) == "table" and entry[3] == expectedCallId then
			return entry[1], entry[2]
		end
	end
	return nil, nil
end

local function findInboxId(mailboxes)
	if type(mailboxes) ~= "table" then
		return nil
	end
	for _, mb in ipairs(mailboxes) do
		if type(mb) == "table" and mb.role == "inbox" and P.nonEmptyString(mb.id) ~= nil then
			return mb.id
		end
	end
	for _, mb in ipairs(mailboxes) do
		if
			type(mb) == "table"
			and type(mb.name) == "string"
			and string.lower(mb.name) == "inbox"
			and P.nonEmptyString(mb.id) ~= nil
		then
			return mb.id
		end
	end
	return nil
end

local function unreadEmailsFetchPair(accountId, inboxId, limit, queryCallId, getCallId)
	return {
		{
			"Email/query",
			{
				accountId = accountId,
				filter = {
					inMailbox = inboxId,
					notKeyword = "$seen",
				},
				sort = {
					{ property = "receivedAt", isAscending = false },
				},
				limit = limit,
				calculateTotal = true,
			},
			queryCallId,
		},
		{
			"Email/get",
			{
				accountId = accountId,
				["#ids"] = {
					resultOf = queryCallId,
					name = "Email/query",
					path = "/ids",
				},
				properties = P.EMAIL_PROPERTIES,
			},
			getCallId,
		},
	}
end

function P.mailboxGetCall(accountId)
	return {
		"Mailbox/get",
		{
			accountId = accountId,
			properties = { "id", "name", "role" },
		},
		"mb",
	}
end

function P.unreadEmailsFetchCalls(accountId, inboxId, limit)
	return unreadEmailsFetchPair(accountId, inboxId, limit, "q", "g")
end

function P.emailChangesFetchCalls(accountId, inboxId, sinceState, maxChanges)
	local unreadCalls = unreadEmailsFetchPair(accountId, inboxId, P.MAX_INBOX_ITEMS, "u", "ug")
	return {
		{
			"Email/changes",
			{
				accountId = accountId,
				sinceState = sinceState,
				maxChanges = maxChanges or 100,
			},
			"c",
		},
		{
			"Email/get",
			{
				accountId = accountId,
				["#ids"] = {
					resultOf = "c",
					name = "Email/changes",
					path = "/created",
				},
				properties = P.EMAIL_PROPERTIES,
			},
			"g",
		},
		unreadCalls[1],
		unreadCalls[2],
	}
end

function P.emailBodyGetCall(accountId, emailId)
	return {
		"Email/get",
		{
			accountId = accountId,
			ids = { emailId },
			properties = P.EMAIL_BODY_PROPERTIES,
			fetchTextBodyValues = true,
			fetchHTMLBodyValues = true,
			maxBodyValueBytes = P.MAX_BODY_VALUE_BYTES,
		},
		"body",
	}
end

function P.parseMailboxInboxResponse(methodResponses)
	local mbName, mbData = findMethodResponse(methodResponses, "mb")
	if mbName ~= "Mailbox/get" or type(mbData) ~= "table" or type(mbData.list) ~= "table" then
		return nil, "unexpected Mailbox/get response"
	end
	local inboxId = findInboxId(mbData.list)
	if inboxId == nil then
		return nil, "inbox mailbox not found"
	end
	return inboxId, nil
end

function P.parseUnreadEmailsResponse(methodResponses)
	local qName, qData = findMethodResponse(methodResponses, "q")
	local gName, gData = findMethodResponse(methodResponses, "g")
	local state = type(gData) == "table" and P.nonEmptyString(gData.state) or nil
	if
		qName ~= "Email/query"
		or type(qData) ~= "table"
		or gName ~= "Email/get"
		or state == nil
		or type(gData.list) ~= "table"
	then
		return nil, nil, "invalid unread Email/get response"
	end
	return qData, gData, nil
end

function P.parseEmailChangesResponse(methodResponses)
	local cName, cData = findMethodResponse(methodResponses, "c")
	local uName, uData = findMethodResponse(methodResponses, "u")
	local ugName, ugData = findMethodResponse(methodResponses, "ug")
	local unreadSnapshot = nil
	if uName == "Email/query" and type(uData) == "table" then
		unreadSnapshot = {
			query = uData,
			list = (ugName == "Email/get" and type(ugData) == "table" and type(ugData.list) == "table") and ugData.list
				or nil,
		}
	end

	if cName == "error" and type(cData) == "table" and cData.type == "cannotCalculateChanges" then
		return {
			kind = "cannotCalculateChanges",
			unread = unreadSnapshot,
		}, nil
	end

	local newState = type(cData) == "table" and P.nonEmptyString(cData.newState) or nil
	if cName ~= "Email/changes" or newState == nil then
		return nil, "unexpected Email/changes response: " .. tostring(cName), unreadSnapshot
	end

	local gName, gData = findMethodResponse(methodResponses, "g")
	if gName ~= "Email/get" or type(gData) ~= "table" or type(gData.list) ~= "table" then
		return nil, "unexpected Email/get response: " .. tostring(gName), unreadSnapshot
	end

	return {
		kind = "changes",
		newState = newState,
		hasMoreChanges = cData.hasMoreChanges == true,
		createdEmails = gData.list,
		unread = unreadSnapshot,
	}, nil
end

function P.parseEmailBodyResponse(methodResponses, emailId)
	local gName, gData = findMethodResponse(methodResponses, "body")
	if gName ~= "Email/get" or type(gData) ~= "table" or type(gData.list) ~= "table" then
		return nil, "unexpected Email/get body response"
	end
	local emailObj = gData.list[1]
	if type(emailObj) ~= "table" then
		return nil, "message not found"
	end
	local subject = P.collapseWhitespace(emailObj.subject or "")
	if subject == "" then
		subject = "(No subject)"
	end
	return {
		id = emailId,
		status = "ready",
		sender = P.formatSender(emailObj),
		to = P.formatRecipients(emailObj.to),
		subject = P.truncate(subject, 200),
		receivedAt = P.nonEmptyString(emailObj.receivedAt) or "",
		text = P.extractEmailBodyText(emailObj),
	}, nil
end

function P.extractUnreadTotal(qData)
	if type(qData) ~= "table" then
		return nil
	end
	if type(qData.total) == "number" then
		return qData.total
	end
	if type(qData.ids) == "table" then
		return #qData.ids
	end
	return nil
end

function P.parseSession(decoded)
	if type(decoded) ~= "table" then
		return nil
	end
	local apiUrl = P.nonEmptyString(P.trim(decoded.apiUrl))
	local eventSourceUrl = P.nonEmptyString(P.trim(decoded.eventSourceUrl))
	local primaryAccounts = type(decoded.primaryAccounts) == "table" and decoded.primaryAccounts
	local accountId = primaryAccounts and P.nonEmptyString(primaryAccounts[P.JMAP_MAIL]) or nil
	if apiUrl == nil or eventSourceUrl == nil or accountId == nil then
		return nil
	end
	return {
		apiUrl = apiUrl,
		eventSourceUrl = eventSourceUrl,
		accountId = accountId,
	}
end

function P.parseSseStateChange(eventType, rawData, accountId, decodeJson)
	if eventType ~= "" and eventType ~= "state" and eventType ~= "message" then
		return nil
	end
	if type(accountId) ~= "string" or accountId == "" then
		return nil
	end
	local decoded = decodeJson(rawData)
	if type(decoded) ~= "table" or type(decoded.changed) ~= "table" then
		return nil
	end
	local acctChanges = decoded.changed[accountId]
	if type(acctChanges) == "table" then
		return P.nonEmptyString(acctChanges.Email)
	end
	return nil
end

-- Returns (frame, sawActivity):
--   frame: { eventType, rawData } when a blank line completes an event within maxBytes, else nil.
--   sawActivity: true when the line confirms a live stream (comment, event, or completed/dropped frame).
function P.createSseFrameParser(maxBytes)
	local limit = math.max(1, math.floor(maxBytes or P.MAX_SSE_EVENT_BYTES))
	local sseEvent = ""
	local sseData = {}
	local sseBytes = 0
	local oversized = false

	local function reset()
		sseEvent = ""
		sseData = {}
		sseBytes = 0
		oversized = false
	end

	return function(rawLine)
		if type(rawLine) ~= "string" then
			return nil, false
		end
		local line = string.gsub(rawLine, "\r$", "")
		if line == "" then
			if oversized then
				reset()
				return nil, true
			end
			if #sseData == 0 then
				sseEvent = ""
				return nil, false
			end
			local frame = {
				eventType = sseEvent,
				rawData = table.concat(sseData, "\n"),
			}
			reset()
			return frame, true
		elseif string.sub(line, 1, 1) == ":" then
			return nil, true
		elseif string.sub(line, 1, 6) == "event:" then
			sseEvent = P.trim(string.sub(line, 7))
			return nil, true
		elseif string.sub(line, 1, 5) == "data:" then
			if oversized then
				return nil, false
			end
			local payload = string.sub(line, 6)
			if string.sub(payload, 1, 1) == " " then
				payload = string.sub(payload, 2)
			end
			local addedBytes = #payload + (if #sseData > 0 then 1 else 0)
			if sseBytes + addedBytes > limit then
				oversized = true
				sseData = {}
				sseBytes = 0
				return nil, false
			end
			table.insert(sseData, payload)
			sseBytes = sseBytes + addedBytes
		end
		return nil, false
	end
end

return P
