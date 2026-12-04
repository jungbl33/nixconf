--!nonstrict

local M = {}

local JMAP_CORE = "urn:ietf:params:jmap:core"
local JMAP_MAIL = "urn:ietf:params:jmap:mail"
local STATE_VERSION = 1
local MAX_NOTIFIED_IDS = 500
local MAX_INBOX_ITEMS = 25
local MAX_BODY_CACHE = 12
local MAX_BODY_CHARS = 8000
local MAX_FOLLOW_UP_SYNCS = 10
local BACKOFF_SECONDS = { 2, 5, 15, 30, 60 }
local EMAIL_PROPERTIES = { "id", "subject", "from", "preview", "receivedAt", "mailboxIds", "keywords" }
local EMAIL_BODY_PROPERTIES = {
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

local DEFAULT_CONFIG = {
	account = "me@jungbl33.com",
	sessionUrl = "https://api.fastmail.com/jmap/session",
	tokenFile = "/run/agenix/fastmail-jmap-notify",
	openCommand = "aerc-open-mail",
	pollFallbackMs = 300000,
	maxNotificationsPerSync = 25,
}

local function trim(s)
	if type(s) ~= "string" then
		return ""
	end
	return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

local function collapseWhitespace(s)
	if type(s) ~= "string" then
		return ""
	end
	local cleaned = string.gsub(s, "[\r\n\t]+", " ")
	cleaned = string.gsub(cleaned, "%s+", " ")
	return trim(cleaned)
end

local function nonEmptyString(v)
	if type(v) == "string" and v ~= "" then
		return v
	end
	return nil
end

-- Replace malformed UTF-8 sequences bytewise before truncation or D-Bus delivery
-- so GLib/notify-send cannot wedge on an invalid UTF-8 payload.
local function sanitizeUtf8(s)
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

local function truncate(s, maxLen)
	if type(s) ~= "string" or maxLen <= 0 then
		return ""
	end
	local safe = sanitizeUtf8(s)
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

local function expandEventSourceUrl(templateUrl, pingSeconds)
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

local function formatSender(email)
	local fromList = email and email.from
	if type(fromList) == "table" and #fromList > 0 then
		local first = fromList[1]
		if type(first) == "table" then
			local name = collapseWhitespace(first.name or "")
			local addr = collapseWhitespace(first.email or "")
			if name ~= "" then
				return truncate(name, 80)
			elseif addr ~= "" then
				return truncate(addr, 80)
			end
		end
	end
	return "Fastmail"
end

local function formatNotification(email)
	local sender = formatSender(email)
	local subject = collapseWhitespace((email and email.subject) or "")
	if subject == "" then
		subject = "(No subject)"
	end
	local preview = collapseWhitespace((email and email.preview) or "")
	local body = truncate(subject, 120)
	if preview ~= "" then
		body = body .. "\n" .. truncate(preview, 180)
	end
	return sender, body
end

local function formatEmailListItem(email)
	local subject = collapseWhitespace((email and email.subject) or "")
	if subject == "" then
		subject = "(No subject)"
	end
	local preview = collapseWhitespace((email and email.preview) or "")
	return {
		id = email.id,
		sender = formatSender(email),
		subject = truncate(subject, 120),
		preview = truncate(preview, 200),
		receivedAt = nonEmptyString(email and email.receivedAt) or "",
	}
end

local function buildUnreadEmailList(orderedIds, emailList, maxItems)
	local cap = math.max(1, math.floor(maxItems or MAX_INBOX_ITEMS))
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
				table.insert(items, formatEmailListItem(email))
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
		table.insert(items, formatEmailListItem(fallback[i]))
	end
	return items
end

local function formatRecipients(addrList)
	if type(addrList) ~= "table" or #addrList == 0 then
		return ""
	end
	local parts = {}
	for _, entry in ipairs(addrList) do
		if type(entry) == "table" then
			local name = collapseWhitespace(entry.name or "")
			local addr = collapseWhitespace(entry.email or "")
			if name ~= "" and addr ~= "" and name ~= addr then
				table.insert(parts, name .. " <" .. addr .. ">")
			elseif addr ~= "" then
				table.insert(parts, addr)
			elseif name ~= "" then
				table.insert(parts, name)
			end
		end
	end
	return truncate(table.concat(parts, ", "), 200)
end

local HTML_ENTITIES = {
	nbsp = " ",
	lt = "<",
	gt = ">",
	quot = '"',
	apos = "'",
	amp = "&",
}

local function decodeHtmlEntity(ent)
	local lower = string.lower(ent)
	local named = HTML_ENTITIES[lower]
	if named ~= nil then
		return named
	end
	local dec = string.match(lower, "^#(%d+)$")
	if dec ~= nil then
		local code = tonumber(dec)
		if code ~= nil and code >= 32 and code <= 0x10FFFF then
			return utf8.char(code)
		end
	end
	local hex = string.match(lower, "^#x(%x+)$")
	if hex ~= nil then
		local code = tonumber(hex, 16)
		if code ~= nil and code >= 32 and code <= 0x10FFFF then
			return utf8.char(code)
		end
	end
	return "&" .. ent .. ";"
end

local function stripHtmlToText(html)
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
	return trim(text)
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
				then stripHtmlToText(val.value)
				else trim(string.gsub(val.value, "\r\n", "\n"))
			if chunk ~= "" then
				table.insert(chunks, chunk)
			end
		end
	end
	return trim(table.concat(chunks, "\n\n"))
end

local function extractEmailBodyText(email)
	if type(email) ~= "table" then
		return "(No text content)"
	end
	local bodyText = extractPartTexts(email.textBody, email.bodyValues, false)
	if bodyText == "" then
		bodyText = extractPartTexts(email.htmlBody, email.bodyValues, true)
	end
	if bodyText == "" then
		bodyText = collapseWhitespace(email.preview or "")
	end
	if bodyText == "" then
		return "(No text content)"
	end
	return truncate(bodyText, MAX_BODY_CHARS)
end

local function filterNotifiableEmails(emails, inboxId, notifiedSet)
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

local function buildNotificationQueue(emails, maxPerSync, account)
	local queue = {}
	if type(emails) ~= "table" or #emails == 0 then
		return queue
	end
	local cap = math.max(1, math.floor(maxPerSync or DEFAULT_CONFIG.maxNotificationsPerSync))
	local total = #emails
	local individualCount = if total <= cap then total else cap - 1

	for i = 1, individualCount do
		local email = emails[i]
		local summary, body = formatNotification(email)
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

local function unreadEmailQueryCall(accountId, inboxId, limit, includeSort, callId)
	local args = {
		accountId = accountId,
		filter = {
			inMailbox = inboxId,
			notKeyword = "$seen",
		},
		limit = limit,
		calculateTotal = true,
	}
	if includeSort then
		args.sort = {
			{ property = "receivedAt", isAscending = false },
		}
	end
	return { "Email/query", args, callId }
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
		if type(mb) == "table" and mb.role == "inbox" and nonEmptyString(mb.id) ~= nil then
			return mb.id
		end
	end
	for _, mb in ipairs(mailboxes) do
		if
			type(mb) == "table"
			and type(mb.name) == "string"
			and string.lower(mb.name) == "inbox"
			and nonEmptyString(mb.id) ~= nil
		then
			return mb.id
		end
	end
	return nil
end

local function extractUnreadTotal(qData)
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

local function parseSession(decoded)
	if type(decoded) ~= "table" then
		return nil
	end
	local apiUrl = nonEmptyString(trim(decoded.apiUrl))
	local eventSourceUrl = nonEmptyString(trim(decoded.eventSourceUrl))
	local primaryAccounts = type(decoded.primaryAccounts) == "table" and decoded.primaryAccounts
	local accountId = primaryAccounts and nonEmptyString(primaryAccounts[JMAP_MAIL]) or nil
	if apiUrl == nil or eventSourceUrl == nil or accountId == nil then
		return nil
	end
	return {
		apiUrl = apiUrl,
		eventSourceUrl = eventSourceUrl,
		accountId = accountId,
	}
end

local function parseSseStateChange(eventType, rawData, accountId, decodeJson)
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
		return nonEmptyString(acctChanges.Email)
	end
	return nil
end

local function createSseFrameParser()
	local sseEvent = ""
	local sseData = {}

	return function(rawLine)
		if type(rawLine) ~= "string" then
			return nil
		end
		local line = string.gsub(rawLine, "\r$", "")
		if line == "" then
			if #sseData == 0 then
				sseEvent = ""
				return nil
			end
			local frame = {
				eventType = sseEvent,
				rawData = table.concat(sseData, "\n"),
			}
			sseEvent = ""
			sseData = {}
			return frame
		elseif string.sub(line, 1, 1) == ":" then
			return {}
		elseif string.sub(line, 1, 6) == "event:" then
			sseEvent = trim(string.sub(line, 7))
			return {}
		elseif string.sub(line, 1, 5) == "data:" then
			local payload = string.sub(line, 6)
			if string.sub(payload, 1, 1) == " " then
				payload = string.sub(payload, 2)
			end
			table.insert(sseData, payload)
		end
		return nil
	end
end

local function createStateStore(host, log)
	local state = {
		accountId = nil,
		inboxId = nil,
		emailState = nil,
		notifiedIds = {},
		notifiedSet = {},
	}

	local store = {}

	local function stateFilePath()
		local dir = host.pluginDataDir()
		if type(dir) ~= "string" or dir == "" then
			return nil
		end
		return dir .. "/state.json"
	end

	local function rememberNotified(id)
		if type(id) ~= "string" or id == "" or state.notifiedSet[id] then
			return false
		end
		state.notifiedSet[id] = true
		table.insert(state.notifiedIds, id)
		while #state.notifiedIds > MAX_NOTIFIED_IDS do
			local evicted = table.remove(state.notifiedIds, 1)
			if evicted ~= nil then
				state.notifiedSet[evicted] = nil
			end
		end
		return true
	end

	local function save()
		local path = stateFilePath()
		if path == nil then
			return
		end
		local payload = {
			version = STATE_VERSION,
			accountId = state.accountId,
			inboxId = state.inboxId,
			emailState = state.emailState,
		}
		-- Omit an empty list so Luau's JSON encoder never serializes `{}` as a JSON object.
		if #state.notifiedIds > 0 then
			payload.notifiedIds = state.notifiedIds
		end
		local encoded, err = host.json.encode(payload)
		if encoded == nil then
			log("failed to encode state: " .. tostring(err))
			return
		end
		local tmpPath = path .. ".tmp"
		local ok, writeErr = host.writeFile(tmpPath, encoded)
		if not ok then
			log("failed to write temp state: " .. tostring(writeErr))
			return
		end
		local renamed, renameErr = host.renameFile(tmpPath, path)
		if not renamed then
			log("failed to atomically replace state: " .. tostring(renameErr))
		end
	end

	function store.load()
		local path = stateFilePath()
		if path == nil or not host.fileExists(path) then
			return
		end
		local raw = host.readFile(path)
		if type(raw) ~= "string" or raw == "" then
			return
		end
		local decoded = host.json.decode(raw)
		if type(decoded) ~= "table" then
			log("ignoring unreadable persisted state json")
			return
		end
		state.accountId = nonEmptyString(decoded.accountId)
		state.inboxId = nonEmptyString(decoded.inboxId)
		state.emailState = nonEmptyString(decoded.emailState)
		state.notifiedIds = {}
		state.notifiedSet = {}
		if type(decoded.notifiedIds) == "table" then
			for _, id in ipairs(decoded.notifiedIds) do
				rememberNotified(id)
			end
		end
	end

	function store.resetForAccount(accountId)
		if state.accountId ~= nil and state.accountId ~= accountId then
			state.accountId = accountId
			state.inboxId = nil
			state.emailState = nil
			state.notifiedIds = {}
			state.notifiedSet = {}
		end
	end

	function store.needsBootstrap()
		return state.inboxId == nil or state.emailState == nil
	end

	function store.getInboxId()
		return state.inboxId
	end

	function store.getEmailState()
		return state.emailState
	end

	function store.isNotified(id)
		return state.notifiedSet[id] == true
	end

	function store.filterUnnotified(emails, inboxId)
		return filterNotifiableEmails(emails, inboxId, state.notifiedSet)
	end

	function store.recordDelivered(accountIdSnapshot, ids, persistNow)
		if state.accountId ~= nil and state.accountId ~= accountIdSnapshot then
			return 0
		end
		local count = 0
		for _, id in ipairs(ids) do
			rememberNotified(id)
			count = count + 1
		end
		if persistNow and count > 0 then
			save()
		end
		return count
	end

	function store.commitSyncState(newEmailState, hadDeliveries)
		local stateAdvanced = newEmailState ~= nil and newEmailState ~= state.emailState
		if stateAdvanced then
			state.emailState = newEmailState
		end
		if stateAdvanced or hadDeliveries then
			save()
		end
		return stateAdvanced
	end

	function store.commitBootstrap(accountId, inboxId, emailState, initialIds)
		state.accountId = accountId
		state.inboxId = inboxId
		state.emailState = emailState
		if type(initialIds) == "table" then
			for _, id in ipairs(initialIds) do
				rememberNotified(id)
			end
		end
		save()
	end

	return store
end

function M.createService(host)
	local h = host or noctalia

	local cfg = {
		account = DEFAULT_CONFIG.account,
		sessionUrl = DEFAULT_CONFIG.sessionUrl,
		tokenFile = DEFAULT_CONFIG.tokenFile,
		openCommand = DEFAULT_CONFIG.openCommand,
		pollFallbackMs = DEFAULT_CONFIG.pollFallbackMs,
		maxNotificationsPerSync = DEFAULT_CONFIG.maxNotificationsPerSync,
	}

	local runtime = {
		token = nil,
		session = nil,
		syncActive = false,
		syncPending = false,
		suspended = false,
		followUpCount = 0,
		opEpoch = 0,
		bodyEpoch = 0,
		activeBodyId = nil,
		activeStream = nil,
		syncRetry = { step = 0, nextAtMs = 0 },
		sseRetry = { step = 0, nextAtMs = 0 },
		lastSyncAtMs = 0,
		unreadCount = nil,
		unreadEmails = {},
		status = "starting",
	}

	local lastPublished = {}
	local lastPublishedUnreadJson = nil
	local bodyCache = {}
	local bodyCacheOrder = {}

	local function log(msg)
		h.log("[fastmail-jmap] " .. msg)
	end

	local stateStore = createStateStore(h, log)

	local function setPublished(key, val)
		if val ~= nil and lastPublished[key] ~= val then
			lastPublished[key] = val
			h.state.set(key, val)
		end
	end

	local function unreadListKey(list)
		if type(list) ~= "table" or #list == 0 then
			return "[]"
		end
		return h.json.encode(list) or ""
	end

	local function publishUiState()
		if not h.state or not h.state.set then
			return
		end
		setPublished("status", runtime.status)
		setPublished("account", cfg.account)
		if runtime.unreadCount ~= nil then
			setPublished("unread_count", runtime.unreadCount)
		end
		local listKey = unreadListKey(runtime.unreadEmails)
		if listKey ~= lastPublishedUnreadJson then
			lastPublishedUnreadJson = listKey
			h.state.set("unread_emails", runtime.unreadEmails)
		end
		if runtime.lastSyncAtMs > 0 then
			setPublished("last_sync_ms", runtime.lastSyncAtMs)
		end
	end

	local function setStatus(status)
		runtime.status = status
		publishUiState()
	end

	local function readConfig()
		local function strCfg(key, fallback)
			local v = h.getConfig(key)
			if type(v) == "string" and trim(v) ~= "" then
				return trim(v)
			end
			return fallback
		end
		local function intCfg(key, fallback, minVal, maxVal)
			local v = h.getConfig(key)
			if type(v) == "number" then
				local n = math.floor(v)
				if n < minVal then
					return minVal
				end
				if n > maxVal then
					return maxVal
				end
				return n
			end
			return fallback
		end
		cfg.account = strCfg("account", DEFAULT_CONFIG.account)
		cfg.sessionUrl = strCfg("session_url", DEFAULT_CONFIG.sessionUrl)
		cfg.tokenFile = strCfg("token_file", DEFAULT_CONFIG.tokenFile)
		cfg.openCommand = strCfg("open_command", DEFAULT_CONFIG.openCommand)
		cfg.pollFallbackMs = intCfg("poll_fallback_seconds", 300, 30, 3600) * 1000
		cfg.maxNotificationsPerSync = intCfg("max_notifications_per_sync", DEFAULT_CONFIG.maxNotificationsPerSync, 1, 100)
	end

	local function resetRetry(retryState)
		retryState.step = 0
		retryState.nextAtMs = 0
	end

	local function advanceBackoff(retryState)
		retryState.step = math.min(retryState.step + 1, #BACKOFF_SECONDS)
		local delaySec = BACKOFF_SECONDS[retryState.step]
		retryState.nextAtMs = h.nowMs() + delaySec * 1000
		return delaySec
	end

	local function scheduleSyncRetry(reason)
		local delaySec = advanceBackoff(runtime.syncRetry)
		setStatus("retrying")
		log("retry scheduled in " .. tostring(delaySec) .. "s (" .. reason .. ")")
	end

	local function scheduleSseRetry(reason)
		local delaySec = advanceBackoff(runtime.sseRetry)
		setStatus("retrying")
		log("sse retry scheduled in " .. tostring(delaySec) .. "s (" .. reason .. ")")
	end

	local function bumpOpEpoch()
		runtime.opEpoch = runtime.opEpoch + 1
		runtime.syncActive = false
		runtime.syncPending = false
		runtime.followUpCount = 0
	end

	local function stopStream()
		local conn = runtime.activeStream
		if conn == nil then
			return
		end
		runtime.activeStream = nil
		if conn.handle ~= nil and type(conn.handle.stop) == "function" then
			conn.handle.stop()
		end
	end

	local function clearBodyCache()
		bodyCache = {}
		bodyCacheOrder = {}
		runtime.bodyEpoch = runtime.bodyEpoch + 1
	end

	local function cacheEmailBody(emailId, entry)
		if bodyCache[emailId] == nil then
			table.insert(bodyCacheOrder, emailId)
		end
		bodyCache[emailId] = entry
		while #bodyCacheOrder > MAX_BODY_CACHE do
			local evicted = table.remove(bodyCacheOrder, 1)
			if evicted ~= nil then
				bodyCache[evicted] = nil
			end
		end
	end

	local function invalidateAuth()
		stopStream()
		bumpOpEpoch()
		clearBodyCache()
		runtime.token = nil
		runtime.session = nil
		resetRetry(runtime.sseRetry)
	end

	local requestSync

	local function openEventStream()
		if runtime.suspended or runtime.activeStream ~= nil or runtime.token == nil or runtime.session == nil then
			return
		end
		local url = expandEventSourceUrl(runtime.session.eventSourceUrl, 300)
		if url == nil then
			return
		end

		local conn = { handle = nil }
		runtime.activeStream = conn
		local feedSseLine = createSseFrameParser()

		local function noteHealthyTraffic()
			if runtime.sseRetry.step > 0 or runtime.sseRetry.nextAtMs > 0 then
				resetRetry(runtime.sseRetry)
			end
			if runtime.status == "retrying" and runtime.syncRetry.nextAtMs == 0 then
				setStatus("connected")
			end
		end

		local handle = h.httpStream({
			url = url,
			headers = {
				"Accept: text/event-stream",
				"Authorization: Bearer " .. runtime.token,
			},
		}, function(rawLine)
			if runtime.activeStream ~= conn then
				return
			end
			local frame = feedSseLine(rawLine)
			if frame == nil then
				return
			end
			noteHealthyTraffic()
			if frame.eventType ~= nil then
				local accountId = runtime.session and runtime.session.accountId
				local nextEmailState = parseSseStateChange(frame.eventType, frame.rawData, accountId, h.json.decode)
				if nextEmailState ~= nil and nextEmailState ~= stateStore.getEmailState() then
					requestSync("sse")
				end
			end
		end, function(result)
			if runtime.activeStream ~= conn then
				return
			end
			runtime.activeStream = nil
			if runtime.suspended then
				return
			end
			local status = (type(result) == "table" and result.status) or 0
			if status == 401 or status == 403 then
				invalidateAuth()
				scheduleSyncRetry("sse auth rejected (" .. tostring(status) .. ")")
			else
				scheduleSseRetry("sse closed (status=" .. tostring(status) .. ")")
			end
		end)

		if runtime.activeStream ~= conn then
			if handle ~= nil and type(handle.stop) == "function" then
				handle.stop()
			end
			return
		end
		if handle == nil then
			runtime.activeStream = nil
			scheduleSseRetry("httpStream refused")
		else
			conn.handle = handle
		end
	end

	local function finishSyncFailure(reason)
		runtime.syncActive = false
		runtime.syncPending = false
		runtime.followUpCount = 0
		scheduleSyncRetry(reason or "sync failed")
	end

	local function finishSyncSuccess(hasMoreChanges, stateAdvanced)
		runtime.syncActive = false
		runtime.lastSyncAtMs = h.nowMs()
		resetRetry(runtime.syncRetry)
		if runtime.sseRetry.nextAtMs == 0 then
			setStatus("connected")
		else
			publishUiState()
		end

		if not runtime.suspended and runtime.activeStream == nil and runtime.sseRetry.nextAtMs == 0 then
			openEventStream()
		end

		local wantFollowUp = hasMoreChanges or runtime.syncPending
		runtime.syncPending = false
		if not wantFollowUp or runtime.suspended then
			runtime.followUpCount = 0
			return
		end

		if hasMoreChanges and not stateAdvanced then
			runtime.followUpCount = 0
			scheduleSyncRetry("server returned hasMoreChanges without advancing state")
			return
		end

		if runtime.followUpCount >= MAX_FOLLOW_UP_SYNCS then
			runtime.followUpCount = 0
			scheduleSyncRetry("follow-up sync cap reached (" .. tostring(MAX_FOLLOW_UP_SYNCS) .. ")")
			return
		end

		runtime.followUpCount = runtime.followUpCount + 1
		requestSync("follow-up")
	end

	local function requestJson(req, onDone)
		local epoch = runtime.opEpoch
		local accepted = h.http(req, function(res)
			if epoch ~= runtime.opEpoch then
				return
			end
			if type(res) ~= "table" or not res.ok then
				onDone(false, nil, "network error")
				return
			end
			if res.status == 401 or res.status == 403 then
				invalidateAuth()
				onDone(false, nil, "auth rejected (" .. tostring(res.status) .. ")")
				return
			end
			if res.status < 200 or res.status >= 300 then
				onDone(false, nil, "http status " .. tostring(res.status))
				return
			end
			local decoded, decErr = h.json.decode(res.body)
			if type(decoded) ~= "table" then
				onDone(false, nil, "invalid json: " .. tostring(decErr))
				return
			end
			onDone(true, decoded, nil)
		end)
		if not accepted then
			onDone(false, nil, "http queue busy")
		end
	end

	local function postJmap(methodCalls, onResult)
		if runtime.token == nil or runtime.session == nil then
			onResult(false, nil, "auth unavailable")
			return
		end
		local body, err = h.json.encode({
			using = { JMAP_CORE, JMAP_MAIL },
			methodCalls = methodCalls,
		})
		if body == nil then
			onResult(false, nil, "encode error: " .. tostring(err))
			return
		end
		requestJson({
			url = runtime.session.apiUrl,
			method = "POST",
			headers = {
				"Authorization: Bearer " .. runtime.token,
				"Accept: application/json",
				"Content-Type: application/json",
			},
			body = body,
		}, function(ok, decoded, reqErr)
			if not ok then
				onResult(false, nil, reqErr)
				return
			end
			if type(decoded.methodResponses) ~= "table" then
				onResult(false, nil, "missing jmap methodResponses")
				return
			end
			onResult(true, decoded.methodResponses, nil)
		end)
	end

	local function deliverAndCommit(accountIdSnapshot, toNotify, newState, hasMore, failReason)
		local queue = buildNotificationQueue(toNotify, cfg.maxNotificationsPerSync, cfg.account)
		if #queue == 0 then
			local stateAdvanced = stateStore.commitSyncState(newState, false)
			finishSyncSuccess(hasMore, stateAdvanced)
			return
		end

		if type(h.notify) ~= "function" then
			log("noctalia.notify unavailable")
			finishSyncFailure(failReason)
			return
		end

		local deliveredCount = 0
		local allDelivered = true
		for _, item in ipairs(queue) do
			local isSingle = #item.ids == 1
			local actionContext = isSingle and item.ids[1] or "__inbox__"
			local actionLabel = isSingle and "Open in aerc" or "Open inbox"
			local ok, notifyErr = pcall(h.notify, item.summary, item.body, {
				actions = {
					{ id = "default", label = actionLabel },
				},
				onAction = "onNotificationAction",
				context = actionContext,
			})
			if ok then
				deliveredCount = deliveredCount + stateStore.recordDelivered(accountIdSnapshot, item.ids, false)
			else
				allDelivered = false
				log("noctalia.notify failed: " .. tostring(notifyErr))
			end
		end

		if allDelivered then
			local stateAdvanced = stateStore.commitSyncState(newState, deliveredCount > 0)
			finishSyncSuccess(hasMore, stateAdvanced)
		else
			if deliveredCount > 0 then
				stateStore.commitSyncState(nil, true)
			end
			finishSyncFailure(failReason)
		end
	end

	local function runBootstrap()
		local accountId = runtime.session.accountId
		postJmap({
			{
				"Mailbox/get",
				{
					accountId = accountId,
					properties = { "id", "name", "role" },
				},
				"mb",
			},
		}, function(ok, responses, err)
			if not ok then
				finishSyncFailure("mailbox lookup: " .. tostring(err))
				return
			end
			local mbName, mbData = findMethodResponse(responses, "mb")
			if mbName ~= "Mailbox/get" or type(mbData) ~= "table" or type(mbData.list) ~= "table" then
				finishSyncFailure("unexpected Mailbox/get response")
				return
			end
			local inboxId = findInboxId(mbData.list)
			if inboxId == nil then
				finishSyncFailure("inbox mailbox not found")
				return
			end

			if stateStore.getEmailState() ~= nil then
				stateStore.commitBootstrap(accountId, inboxId, stateStore.getEmailState(), nil)
				finishSyncSuccess(true, true)
				return
			end

			postJmap({
				unreadEmailQueryCall(accountId, inboxId, 50, true, "q"),
				{
					"Email/get",
					{
						accountId = accountId,
						["#ids"] = {
							resultOf = "q",
							name = "Email/query",
							path = "/ids",
						},
						properties = EMAIL_PROPERTIES,
					},
					"g",
				},
			}, function(ok2, responses2, err2)
				if not ok2 then
					finishSyncFailure("bootstrap query: " .. tostring(err2))
					return
				end
				local qName, qData = findMethodResponse(responses2, "q")
				local gName, gData = findMethodResponse(responses2, "g")
				if
					qName ~= "Email/query"
					or gName ~= "Email/get"
					or type(gData) ~= "table"
					or type(gData.state) ~= "string"
				then
					finishSyncFailure("invalid bootstrap Email/get response")
					return
				end
				local total = extractUnreadTotal(qData)
				if total ~= nil then
					runtime.unreadCount = total
				end
				if runtime.unreadCount == 0 then
					runtime.unreadEmails = {}
				elseif type(gData.list) == "table" then
					runtime.unreadEmails = buildUnreadEmailList(qData and qData.ids, gData.list, MAX_INBOX_ITEMS)
				end
				local initialIds = (type(qData) == "table" and type(qData.ids) == "table") and qData.ids or nil
				stateStore.commitBootstrap(accountId, inboxId, gData.state, initialIds)
				log("bootstrapped state=" .. gData.state .. " unread=" .. tostring(runtime.unreadCount))
				finishSyncSuccess(false, true)
			end)
		end)
	end

	local function runFallbackFullSync()
		local accountId = runtime.session.accountId
		local inboxId = stateStore.getInboxId()
		log("running Email/query fallback (cannotCalculateChanges)")
		postJmap({
			unreadEmailQueryCall(accountId, inboxId, 50, true, "q"),
			{
				"Email/get",
				{
					accountId = accountId,
					["#ids"] = {
						resultOf = "q",
						name = "Email/query",
						path = "/ids",
					},
					properties = EMAIL_PROPERTIES,
				},
				"g",
			},
		}, function(ok, responses, err)
			if not ok then
				finishSyncFailure("fallback query: " .. tostring(err))
				return
			end
			local qName, qData = findMethodResponse(responses, "q")
			local gName, gData = findMethodResponse(responses, "g")
			if
				qName ~= "Email/query"
				or gName ~= "Email/get"
				or type(gData) ~= "table"
				or type(gData.state) ~= "string"
				or type(gData.list) ~= "table"
			then
				finishSyncFailure("invalid fallback response")
				return
			end
			local total = extractUnreadTotal(qData)
			if total ~= nil then
				runtime.unreadCount = total
			end
			if runtime.unreadCount == 0 then
				runtime.unreadEmails = {}
			else
				runtime.unreadEmails = buildUnreadEmailList(qData and qData.ids, gData.list, MAX_INBOX_ITEMS)
			end
			local toNotify = stateStore.filterUnnotified(gData.list, inboxId)
			deliverAndCommit(accountId, toNotify, gData.state, false, "fallback notification delivery failed")
		end)
	end

	local function runJmapSync(reason)
		local accountId = runtime.session.accountId
		stateStore.resetForAccount(accountId)

		if stateStore.needsBootstrap() then
			runBootstrap()
			return
		end

		local inboxId = stateStore.getInboxId()
		postJmap({
			{
				"Email/changes",
				{
					accountId = accountId,
					sinceState = stateStore.getEmailState(),
					maxChanges = 100,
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
					properties = EMAIL_PROPERTIES,
				},
				"g",
			},
			unreadEmailQueryCall(accountId, inboxId, MAX_INBOX_ITEMS, true, "u"),
			{
				"Email/get",
				{
					accountId = accountId,
					["#ids"] = {
						resultOf = "u",
						name = "Email/query",
						path = "/ids",
					},
					properties = EMAIL_PROPERTIES,
				},
				"ug",
			},
		}, function(ok, responses, err)
			if not ok then
				finishSyncFailure("changes (" .. tostring(reason) .. "): " .. tostring(err))
				return
			end

			local cName, cData = findMethodResponse(responses, "c")
			local uName, uData = findMethodResponse(responses, "u")
			local ugName, ugData = findMethodResponse(responses, "ug")
			if uName == "Email/query" and type(uData) == "table" then
				local total = extractUnreadTotal(uData)
				if total ~= nil then
					runtime.unreadCount = total
				end
				if runtime.unreadCount == 0 then
					runtime.unreadEmails = {}
				elseif ugName == "Email/get" and type(ugData) == "table" and type(ugData.list) == "table" then
					runtime.unreadEmails = buildUnreadEmailList(uData.ids, ugData.list, MAX_INBOX_ITEMS)
				end
			end

			if cName == "error" and type(cData) == "table" and cData.type == "cannotCalculateChanges" then
				runFallbackFullSync()
				return
			end

			if cName ~= "Email/changes" or type(cData) ~= "table" or type(cData.newState) ~= "string" then
				finishSyncFailure("unexpected Email/changes response: " .. tostring(cName))
				return
			end

			local gName, gData = findMethodResponse(responses, "g")
			if gName ~= "Email/get" or type(gData) ~= "table" or type(gData.list) ~= "table" then
				finishSyncFailure("unexpected Email/get response: " .. tostring(gName))
				return
			end

			local toNotify = stateStore.filterUnnotified(gData.list, inboxId)
			deliverAndCommit(
				accountId,
				toNotify,
				cData.newState,
				cData.hasMoreChanges == true,
				"notification delivery failed"
			)
		end)
	end

	local function loadToken()
		if type(cfg.tokenFile) ~= "string" or cfg.tokenFile == "" or not h.fileExists(cfg.tokenFile) then
			return nil
		end
		local raw = h.readFile(cfg.tokenFile)
		if type(raw) ~= "string" then
			return nil
		end
		return nonEmptyString(trim(raw))
	end

	local function fetchSession(onDone)
		requestJson({
			url = cfg.sessionUrl,
			method = "GET",
			headers = {
				"Authorization: Bearer " .. runtime.token,
				"Accept: application/json",
			},
		}, function(ok, decoded, err)
			if not ok then
				onDone(false, "session fetch: " .. tostring(err))
				return
			end
			local parsed = parseSession(decoded)
			if parsed == nil then
				onDone(false, "invalid jmap session payload")
				return
			end
			runtime.session = parsed
			onDone(true, nil)
		end)
	end

	local function ensureSession(onReady, onError)
		if runtime.token == nil then
			local token = loadToken()
			if token == nil then
				onError("token file unavailable")
				return
			end
			runtime.token = token
		end
		if runtime.session ~= nil then
			onReady()
			return
		end
		fetchSession(function(ok, err)
			if ok then
				onReady()
			else
				onError(err or "session unavailable")
			end
		end)
	end

	local function openEmailInClient(emailId)
		local cmd = nonEmptyString(cfg.openCommand)
		if cmd == nil or type(h.runAsync) ~= "function" then
			return
		end
		local targetId = nonEmptyString(emailId)
		if targetId ~= nil then
			h.runAsync({ cmd, targetId })
		else
			h.runAsync({ cmd })
		end
	end

	local function publishBodyError(emailId, errMsg)
		if h.state and h.state.set then
			h.state.set("email_body", {
				id = emailId,
				status = "error",
				error = tostring(errMsg),
			})
		end
	end

	local function handleBodyRequest(req)
		if type(req) ~= "table" or nonEmptyString(req.id) == nil then
			return
		end
		local emailId = req.id
		runtime.activeBodyId = emailId

		if bodyCache[emailId] ~= nil then
			if h.state and h.state.set then
				h.state.set("email_body", bodyCache[emailId])
			end
			return
		end

		if h.state and h.state.set then
			h.state.set("email_body", { id = emailId, status = "loading" })
		end

		local reqBodyEpoch = runtime.bodyEpoch
		ensureSession(function()
			if reqBodyEpoch ~= runtime.bodyEpoch or runtime.activeBodyId ~= emailId then
				return
			end
			postJmap({
				{
					"Email/get",
					{
						accountId = runtime.session.accountId,
						ids = { emailId },
						properties = EMAIL_BODY_PROPERTIES,
						fetchTextBodyValues = true,
						fetchHTMLBodyValues = true,
						maxBodyValueBytes = 65536,
					},
					"body",
				},
			}, function(ok, responses, err)
				if reqBodyEpoch ~= runtime.bodyEpoch or runtime.activeBodyId ~= emailId then
					return
				end
				if not ok then
					publishBodyError(emailId, err or "request failed")
					return
				end
				local gName, gData = findMethodResponse(responses, "body")
				if gName ~= "Email/get" or type(gData) ~= "table" or type(gData.list) ~= "table" then
					publishBodyError(emailId, "unexpected Email/get body response")
					return
				end
				local emailObj = gData.list[1]
				if type(emailObj) ~= "table" then
					publishBodyError(emailId, "message not found")
					return
				end
				local subject = collapseWhitespace(emailObj.subject or "")
				if subject == "" then
					subject = "(No subject)"
				end
				local entry = {
					id = emailId,
					status = "ready",
					sender = formatSender(emailObj),
					to = formatRecipients(emailObj.to),
					subject = truncate(subject, 200),
					receivedAt = nonEmptyString(emailObj.receivedAt) or "",
					text = extractEmailBodyText(emailObj),
				}
				cacheEmailBody(emailId, entry)
				if h.state and h.state.set then
					h.state.set("email_body", entry)
				end
			end)
		end, function(err)
			if reqBodyEpoch ~= runtime.bodyEpoch or runtime.activeBodyId ~= emailId then
				return
			end
			publishBodyError(emailId, err)
		end)
	end

	requestSync = function(reason)
		if runtime.suspended then
			return
		end
		if runtime.syncActive then
			runtime.syncPending = true
			return
		end
		runtime.syncActive = true
		runtime.syncPending = false
		ensureSession(function()
			runJmapSync(reason)
		end, function(err)
			runtime.syncActive = false
			if runtime.token == nil then
				scheduleSyncRetry(err)
			else
				finishSyncFailure(err)
			end
		end)
	end

	local controller = {}

	function controller.init()
		readConfig()
		stateStore.load()
		publishUiState()
		if h.setUpdateInterval then
			h.setUpdateInterval(5000)
		end
		if h.state and h.state.watch then
			local lastSyncRequestToken = h.state.get and h.state.get("sync_requested_at") or nil
			h.state.watch("sync_requested_at", function(val)
				if val ~= nil and val ~= lastSyncRequestToken then
					lastSyncRequestToken = val
					resetRetry(runtime.syncRetry)
					requestSync("manual")
				end
			end)

			local lastBodyRequest = h.state.get and h.state.get("body_request") or nil
			h.state.watch("body_request", function(val)
				if type(val) ~= "table" then
					return
				end
				local lastTs = type(lastBodyRequest) == "table" and lastBodyRequest.requestedAt or nil
				if val.requestedAt ~= nil and val.requestedAt == lastTs then
					return
				end
				lastBodyRequest = val
				handleBodyRequest(val)
			end)
		end
		requestSync("startup")
	end

	function controller.update()
		if runtime.suspended then
			return
		end
		local now = h.nowMs()
		if runtime.syncRetry.nextAtMs > 0 then
			if now >= runtime.syncRetry.nextAtMs then
				runtime.syncRetry.nextAtMs = 0
				requestSync("retry")
			end
			return
		end
		if runtime.token ~= nil and runtime.session ~= nil then
			if runtime.activeStream == nil and (runtime.sseRetry.nextAtMs == 0 or now >= runtime.sseRetry.nextAtMs) then
				runtime.sseRetry.nextAtMs = 0
				openEventStream()
			end
			if runtime.lastSyncAtMs > 0 and (now - runtime.lastSyncAtMs) >= cfg.pollFallbackMs then
				requestSync("poll-fallback")
			end
		end
	end

	function controller.onSuspend()
		runtime.suspended = true
		stopStream()
		bumpOpEpoch()
		setStatus("suspended")
	end

	function controller.onResume()
		runtime.suspended = false
		stopStream()
		bumpOpEpoch()
		resetRetry(runtime.syncRetry)
		resetRetry(runtime.sseRetry)
		setStatus("resuming")
		requestSync("resume")
	end

	function controller.onConfigChanged()
		local prevTokenFile = cfg.tokenFile
		local prevSessionUrl = cfg.sessionUrl
		readConfig()
		if prevTokenFile ~= cfg.tokenFile or prevSessionUrl ~= cfg.sessionUrl then
			invalidateAuth()
		end
		resetRetry(runtime.syncRetry)
		resetRetry(runtime.sseRetry)
		publishUiState()
		requestSync("config-changed")
	end

	function controller.onIpc(event)
		if event == "sync" or event == "refresh" then
			resetRetry(runtime.syncRetry)
			requestSync("ipc")
		end
	end

	function controller.onNotificationAction(_actionId, context)
		if context == "__inbox__" then
			if type(h.togglePanel) == "function" then
				h.togglePanel("jungblee/fastmail-jmap:inbox-panel")
			else
				openEmailInClient(nil)
			end
			return
		end
		if nonEmptyString(context) ~= nil then
			openEmailInClient(context)
		end
	end

	function controller.onExit()
		stopStream()
	end

	return controller
end

return M
