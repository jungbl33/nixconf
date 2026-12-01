--!nonstrict

local M = {}

local JMAP_CORE = "urn:ietf:params:jmap:core"
local JMAP_MAIL = "urn:ietf:params:jmap:mail"
local STATE_VERSION = 1
local MAX_NOTIFIED_IDS = 500
local BACKOFF_SECONDS = { 2, 5, 15, 30, 60 }

local function trim(s)
	if type(s) ~= "string" then
		return ""
	end
	if noctalia and noctalia.string and noctalia.string.trim then
		return noctalia.string.trim(s)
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

local function truncate(s, maxLen)
	if #s <= maxLen then
		return s
	end
	return string.sub(s, 1, maxLen - 3) .. "..."
end

function M.expandEventSourceUrl(templateUrl, pingSeconds)
	if type(templateUrl) ~= "string" or templateUrl == "" then
		return nil
	end
	local ping = tostring(pingSeconds or 300)
	local expanded = templateUrl
	expanded = string.gsub(expanded, "{types}", "Email")
	expanded = string.gsub(expanded, "{closeafter}", "no")
	expanded = string.gsub(expanded, "{ping}", ping)
	expanded = string.gsub(
		expanded,
		"{%?types,closeafter,ping}",
		"?types=Email&closeafter=no&ping=" .. ping
	)
	return expanded
end

function M.formatSender(email)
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

function M.formatNotification(email)
	local sender = M.formatSender(email)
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

function M.filterNotifiableEmails(emails, inboxId, notifiedSet)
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

function M.createService(host)
	local h = host or noctalia

	local cfg = {
		account = "me@jungbl33.com",
		sessionUrl = "https://api.fastmail.com/jmap/session",
		secretService = "fastmail",
		secretScope = "mail-notify",
		secretAccount = "me@jungbl33.com",
		pollFallbackMs = 300000,
		maxNotificationsPerSync = 25,
	}

	local persisted = {
		version = STATE_VERSION,
		accountId = nil,
		inboxId = nil,
		emailState = nil,
		notifiedIds = {},
	}
	local notifiedSet = {}

	local runtime = {
		token = nil,
		tokenFetchInFlight = false,
		session = nil,
		sessionFetchInFlight = false,
		syncInFlight = false,
		syncPending = false,
		suspended = false,
		stream = nil,
		sseEvent = "",
		sseData = {},
		backoffStep = 0,
		nextRetryAtMs = 0,
		lastSyncAtMs = 0,
		unreadCount = nil,
		status = "starting",
		lastSyncRequestToken = nil,
	}

	local function nowMs()
		return h.nowMs()
	end

	local function log(msg)
		h.log("[fastmail-jmap] " .. msg)
	end

	local function publishUiState()
		if not h.state or not h.state.set then
			return
		end
		h.state.set("status", runtime.status)
		h.state.set("account", cfg.account)
		if runtime.unreadCount ~= nil then
			h.state.set("unread_count", runtime.unreadCount)
		end
		if runtime.lastSyncAtMs > 0 then
			h.state.set("last_sync_ms", runtime.lastSyncAtMs)
		end
	end

	local function setStatus(status)
		runtime.status = status
		publishUiState()
	end

	local function rebuildNotifiedSet()
		notifiedSet = {}
		for _, id in ipairs(persisted.notifiedIds) do
			if type(id) == "string" and id ~= "" then
				notifiedSet[id] = true
			end
		end
	end

	local function rememberNotifiedId(id)
		if type(id) ~= "string" or id == "" or notifiedSet[id] then
			return
		end
		notifiedSet[id] = true
		table.insert(persisted.notifiedIds, id)
		while #persisted.notifiedIds > MAX_NOTIFIED_IDS do
			local evicted = table.remove(persisted.notifiedIds, 1)
			if evicted ~= nil then
				notifiedSet[evicted] = nil
			end
		end
	end

	local function stateFilePath()
		local dir = h.pluginDataDir()
		if type(dir) ~= "string" or dir == "" then
			return nil
		end
		return dir .. "/state.json"
	end

	local function loadPersistedState()
		local path = stateFilePath()
		if path == nil or not h.fileExists(path) then
			return
		end
		local raw = h.readFile(path)
		if type(raw) ~= "string" or raw == "" then
			return
		end
		local decoded = h.json.decode(raw)
		if type(decoded) ~= "table" then
			return
		end
		persisted.accountId = type(decoded.accountId) == "string" and decoded.accountId or nil
		persisted.inboxId = type(decoded.inboxId) == "string" and decoded.inboxId or nil
		persisted.emailState = type(decoded.emailState) == "string" and decoded.emailState or nil
		persisted.notifiedIds = {}
		if type(decoded.notifiedIds) == "table" then
			for _, id in ipairs(decoded.notifiedIds) do
				if type(id) == "string" and id ~= "" then
					table.insert(persisted.notifiedIds, id)
				end
			end
		end
		rebuildNotifiedSet()
	end

	local function savePersistedState()
		local path = stateFilePath()
		if path == nil then
			return false
		end
		local payload = {
			version = STATE_VERSION,
			accountId = persisted.accountId,
			inboxId = persisted.inboxId,
			emailState = persisted.emailState,
		}
		if #persisted.notifiedIds > 0 then
			payload.notifiedIds = persisted.notifiedIds
		end
		local encoded, err = h.json.encode(payload)
		if encoded == nil then
			log("failed to encode state: " .. tostring(err))
			return false
		end
		local tmpPath = path .. ".tmp"
		local ok, writeErr = h.writeFile(tmpPath, encoded)
		if not ok then
			log("failed to write temp state: " .. tostring(writeErr))
			return false
		end
		local renamed, renameErr = h.renameFile(tmpPath, path)
		if not renamed then
			log("failed to atomically replace state: " .. tostring(renameErr))
			return false
		end
		return true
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
		cfg.account = strCfg("account", cfg.account)
		cfg.sessionUrl = strCfg("session_url", cfg.sessionUrl)
		cfg.secretService = strCfg("secret_service", cfg.secretService)
		cfg.secretScope = strCfg("secret_scope", cfg.secretScope)
		cfg.secretAccount = strCfg("secret_account", cfg.secretAccount)
		cfg.pollFallbackMs = intCfg("poll_fallback_seconds", 300, 30, 3600) * 1000
		cfg.maxNotificationsPerSync = intCfg("max_notifications_per_sync", 25, 1, 100)
	end

	local function scheduleRetry(reason)
		runtime.backoffStep = math.min(runtime.backoffStep + 1, #BACKOFF_SECONDS)
		local delaySec = BACKOFF_SECONDS[runtime.backoffStep]
		runtime.nextRetryAtMs = nowMs() + delaySec * 1000
		setStatus("retrying")
		log("retry scheduled in " .. tostring(delaySec) .. "s (" .. reason .. ")")
	end

	local function resetBackoff()
		runtime.backoffStep = 0
		runtime.nextRetryAtMs = 0
	end

	local function stopStream()
		if runtime.stream ~= nil then
			local s = runtime.stream
			runtime.stream = nil
			runtime.sseEvent = ""
			runtime.sseData = {}
			if type(s.stop) == "function" then
				s.stop()
			end
		end
	end

	local function invalidateAuth()
		stopStream()
		runtime.token = nil
		runtime.session = nil
	end

	local function authHeaders(extraJson)
		local headers = {
			"Authorization: Bearer " .. runtime.token,
			"Accept: application/json",
		}
		if extraJson then
			table.insert(headers, "Content-Type: application/json")
		end
		return headers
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

	local ensureReadyAndSync
	local startSync
	local openEventStream

	local function sendNotificationsSequentially(items, onDone)
		local total = #items
		if total == 0 then
			onDone(true, 0)
			return
		end

		local queue = {}
		local maxPerSync = cfg.maxNotificationsPerSync
		if total <= maxPerSync then
			for _, email in ipairs(items) do
				local summary, body = M.formatNotification(email)
				table.insert(queue, {
					summary = summary,
					body = body,
					ids = { email.id },
				})
			end
		else
			local individualCount = math.max(1, maxPerSync - 1)
			for i = 1, individualCount do
				local email = items[i]
				local summary, body = M.formatNotification(email)
				table.insert(queue, {
					summary = summary,
					body = body,
					ids = { email.id },
				})
			end
			local remainderIds = {}
			for i = individualCount + 1, total do
				table.insert(remainderIds, items[i].id)
			end
			table.insert(queue, {
				summary = "Fastmail (" .. cfg.account .. ")",
				body = tostring(#remainderIds) .. " more unread emails in Inbox",
				ids = remainderIds,
			})
		end

		local index = 1
		local deliveredCount = 0
		local allSucceeded = true

		local function sendNext()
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
				if type(res) == "table" and res.exitCode == 0 and not res.timedOut then
					for _, id in ipairs(item.ids) do
						rememberNotifiedId(id)
						deliveredCount = deliveredCount + 1
					end
				else
					allSucceeded = false
					log(
						"notify-send failed (exitCode="
							.. tostring(res and res.exitCode)
							.. ", timedOut="
							.. tostring(res and res.timedOut)
							.. ")"
					)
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

	local function finishSync(ok, retryReason, followUpMoreChanges)
		runtime.syncInFlight = false
		if ok then
			runtime.lastSyncAtMs = nowMs()
			resetBackoff()
			setStatus("connected")
			if not runtime.suspended and runtime.stream == nil then
				openEventStream()
			end
			if followUpMoreChanges or runtime.syncPending then
				runtime.syncPending = false
				if not runtime.suspended then
					startSync("follow-up")
				end
			end
		else
			runtime.syncPending = false
			scheduleRetry(retryReason or "sync failed")
		end
	end

	local function postJmap(methodCalls, onResult)
		local body, err = h.json.encode({
			using = { JMAP_CORE, JMAP_MAIL },
			methodCalls = methodCalls,
		})
		if body == nil then
			onResult(false, 0, nil, "encode error: " .. tostring(err))
			return
		end
		local accepted = h.http({
			url = runtime.session.apiUrl,
			method = "POST",
			headers = authHeaders(true),
			body = body,
		}, function(res)
			if type(res) ~= "table" or not res.ok then
				onResult(false, (res and res.status) or 0, nil, "network error")
				return
			end
			if res.status == 401 or res.status == 403 then
				invalidateAuth()
				onResult(false, res.status, nil, "auth rejected (" .. tostring(res.status) .. ")")
				return
			end
			if res.status < 200 or res.status >= 300 then
				onResult(false, res.status, nil, "http status " .. tostring(res.status))
				return
			end
			local decoded, decErr = h.json.decode(res.body)
			if type(decoded) ~= "table" or type(decoded.methodResponses) ~= "table" then
				onResult(false, res.status, nil, "invalid jmap json: " .. tostring(decErr))
				return
			end
			onResult(true, res.status, decoded.methodResponses, nil)
		end)
		if not accepted then
			onResult(false, 0, nil, "http queue busy")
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
		}, function(ok, _status, responses, err)
			if not ok then
				finishSync(false, "mailbox lookup: " .. tostring(err), false)
				return
			end
			local mbName, mbData = findMethodResponse(responses, "mb")
			if mbName ~= "Mailbox/get" or type(mbData) ~= "table" or type(mbData.list) ~= "table" then
				finishSync(false, "unexpected Mailbox/get response", false)
				return
			end
			local inboxId = nil
			for _, mb in ipairs(mbData.list) do
				if type(mb) == "table" and mb.role == "inbox" and type(mb.id) == "string" then
					inboxId = mb.id
					break
				end
			end
			if inboxId == nil then
				for _, mb in ipairs(mbData.list) do
					if
						type(mb) == "table"
						and type(mb.name) == "string"
						and string.lower(mb.name) == "inbox"
						and type(mb.id) == "string"
					then
						inboxId = mb.id
						break
					end
				end
			end
			if inboxId == nil then
				finishSync(false, "inbox mailbox not found", false)
				return
			end

			persisted.accountId = accountId
			persisted.inboxId = inboxId

			if persisted.emailState ~= nil then
				savePersistedState()
				finishSync(true, nil, true)
				return
			end

			postJmap({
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
						limit = 50,
						calculateTotal = true,
					},
					"q",
				},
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
			}, function(ok2, _status2, responses2, err2)
				if not ok2 then
					finishSync(false, "bootstrap query: " .. tostring(err2), false)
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
					finishSync(false, "invalid bootstrap Email/get response", false)
					return
				end
				if type(qData) == "table" then
					if type(qData.total) == "number" then
						runtime.unreadCount = qData.total
					elseif type(qData.ids) == "table" then
						runtime.unreadCount = #qData.ids
					end
					if type(qData.ids) == "table" then
						for _, id in ipairs(qData.ids) do
							rememberNotifiedId(id)
						end
					end
				end
				persisted.emailState = gData.state
				savePersistedState()
				log("bootstrapped state=" .. persisted.emailState .. " unread=" .. tostring(runtime.unreadCount))
				finishSync(true, nil, false)
			end)
		end)
	end

	local function runFallbackFullSync()
		local accountId = runtime.session.accountId
		local inboxId = persisted.inboxId
		log("running Email/query fallback (cannotCalculateChanges)")
		postJmap({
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
					limit = 50,
					calculateTotal = true,
				},
				"q",
			},
			{
				"Email/get",
				{
					accountId = accountId,
					["#ids"] = {
						resultOf = "q",
						name = "Email/query",
						path = "/ids",
					},
					properties = { "id", "subject", "from", "preview", "receivedAt", "mailboxIds", "keywords" },
				},
				"g",
			},
		}, function(ok, _status, responses, err)
			if not ok then
				finishSync(false, "fallback query: " .. tostring(err), false)
				return
			end
			local qName, qData = findMethodResponse(responses, "q")
			local gName, gData = findMethodResponse(responses, "g")
			if
				qName ~= "Email/query"
				or gName ~= "Email/get"
				or type(gData) ~= "table"
				or type(gData.state) ~= "string"
			then
				finishSync(false, "invalid fallback response", false)
				return
			end
			if type(qData) == "table" and type(qData.total) == "number" then
				runtime.unreadCount = qData.total
			end
			local newState = gData.state
			local toNotify = M.filterNotifiableEmails(gData.list, inboxId, notifiedSet)
			sendNotificationsSequentially(toNotify, function(allDelivered, deliveredCount)
				if allDelivered then
					persisted.emailState = newState
					savePersistedState()
					finishSync(true, nil, false)
				else
					if deliveredCount > 0 then
						savePersistedState()
					end
					finishSync(false, "fallback notification delivery failed", false)
				end
			end)
		end)
	end

	startSync = function(reason)
		if runtime.suspended then
			return
		end
		if runtime.syncInFlight then
			runtime.syncPending = true
			return
		end
		if runtime.token == nil or runtime.session == nil then
			ensureReadyAndSync(reason)
			return
		end

		runtime.syncInFlight = true
		runtime.syncPending = false

		if persisted.accountId ~= nil and persisted.accountId ~= runtime.session.accountId then
			persisted.accountId = runtime.session.accountId
			persisted.inboxId = nil
			persisted.emailState = nil
			persisted.notifiedIds = {}
			rebuildNotifiedSet()
		end

		if persisted.inboxId == nil or persisted.emailState == nil then
			runBootstrap()
			return
		end

		local accountId = runtime.session.accountId
		local inboxId = persisted.inboxId
		postJmap({
			{
				"Email/changes",
				{
					accountId = accountId,
					sinceState = persisted.emailState,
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
					properties = { "id", "subject", "from", "preview", "receivedAt", "mailboxIds", "keywords" },
				},
				"g",
			},
			{
				"Email/query",
				{
					accountId = accountId,
					filter = {
						inMailbox = inboxId,
						notKeyword = "$seen",
					},
					limit = 1,
					calculateTotal = true,
				},
				"u",
			},
		}, function(ok, _status, responses, err)
			if not ok then
				finishSync(false, "changes (" .. tostring(reason) .. "): " .. tostring(err), false)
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
				finishSync(false, "unexpected Email/changes response: " .. tostring(cName), false)
				return
			end

			local newState = cData.newState
			local hasMore = cData.hasMoreChanges == true
			local gName, gData = findMethodResponse(responses, "g")
			local list = (gName == "Email/get" and type(gData) == "table" and gData.list) or {}
			local toNotify = M.filterNotifiableEmails(list, inboxId, notifiedSet)

			sendNotificationsSequentially(toNotify, function(allDelivered, deliveredCount)
				if allDelivered then
					if newState ~= persisted.emailState or deliveredCount > 0 then
						persisted.emailState = newState
						savePersistedState()
					end
					finishSync(true, nil, hasMore)
				else
					if deliveredCount > 0 then
						savePersistedState()
					end
					finishSync(false, "notification delivery failed", false)
				end
			end)
		end)
	end

	local function dispatchSseEvent()
		if #runtime.sseData == 0 then
			runtime.sseEvent = ""
			return
		end
		local eventType = runtime.sseEvent
		local rawData = table.concat(runtime.sseData, "\n")
		runtime.sseEvent = ""
		runtime.sseData = {}

		if eventType == "ping" then
			return
		end
		if eventType ~= "" and eventType ~= "state" and eventType ~= "message" then
			return
		end

		local decoded = h.json.decode(rawData)
		if type(decoded) ~= "table" or type(decoded.changed) ~= "table" then
			return
		end
		local accountId = runtime.session and runtime.session.accountId
		if type(accountId) ~= "string" then
			return
		end
		local acctChanges = decoded.changed[accountId]
		if type(acctChanges) == "table" and type(acctChanges.Email) == "string" then
			if acctChanges.Email ~= persisted.emailState then
				startSync("sse")
			end
		end
	end

	openEventStream = function()
		if runtime.suspended or runtime.stream ~= nil or runtime.token == nil or runtime.session == nil then
			return
		end
		local url = M.expandEventSourceUrl(runtime.session.eventSourceUrl, 300)
		if url == nil then
			return
		end
		runtime.sseEvent = ""
		runtime.sseData = {}
		local handle = h.httpStream({
			url = url,
			headers = {
				"Accept: text/event-stream",
				"Authorization: Bearer " .. runtime.token,
			},
		}, function(line)
			if type(line) ~= "string" then
				return
			end
			if line == "" then
				dispatchSseEvent()
			elseif string.sub(line, 1, 1) == ":" then
				return
			elseif string.sub(line, 1, 6) == "event:" then
				runtime.sseEvent = trim(string.sub(line, 7))
			elseif string.sub(line, 1, 5) == "data:" then
				local payload = string.sub(line, 6)
				if string.sub(payload, 1, 1) == " " then
					payload = string.sub(payload, 2)
				end
				table.insert(runtime.sseData, payload)
			end
		end, function(result)
			runtime.stream = nil
			runtime.sseEvent = ""
			runtime.sseData = {}
			if runtime.suspended then
				return
			end
			local status = (type(result) == "table" and result.status) or 0
			if status == 401 or status == 403 then
				invalidateAuth()
			end
			scheduleRetry("sse closed (status=" .. tostring(status) .. ")")
		end)

		if handle ~= nil then
			runtime.stream = handle
		else
			scheduleRetry("httpStream refused")
		end
	end

	local function fetchSession(reason)
		if runtime.sessionFetchInFlight or runtime.token == nil then
			return
		end
		runtime.sessionFetchInFlight = true
		local accepted = h.http({
			url = cfg.sessionUrl,
			method = "GET",
			headers = authHeaders(false),
		}, function(res)
			runtime.sessionFetchInFlight = false
			if runtime.suspended then
				return
			end
			if type(res) ~= "table" or not res.ok then
				scheduleRetry("session fetch network error")
				return
			end
			if res.status == 401 or res.status == 403 then
				invalidateAuth()
				scheduleRetry("session auth rejected (" .. tostring(res.status) .. ")")
				return
			end
			if res.status < 200 or res.status >= 300 then
				scheduleRetry("session http status " .. tostring(res.status))
				return
			end
			local decoded = h.json.decode(res.body)
			local primaryAccounts = type(decoded) == "table" and decoded.primaryAccounts
			local accountId = type(primaryAccounts) == "table" and primaryAccounts[JMAP_MAIL]
			if
				type(decoded) ~= "table"
				or type(decoded.apiUrl) ~= "string"
				or type(decoded.eventSourceUrl) ~= "string"
				or type(accountId) ~= "string"
			then
				scheduleRetry("invalid jmap session payload")
				return
			end
			runtime.session = {
				apiUrl = decoded.apiUrl,
				eventSourceUrl = decoded.eventSourceUrl,
				accountId = accountId,
			}
			startSync(reason)
		end)
		if not accepted then
			runtime.sessionFetchInFlight = false
			scheduleRetry("session http queue busy")
		end
	end

	local function fetchToken(reason)
		if runtime.tokenFetchInFlight then
			return
		end
		runtime.tokenFetchInFlight = true
		local accepted = h.runAsync({
			"secret-tool",
			"lookup",
			"service",
			cfg.secretService,
			"scope",
			cfg.secretScope,
			"account",
			cfg.secretAccount,
		}, function(res)
			runtime.tokenFetchInFlight = false
			if runtime.suspended then
				return
			end
			local token = (type(res) == "table" and res.exitCode == 0 and not res.timedOut)
					and trim(res.stdout or "")
				or ""
			if token == "" then
				setStatus("waiting-token")
				scheduleRetry("keyring token unavailable")
				return
			end
			runtime.token = token
			fetchSession(reason)
		end)
		if not accepted then
			runtime.tokenFetchInFlight = false
			scheduleRetry("secret-tool launch failed")
		end
	end

	ensureReadyAndSync = function(reason)
		if runtime.suspended then
			return
		end
		if runtime.token == nil then
			fetchToken(reason)
			return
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
		loadPersistedState()
		publishUiState()
		if h.setUpdateInterval then
			h.setUpdateInterval(5000)
		end
		if h.state and h.state.watch then
			h.state.watch("sync_requested_at", function(val)
				if val ~= nil and val ~= runtime.lastSyncRequestToken then
					runtime.lastSyncRequestToken = val
					resetBackoff()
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
		local now = nowMs()
		if runtime.nextRetryAtMs > 0 and now >= runtime.nextRetryAtMs then
			runtime.nextRetryAtMs = 0
			ensureReadyAndSync("retry")
			return
		end
		if runtime.token ~= nil and runtime.session ~= nil then
			if runtime.stream == nil and runtime.nextRetryAtMs == 0 then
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
		setStatus("suspended")
	end

	function controller.onResume()
		runtime.suspended = false
		stopStream()
		resetBackoff()
		runtime.syncInFlight = false
		runtime.syncPending = false
		setStatus("resuming")
		ensureReadyAndSync("resume")
	end

	function controller.onConfigChanged()
		local prevSecret = cfg.secretService .. "|" .. cfg.secretScope .. "|" .. cfg.secretAccount .. "|" .. cfg.sessionUrl
		readConfig()
		local nextSecret = cfg.secretService .. "|" .. cfg.secretScope .. "|" .. cfg.secretAccount .. "|" .. cfg.sessionUrl
		if prevSecret ~= nextSecret then
			invalidateAuth()
		end
		resetBackoff()
		ensureReadyAndSync("config-changed")
	end

	function controller.onIpc(event)
		if event == "sync" or event == "refresh" then
			resetBackoff()
			ensureReadyAndSync("ipc")
		end
	end

	function controller.onExit()
		stopStream()
	end

	return controller
end

return M
