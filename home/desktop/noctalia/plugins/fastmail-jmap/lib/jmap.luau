--!nonstrict

local M = {}

local JMAP_CORE = "urn:ietf:params:jmap:core"
local JMAP_MAIL = "urn:ietf:params:jmap:mail"
local STATE_VERSION = 1
local MAX_NOTIFIED_IDS = 500
local MAX_FOLLOW_UP_SYNCS = 10
local BACKOFF_SECONDS = { 2, 5, 15, 30, 60 }
local EMAIL_PROPERTIES = { "id", "subject", "from", "preview", "receivedAt", "mailboxIds", "keywords" }

local DEFAULT_CONFIG = {
	account = "me@jungbl33.com",
	sessionUrl = "https://api.fastmail.com/jmap/session",
	tokenFile = "/run/agenix/fastmail-jmap-notify",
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

	function store.rememberNotified(id)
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
				store.rememberNotified(id)
			end
		end
	end

	function store.save()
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

	function store.resetForAccount(accountId)
		if state.accountId ~= nil and state.accountId ~= accountId then
			state.accountId = accountId
			state.inboxId = nil
			state.emailState = nil
			state.notifiedIds = {}
			state.notifiedSet = {}
		end
	end

	function store.setMailbox(accountId, inboxId)
		state.accountId = accountId
		state.inboxId = inboxId
	end

	function store.setEmailState(emailState)
		state.emailState = emailState
	end

	function store.needsBootstrap()
		return state.inboxId == nil or state.emailState == nil
	end

	function store.getAccountId()
		return state.accountId
	end

	function store.getInboxId()
		return state.inboxId
	end

	function store.getEmailState()
		return state.emailState
	end

	function store.getNotifiedSet()
		return state.notifiedSet
	end

	return store
end

function M.createService(host)
	local h = host or noctalia

	local cfg = {
		account = DEFAULT_CONFIG.account,
		sessionUrl = DEFAULT_CONFIG.sessionUrl,
		tokenFile = DEFAULT_CONFIG.tokenFile,
		pollFallbackMs = DEFAULT_CONFIG.pollFallbackMs,
		maxNotificationsPerSync = DEFAULT_CONFIG.maxNotificationsPerSync,
	}

	local runtime = {
		token = nil,
		session = nil,
		syncPhase = "idle",
		syncPending = false,
		suspended = false,
		followUpCount = 0,
		opEpoch = 0,
		streamSeq = 0,
		activeStreamId = 0,
		stream = nil,
		syncRetry = { step = 0, nextAtMs = 0 },
		sseRetry = { step = 0, nextAtMs = 0 },
		lastSyncAtMs = 0,
		unreadCount = nil,
		status = "starting",
	}

	local lastPublished = {}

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

	local function publishUiState()
		if not h.state or not h.state.set then
			return
		end
		setPublished("status", runtime.status)
		setPublished("account", cfg.account)
		if runtime.unreadCount ~= nil then
			setPublished("unread_count", runtime.unreadCount)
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
		runtime.syncPhase = "idle"
		runtime.syncPending = false
		runtime.followUpCount = 0
	end

	local function stopStream()
		runtime.activeStreamId = 0
		if runtime.stream ~= nil then
			local s = runtime.stream
			runtime.stream = nil
			if type(s.stop) == "function" then
				s.stop()
			end
		end
	end

	local function invalidateAuth()
		stopStream()
		bumpOpEpoch()
		runtime.token = nil
		runtime.session = nil
		resetRetry(runtime.sseRetry)
	end

	local ensureReadyAndSync
	local startSync
	local openEventStream

	local function finishSyncFailure(reason)
		runtime.syncPhase = "idle"
		runtime.syncPending = false
		runtime.followUpCount = 0
		scheduleSyncRetry(reason or "sync failed")
	end

	local function finishSyncSuccess(hasMoreChanges, stateAdvanced)
		runtime.syncPhase = "idle"
		runtime.lastSyncAtMs = h.nowMs()
		resetRetry(runtime.syncRetry)
		setStatus("connected")

		if not runtime.suspended and runtime.stream == nil and runtime.sseRetry.nextAtMs == 0 then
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
		startSync("follow-up")
	end

	local function requestJson(req, onDone)
		local epoch = runtime.opEpoch
		local accepted = h.http(req, function(res)
			if epoch ~= runtime.opEpoch or runtime.suspended then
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

	local function sendNotificationsSequentially(accountIdSnapshot, items, onDone)
		local queue = buildNotificationQueue(items, cfg.maxNotificationsPerSync, cfg.account)
		if #queue == 0 then
			onDone(true, 0)
			return
		end

		local epoch = runtime.opEpoch
		local index = 1
		local deliveredCount = 0
		local allSucceeded = true

		local function sendNext()
			if epoch ~= runtime.opEpoch or runtime.suspended then
				return
			end
			if index > #queue then
				onDone(allSucceeded, deliveredCount)
				return
			end
			local item = queue[index]
			index = index + 1

			local argv = {
				"notify-send",
				"--app-name=Fastmail",
				"--icon=mail-unread",
				"--urgency=normal",
				"--category=email.arrived",
				"--",
				item.summary,
				item.body,
			}

			local accepted = h.runAsync(argv, function(res)
				local currentAcct = stateStore.getAccountId()
				local sameAccount = currentAcct == nil or currentAcct == accountIdSnapshot
				local succeeded = type(res) == "table" and res.exitCode == 0 and not res.timedOut

				if succeeded and sameAccount then
					for _, id in ipairs(item.ids) do
						stateStore.rememberNotified(id)
						deliveredCount = deliveredCount + 1
					end
				elseif not succeeded then
					allSucceeded = false
					log(
						"notify-send failed (exitCode="
							.. tostring(res and res.exitCode)
							.. ", timedOut="
							.. tostring(res and res.timedOut)
							.. ")"
					)
				end

				-- Persist an already-displayed toast before dropping a superseded callback so
				-- resuming or switching config never repeats it for the same account.
				if epoch ~= runtime.opEpoch or runtime.suspended then
					if succeeded and sameAccount then
						stateStore.save()
					end
					return
				end

				sendNext()
			end)

			if not accepted then
				allSucceeded = false
				log("notify-send could not be started")
				onDone(false, deliveredCount)
			end
		end

		sendNext()
	end

	local function deliverAndCommit(accountIdSnapshot, toNotify, newState, hasMore, failReason)
		local epoch = runtime.opEpoch
		local prevState = stateStore.getEmailState()
		sendNotificationsSequentially(accountIdSnapshot, toNotify, function(allDelivered, deliveredCount)
			if epoch ~= runtime.opEpoch or runtime.suspended then
				return
			end
			if allDelivered then
				local stateAdvanced = newState ~= prevState
				if stateAdvanced or deliveredCount > 0 then
					stateStore.setEmailState(newState)
					stateStore.save()
				end
				finishSyncSuccess(hasMore, stateAdvanced)
			else
				if deliveredCount > 0 then
					stateStore.save()
				end
				finishSyncFailure(failReason)
			end
		end)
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

			stateStore.setMailbox(accountId, inboxId)
			if stateStore.getEmailState() ~= nil then
				stateStore.save()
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
						properties = { "id" },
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
				if type(qData) == "table" and type(qData.ids) == "table" then
					for _, id in ipairs(qData.ids) do
						stateStore.rememberNotified(id)
					end
				end
				stateStore.setEmailState(gData.state)
				stateStore.save()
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
			local toNotify = filterNotifiableEmails(gData.list, inboxId, stateStore.getNotifiedSet())
			deliverAndCommit(accountId, toNotify, gData.state, false, "fallback notification delivery failed")
		end)
	end

	startSync = function(reason)
		if runtime.suspended then
			return
		end
		if runtime.syncPhase ~= "idle" then
			runtime.syncPending = true
			return
		end
		if runtime.token == nil or runtime.session == nil then
			ensureReadyAndSync(reason)
			return
		end

		runtime.syncPhase = "syncing"
		runtime.syncPending = false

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
			unreadEmailQueryCall(accountId, inboxId, 1, false, "u"),
		}, function(ok, responses, err)
			if not ok then
				finishSyncFailure("changes (" .. tostring(reason) .. "): " .. tostring(err))
				return
			end

			local cName, cData = findMethodResponse(responses, "c")
			local uName, uData = findMethodResponse(responses, "u")
			if uName == "Email/query" and type(uData) == "table" and type(uData.total) == "number" then
				runtime.unreadCount = uData.total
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

			local toNotify = filterNotifiableEmails(gData.list, inboxId, stateStore.getNotifiedSet())
			deliverAndCommit(
				accountId,
				toNotify,
				cData.newState,
				cData.hasMoreChanges == true,
				"notification delivery failed"
			)
		end)
	end

	openEventStream = function()
		if runtime.suspended or runtime.stream ~= nil or runtime.token == nil or runtime.session == nil then
			return
		end
		local url = expandEventSourceUrl(runtime.session.eventSourceUrl, 300)
		if url == nil then
			return
		end

		runtime.streamSeq = runtime.streamSeq + 1
		local streamId = runtime.streamSeq
		runtime.activeStreamId = streamId
		local sseEvent = ""
		local sseData = {}
		local closed = false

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
			if closed or streamId ~= runtime.activeStreamId or runtime.suspended or type(rawLine) ~= "string" then
				return
			end
			local line = string.gsub(rawLine, "\r$", "")
			if line == "" then
				if #sseData == 0 then
					sseEvent = ""
					return
				end
				local eventType = sseEvent
				local rawData = table.concat(sseData, "\n")
				sseEvent = ""
				sseData = {}
				noteHealthyTraffic()
				local accountId = runtime.session and runtime.session.accountId
				local nextEmailState = parseSseStateChange(eventType, rawData, accountId, h.json.decode)
				if nextEmailState ~= nil and nextEmailState ~= stateStore.getEmailState() then
					startSync("sse")
				end
			elseif string.sub(line, 1, 1) == ":" then
				noteHealthyTraffic()
			elseif string.sub(line, 1, 6) == "event:" then
				sseEvent = trim(string.sub(line, 7))
				noteHealthyTraffic()
			elseif string.sub(line, 1, 5) == "data:" then
				local payload = string.sub(line, 6)
				if string.sub(payload, 1, 1) == " " then
					payload = string.sub(payload, 2)
				end
				table.insert(sseData, payload)
			end
		end, function(result)
			if closed or streamId ~= runtime.activeStreamId then
				return
			end
			closed = true
			runtime.activeStreamId = 0
			runtime.stream = nil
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

		if handle == nil then
			closed = true
			if streamId == runtime.activeStreamId then
				runtime.activeStreamId = 0
			end
			scheduleSseRetry("httpStream refused")
		elseif not closed and streamId == runtime.activeStreamId then
			runtime.stream = handle
		end
	end

	local function fetchSession(reason)
		if runtime.syncPhase ~= "idle" or runtime.token == nil then
			return
		end
		runtime.syncPhase = "fetching-session"
		requestJson({
			url = cfg.sessionUrl,
			method = "GET",
			headers = {
				"Authorization: Bearer " .. runtime.token,
				"Accept: application/json",
			},
		}, function(ok, decoded, err)
			if not ok then
				finishSyncFailure("session fetch: " .. tostring(err))
				return
			end
			local parsed = parseSession(decoded)
			if parsed == nil then
				finishSyncFailure("invalid jmap session payload")
				return
			end
			runtime.session = parsed
			runtime.syncPhase = "idle"
			startSync(reason)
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

	ensureReadyAndSync = function(reason)
		if runtime.suspended then
			return
		end
		if runtime.syncPhase ~= "idle" then
			runtime.syncPending = true
			return
		end
		if runtime.token == nil then
			local token = loadToken()
			if token == nil then
				scheduleSyncRetry("token file unavailable")
				return
			end
			runtime.token = token
		end
		if runtime.session == nil then
			fetchSession(reason)
			return
		end
		startSync(reason)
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
					ensureReadyAndSync("manual")
				end
			end)
		end
		ensureReadyAndSync("startup")
	end

	function controller.update()
		if runtime.suspended then
			return
		end
		local now = h.nowMs()
		if runtime.syncRetry.nextAtMs > 0 then
			if now >= runtime.syncRetry.nextAtMs then
				runtime.syncRetry.nextAtMs = 0
				ensureReadyAndSync("retry")
			end
			return
		end
		if runtime.token ~= nil and runtime.session ~= nil then
			if runtime.stream == nil and (runtime.sseRetry.nextAtMs == 0 or now >= runtime.sseRetry.nextAtMs) then
				runtime.sseRetry.nextAtMs = 0
				openEventStream()
			end
			if runtime.lastSyncAtMs > 0 and (now - runtime.lastSyncAtMs) >= cfg.pollFallbackMs then
				startSync("poll-fallback")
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
		ensureReadyAndSync("resume")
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
		ensureReadyAndSync("config-changed")
	end

	function controller.onIpc(event)
		if event == "sync" or event == "refresh" then
			resetRetry(runtime.syncRetry)
			ensureReadyAndSync("ipc")
		end
	end

	function controller.onExit()
		stopStream()
	end

	return controller
end

return M
