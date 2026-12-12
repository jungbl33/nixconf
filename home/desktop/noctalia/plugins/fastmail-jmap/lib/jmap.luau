--!nonstrict

local M = {}

local STATE_VERSION = 1
local MAX_NOTIFIED_IDS = 500
local MAX_BODY_CACHE = 12
local MAX_FOLLOW_UP_SYNCS = 10
local BACKOFF_SECONDS = { 2, 5, 15, 30, 60 }

local DEFAULT_SESSION_URL = "https://api.fastmail.com/jmap/session"
local DEFAULT_TOKEN_FILE = "/run/agenix/fastmail-jmap-notify"
local DEFAULT_POLL_FALLBACK_MS = 300000
local DEFAULT_MAX_NOTIFICATIONS_PER_SYNC = 25

local function createStateStore(host, log, protocol)
	local state = {
		accountId = nil,
		inboxId = nil,
		emailState = nil,
		notifiedIds = {},
		notifiedSet = {},
	}
	local dirty = false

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
			return true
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
			return false
		end
		local tmpPath = path .. ".tmp"
		local ok, writeErr = host.writeFile(tmpPath, encoded)
		if not ok then
			log("failed to write temp state: " .. tostring(writeErr))
			return false
		end
		local renamed, renameErr = host.renameFile(tmpPath, path)
		if not renamed then
			log("failed to atomically replace state: " .. tostring(renameErr))
			return false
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
		state.accountId = protocol.nonEmptyString(decoded.accountId)
		state.inboxId = protocol.nonEmptyString(decoded.inboxId)
		state.emailState = protocol.nonEmptyString(decoded.emailState)
		state.notifiedIds = {}
		state.notifiedSet = {}
		dirty = false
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
			dirty = false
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

	function store.filterUnnotified(emails, inboxId)
		return protocol.filterNotifiableEmails(emails, inboxId, state.notifiedSet)
	end

	function store.recordDelivered(accountIdSnapshot, ids)
		if state.accountId ~= nil and state.accountId ~= accountIdSnapshot then
			return
		end
		for _, id in ipairs(ids) do
			if rememberNotified(id) then
				dirty = true
			end
		end
	end

	function store.commitSyncState(newEmailState)
		local stateAdvanced = newEmailState ~= nil and newEmailState ~= state.emailState
		if stateAdvanced then
			state.emailState = newEmailState
			dirty = true
		end
		if dirty and save() then
			dirty = false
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
		dirty = true
		if save() then
			dirty = false
		end
	end

	return store
end

local function createBodyReader(host, protocol, ensureSession, postJmap, getAccountId, isSuspended)
	local cache = {}
	local cacheOrder = {}
	local reqSeq = 0
	local inFlightId = nil

	local function publishBody(payload)
		if host.state and host.state.set then
			host.state.set("email_body", payload)
		end
	end

	local function publishBodyError(emailId, errMsg)
		publishBody({
			id = emailId,
			status = "error",
			error = tostring(errMsg),
		})
	end

	local function cacheBody(emailId, entry)
		if cache[emailId] == nil then
			table.insert(cacheOrder, emailId)
		end
		cache[emailId] = entry
		while #cacheOrder > MAX_BODY_CACHE do
			local evicted = table.remove(cacheOrder, 1)
			if evicted ~= nil then
				cache[evicted] = nil
			end
		end
	end

	local reader = {}

	function reader.cancelPending(reason)
		reqSeq = reqSeq + 1
		if inFlightId ~= nil then
			local pendingId = inFlightId
			inFlightId = nil
			publishBodyError(pendingId, reason or "cancelled")
		end
	end

	function reader.reset(reason)
		cache = {}
		cacheOrder = {}
		reader.cancelPending(reason)
	end

	function reader.request(req)
		if type(req) ~= "table" or protocol.nonEmptyString(req.id) == nil then
			return
		end
		local emailId = req.id
		-- Incrementing reqSeq on every request invalidates older responses even if
		-- the user navigates A -> B -> A while A's earlier HTTP call is still in flight.
		reqSeq = reqSeq + 1
		local mySeq = reqSeq

		if isSuspended() then
			inFlightId = nil
			publishBodyError(emailId, "service suspended")
			return
		end

		if cache[emailId] ~= nil then
			inFlightId = nil
			publishBody(cache[emailId])
			return
		end

		inFlightId = emailId
		publishBody({ id = emailId, status = "loading" })

		local function isCurrent()
			return mySeq == reqSeq
		end

		ensureSession(function()
			if not isCurrent() then
				return
			end
			postJmap({
				protocol.emailBodyGetCall(getAccountId(), emailId, "body"),
			}, function(ok, responses, err)
				if not isCurrent() then
					return
				end
				inFlightId = nil
				if not ok then
					publishBodyError(emailId, err or "request failed")
					return
				end
				local entry, parseErr = protocol.parseEmailBodyResponse(responses, emailId, "body")
				if entry == nil then
					publishBodyError(emailId, parseErr)
					return
				end
				cacheBody(emailId, entry)
				publishBody(entry)
			end, isCurrent)
		end, function(err)
			if not isCurrent() then
				return
			end
			inFlightId = nil
			publishBodyError(emailId, err)
		end, isCurrent)
	end

	return reader
end

local function createSseStream(host, protocol, opts)
	local activeStream = nil
	local stream = {}

	function stream.isActive()
		return activeStream ~= nil
	end

	function stream.stop()
		local conn = activeStream
		if conn == nil then
			return
		end
		activeStream = nil
		if conn.handle ~= nil and type(conn.handle.stop) == "function" then
			conn.handle.stop()
		end
	end

	function stream.open()
		if not opts.canOpen() or activeStream ~= nil then
			return
		end
		local url = protocol.expandEventSourceUrl(opts.getEventSourceUrl(), 300)
		if url == nil then
			return
		end

		local conn = { handle = nil }
		activeStream = conn
		local feedSseLine = protocol.createSseFrameParser()

		local handle = host.httpStream({
			url = url,
			headers = {
				"Accept: text/event-stream",
				"Authorization: Bearer " .. opts.getToken(),
			},
		}, function(rawLine)
			if activeStream ~= conn then
				return
			end
			local frame, sawActivity = feedSseLine(rawLine)
			if sawActivity then
				opts.onHealthy()
			end
			if frame ~= nil then
				local nextEmailState = protocol.parseSseStateChange(
					frame.eventType,
					frame.rawData,
					opts.getAccountId(),
					host.json.decode
				)
				if nextEmailState ~= nil and nextEmailState ~= opts.getEmailState() then
					opts.onStateChange()
				end
			end
		end, function(result)
			if activeStream ~= conn then
				return
			end
			activeStream = nil
			if opts.isSuspended() then
				return
			end
			local status = (type(result) == "table" and result.status) or 0
			if status == 401 or status == 403 then
				opts.onAuthRejected(status)
			else
				opts.onClosed("sse closed (status=" .. tostring(status) .. ")")
			end
		end)

		if activeStream ~= conn then
			if handle ~= nil and type(handle.stop) == "function" then
				handle.stop()
			end
			return
		end
		if handle == nil then
			activeStream = nil
			opts.onClosed("httpStream refused")
		else
			conn.handle = handle
		end
	end

	return stream
end

function M.createService(host, protocol)
	assert(type(host) == "table", "host adapter is required")
	assert(type(protocol) == "table", "protocol module is required")
	local h = host

	local cfg = {
		account = protocol.DEFAULT_ACCOUNT,
		sessionUrl = DEFAULT_SESSION_URL,
		tokenFile = DEFAULT_TOKEN_FILE,
		openCommand = protocol.DEFAULT_OPEN_COMMAND,
		pollFallbackMs = DEFAULT_POLL_FALLBACK_MS,
		maxNotificationsPerSync = DEFAULT_MAX_NOTIFICATIONS_PER_SYNC,
	}

	local runtime = {
		token = nil,
		session = nil,
		-- phase: "active" | "suspended" | "resuming"
		phase = "active",
		-- syncState: "idle" | "running" | "running_with_pending"
		syncState = "idle",
		followUpCount = 0,
		opEpoch = 0,
		syncRetry = { step = 0, nextAtMs = 0 },
		sseRetry = { step = 0, nextAtMs = 0 },
		lastSyncAtMs = 0,
		unreadCount = nil,
		unreadEmails = {},
	}

	local lastPublished = {}
	local lastPublishedUnreadJson = nil

	local function log(msg)
		h.log("[fastmail-jmap] " .. msg)
	end

	local stateStore = createStateStore(h, log, protocol)

	local function computeStatus()
		if runtime.phase == "suspended" then
			return "suspended"
		end
		if runtime.syncRetry.step > 0 or runtime.sseRetry.step > 0 then
			return "retrying"
		end
		if runtime.phase == "resuming" then
			return "resuming"
		end
		if runtime.lastSyncAtMs > 0 and runtime.token ~= nil and runtime.session ~= nil then
			return "connected"
		end
		return "starting"
	end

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
		setPublished("status", computeStatus())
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

	local function readConfig()
		local function strCfg(key, fallback)
			local v = h.getConfig(key)
			if type(v) == "string" and protocol.trim(v) ~= "" then
				return protocol.trim(v)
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
		cfg.account = strCfg("account", protocol.DEFAULT_ACCOUNT)
		cfg.sessionUrl = strCfg("session_url", DEFAULT_SESSION_URL)
		cfg.tokenFile = strCfg("token_file", DEFAULT_TOKEN_FILE)
		cfg.openCommand = strCfg("open_command", protocol.DEFAULT_OPEN_COMMAND)
		cfg.pollFallbackMs = intCfg("poll_fallback_seconds", 300, 30, 3600) * 1000
		cfg.maxNotificationsPerSync = intCfg(
			"max_notifications_per_sync",
			DEFAULT_MAX_NOTIFICATIONS_PER_SYNC,
			1,
			100
		)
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
		if runtime.phase == "resuming" then
			runtime.phase = "active"
		end
		publishUiState()
		log("retry scheduled in " .. tostring(delaySec) .. "s (" .. reason .. ")")
	end

	local function scheduleSseRetry(reason)
		local delaySec = advanceBackoff(runtime.sseRetry)
		publishUiState()
		log("sse retry scheduled in " .. tostring(delaySec) .. "s (" .. reason .. ")")
	end

	local function bumpOpEpoch()
		runtime.opEpoch = runtime.opEpoch + 1
		runtime.syncState = "idle"
		runtime.followUpCount = 0
	end

	local sseStream
	local bodyReader
	local requestSync

	local function invalidateAuth(reason)
		if sseStream ~= nil then
			sseStream.stop()
		end
		bumpOpEpoch()
		if bodyReader ~= nil then
			bodyReader.reset(reason or "auth reset")
		end
		runtime.token = nil
		runtime.session = nil
		resetRetry(runtime.sseRetry)
	end

	local function handleAuthRejected(reason)
		invalidateAuth(reason)
		if runtime.phase ~= "suspended" then
			scheduleSyncRetry(reason)
		end
	end

	sseStream = createSseStream(h, protocol, {
		canOpen = function()
			return runtime.phase ~= "suspended" and runtime.token ~= nil and runtime.session ~= nil
		end,
		getEventSourceUrl = function()
			return runtime.session and runtime.session.eventSourceUrl
		end,
		getToken = function()
			return runtime.token
		end,
		getAccountId = function()
			return runtime.session and runtime.session.accountId
		end,
		getEmailState = function()
			return stateStore.getEmailState()
		end,
		isSuspended = function()
			return runtime.phase == "suspended"
		end,
		onHealthy = function()
			if runtime.sseRetry.step > 0 or runtime.sseRetry.nextAtMs > 0 then
				resetRetry(runtime.sseRetry)
				publishUiState()
			end
		end,
		onStateChange = function()
			requestSync("sse")
		end,
		onAuthRejected = function(status)
			handleAuthRejected("sse auth rejected (" .. tostring(status) .. ")")
		end,
		onClosed = function(reason)
			scheduleSseRetry(reason)
		end,
	})

	local function updateUnreadSnapshot(qData, emailList)
		local total = protocol.extractUnreadTotal(qData)
		if total ~= nil then
			runtime.unreadCount = total
		end
		if runtime.unreadCount == 0 then
			runtime.unreadEmails = {}
		elseif type(emailList) == "table" then
			runtime.unreadEmails = protocol.buildUnreadEmailList(qData and qData.ids, emailList, protocol.MAX_INBOX_ITEMS)
		end
	end

	local function finishSyncFailure(reason)
		runtime.syncState = "idle"
		runtime.followUpCount = 0
		scheduleSyncRetry(reason or "sync failed")
	end

	local function finishSyncSuccess(hasMoreChanges, stateAdvanced)
		local wantFollowUp = hasMoreChanges or runtime.syncState == "running_with_pending"
		runtime.syncState = "idle"
		if runtime.phase == "resuming" then
			runtime.phase = "active"
		end
		runtime.lastSyncAtMs = h.nowMs()
		resetRetry(runtime.syncRetry)
		publishUiState()

		local epochBeforeStream = runtime.opEpoch
		if runtime.phase ~= "suspended" and not sseStream.isActive() and runtime.sseRetry.nextAtMs == 0 then
			sseStream.open()
		end

		-- Abort follow-up if opening SSE synchronously rejected auth or suspended the service.
		if runtime.opEpoch ~= epochBeforeStream or runtime.phase == "suspended" then
			runtime.followUpCount = 0
			return
		end

		if not wantFollowUp then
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

	local function requestJson(req, onDone, isCurrent)
		local epoch = runtime.opEpoch
		local function checkCurrent()
			return epoch == runtime.opEpoch and (isCurrent == nil or isCurrent())
		end
		local accepted = h.http(req, function(res)
			if not checkCurrent() then
				return
			end
			if type(res) ~= "table" or not res.ok then
				onDone(false, nil, "network error")
				return
			end
			if res.status == 401 or res.status == 403 then
				-- Auth rejection handles invalidation, body error publishing, and retry scheduling once.
				handleAuthRejected("auth rejected (" .. tostring(res.status) .. ")")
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

	local function postJmap(methodCalls, onResult, isCurrent)
		if runtime.token == nil or runtime.session == nil then
			onResult(false, nil, "auth unavailable")
			return
		end
		local body, err = h.json.encode(protocol.buildJmapRequest(methodCalls))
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
		end, isCurrent)
	end

	local function deliverAndCommit(accountIdSnapshot, toNotify, newState, hasMore, failReason)
		local queue = protocol.buildNotificationQueue(toNotify, cfg.maxNotificationsPerSync, cfg.account)
		if #queue == 0 then
			local stateAdvanced = stateStore.commitSyncState(newState)
			finishSyncSuccess(hasMore, stateAdvanced)
			return
		end

		if type(h.notify) ~= "function" then
			log("noctalia.notify unavailable")
			finishSyncFailure(failReason)
			return
		end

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
				stateStore.recordDelivered(accountIdSnapshot, item.ids)
			else
				allDelivered = false
				log("noctalia.notify failed: " .. tostring(notifyErr))
			end
		end

		if allDelivered then
			local stateAdvanced = stateStore.commitSyncState(newState)
			finishSyncSuccess(hasMore, stateAdvanced)
		else
			stateStore.commitSyncState(nil)
			finishSyncFailure(failReason)
		end
	end

	local function runFallbackFullSync()
		local accountId = runtime.session.accountId
		local inboxId = stateStore.getInboxId()
		log("running Email/query fallback (cannotCalculateChanges)")
		postJmap(protocol.unreadEmailsFetchCalls(accountId, inboxId, 50, "q", "g"), function(ok, responses, err)
			if not ok then
				finishSyncFailure("fallback query: " .. tostring(err))
				return
			end
			local qData, gData, parseErr = protocol.parseUnreadEmailsResponse(responses, "q", "g", true)
			if parseErr ~= nil then
				finishSyncFailure("invalid fallback response")
				return
			end
			updateUnreadSnapshot(qData, gData.list)
			local toNotify = stateStore.filterUnnotified(gData.list, inboxId)
			deliverAndCommit(accountId, toNotify, gData.state, false, "fallback notification delivery failed")
		end)
	end

	local function runChangesSync(reason)
		local accountId = runtime.session.accountId
		local inboxId = stateStore.getInboxId()
		postJmap(protocol.emailChangesFetchCalls(accountId, inboxId, stateStore.getEmailState(), 100), function(ok, responses, err)
			if not ok then
				finishSyncFailure("changes (" .. tostring(reason) .. "): " .. tostring(err))
				return
			end

			local cName, cData = protocol.findMethodResponse(responses, "c")
			local uName, uData = protocol.findMethodResponse(responses, "u")
			local ugName, ugData = protocol.findMethodResponse(responses, "ug")
			if uName == "Email/query" and type(uData) == "table" then
				local unreadList = (ugName == "Email/get" and type(ugData) == "table") and ugData.list or nil
				updateUnreadSnapshot(uData, unreadList)
			end

			if cName == "error" and type(cData) == "table" and cData.type == "cannotCalculateChanges" then
				runFallbackFullSync()
				return
			end

			if cName ~= "Email/changes" or type(cData) ~= "table" or type(cData.newState) ~= "string" then
				finishSyncFailure("unexpected Email/changes response: " .. tostring(cName))
				return
			end

			local gName, gData = protocol.findMethodResponse(responses, "g")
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

	local function runBootstrap(reason)
		local accountId = runtime.session.accountId
		postJmap({ protocol.mailboxGetCall(accountId, "mb") }, function(ok, responses, err)
			if not ok then
				finishSyncFailure("mailbox lookup: " .. tostring(err))
				return
			end
			local mbName, mbData = protocol.findMethodResponse(responses, "mb")
			if mbName ~= "Mailbox/get" or type(mbData) ~= "table" or type(mbData.list) ~= "table" then
				finishSyncFailure("unexpected Mailbox/get response")
				return
			end
			local inboxId = protocol.findInboxId(mbData.list)
			if inboxId == nil then
				finishSyncFailure("inbox mailbox not found")
				return
			end

			if stateStore.getEmailState() ~= nil then
				stateStore.commitBootstrap(accountId, inboxId, stateStore.getEmailState(), nil)
				runChangesSync(reason)
				return
			end

			postJmap(protocol.unreadEmailsFetchCalls(accountId, inboxId, 50, "q", "g"), function(ok2, responses2, err2)
				if not ok2 then
					finishSyncFailure("bootstrap query: " .. tostring(err2))
					return
				end
				local qData, gData, parseErr = protocol.parseUnreadEmailsResponse(responses2, "q", "g", false)
				if parseErr ~= nil then
					finishSyncFailure("invalid bootstrap Email/get response")
					return
				end
				updateUnreadSnapshot(qData, gData.list)
				local initialIds = (type(qData) == "table" and type(qData.ids) == "table") and qData.ids or nil
				stateStore.commitBootstrap(accountId, inboxId, gData.state, initialIds)
				log("bootstrapped state=" .. gData.state .. " unread=" .. tostring(runtime.unreadCount))
				finishSyncSuccess(false, true)
			end)
		end)
	end

	local function runJmapSync(reason)
		local accountId = runtime.session.accountId
		stateStore.resetForAccount(accountId)

		if stateStore.needsBootstrap() then
			runBootstrap(reason)
			return
		end

		runChangesSync(reason)
	end

	local function loadToken()
		if type(cfg.tokenFile) ~= "string" or cfg.tokenFile == "" or not h.fileExists(cfg.tokenFile) then
			return nil
		end
		local raw = h.readFile(cfg.tokenFile)
		if type(raw) ~= "string" then
			return nil
		end
		return protocol.nonEmptyString(protocol.trim(raw))
	end

	local function fetchSession(onDone, isCurrent)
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
			local parsed = protocol.parseSession(decoded)
			if parsed == nil then
				onDone(false, "invalid jmap session payload")
				return
			end
			runtime.session = parsed
			onDone(true, nil)
		end, isCurrent)
	end

	local function ensureSession(onReady, onError, isCurrent)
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
		end, isCurrent)
	end

	bodyReader = createBodyReader(h, protocol, ensureSession, postJmap, function()
		return runtime.session and runtime.session.accountId
	end, function()
		return runtime.phase == "suspended"
	end)

	local function openEmailInClient(emailId)
		local cmd = protocol.nonEmptyString(cfg.openCommand)
		if cmd == nil or type(h.runAsync) ~= "function" then
			return
		end
		local targetId = protocol.nonEmptyString(emailId)
		if targetId ~= nil then
			h.runAsync({ cmd, targetId })
		else
			h.runAsync({ cmd })
		end
	end

	requestSync = function(reason)
		if runtime.phase == "suspended" then
			return
		end
		if runtime.syncState ~= "idle" then
			runtime.syncState = "running_with_pending"
			return
		end
		runtime.syncState = "running"
		ensureSession(function()
			runJmapSync(reason)
		end, function(err)
			finishSyncFailure(err)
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
				bodyReader.request(val)
			end)
		end
		requestSync("startup")
	end

	function controller.update()
		if runtime.phase == "suspended" then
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
			if not sseStream.isActive() and (runtime.sseRetry.nextAtMs == 0 or now >= runtime.sseRetry.nextAtMs) then
				runtime.sseRetry.nextAtMs = 0
				sseStream.open()
			end
			-- Re-check phase/auth/retry/idle because sseStream.open() may synchronously
			-- reject auth (401/403) or suspend, and a slow sync must not queue poll-fallback.
			if
				runtime.phase ~= "suspended"
				and runtime.token ~= nil
				and runtime.session ~= nil
				and runtime.syncRetry.nextAtMs == 0
				and runtime.syncState == "idle"
				and runtime.lastSyncAtMs > 0
				and (now - runtime.lastSyncAtMs) >= cfg.pollFallbackMs
			then
				requestSync("poll-fallback")
			end
		end
	end

	function controller.onSuspend()
		runtime.phase = "suspended"
		sseStream.stop()
		bumpOpEpoch()
		bodyReader.cancelPending("service suspended")
		publishUiState()
	end

	function controller.onResume()
		runtime.phase = "resuming"
		sseStream.stop()
		bumpOpEpoch()
		resetRetry(runtime.syncRetry)
		resetRetry(runtime.sseRetry)
		publishUiState()
		requestSync("resume")
	end

	function controller.onConfigChanged()
		local prevTokenFile = cfg.tokenFile
		local prevSessionUrl = cfg.sessionUrl
		readConfig()
		if prevTokenFile ~= cfg.tokenFile or prevSessionUrl ~= cfg.sessionUrl then
			invalidateAuth("configuration changed")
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
				h.togglePanel(protocol.PANEL_ID)
			else
				openEmailInClient(nil)
			end
			return
		end
		if protocol.nonEmptyString(context) ~= nil then
			openEmailInClient(context)
		end
	end

	function controller.onExit()
		sseStream.stop()
		bodyReader.cancelPending("service exiting")
	end

	return controller
end

return M
