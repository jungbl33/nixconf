--!nonstrict

-- Pure Luau JSON codec for standalone `luau` runtime tests (Noctalia provides
-- native `noctalia.json.encode`/`decode` inside the shell).
local json = {}

local function isArray(t)
	local count = 0
	for k, _ in pairs(t) do
		if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then
			return false
		end
		count = count + 1
	end
	return count > 0 and count == #t
end

local function escapeStr(s)
	s = string.gsub(s, "\\", "\\\\")
	s = string.gsub(s, '"', '\\"')
	s = string.gsub(s, "\n", "\\n")
	s = string.gsub(s, "\r", "\\r")
	s = string.gsub(s, "\t", "\\t")
	return '"' .. s .. '"'
end

function json.encode(val)
	local tv = type(val)
	if val == nil then
		return "null"
	elseif tv == "boolean" then
		return val and "true" or "false"
	elseif tv == "number" then
		return tostring(val)
	elseif tv == "string" then
		return escapeStr(val)
	elseif tv == "table" then
		if isArray(val) then
			local parts = {}
			for i = 1, #val do
				parts[i] = json.encode(val[i])
			end
			return "[" .. table.concat(parts, ",") .. "]"
		else
			local keys = {}
			for k, _ in pairs(val) do
				table.insert(keys, tostring(k))
			end
			table.sort(keys)
			local parts = {}
			for _, k in ipairs(keys) do
				table.insert(parts, escapeStr(k) .. ":" .. json.encode(val[k]))
			end
			return "{" .. table.concat(parts, ",") .. "}"
		end
	end
	error("unsupported json type: " .. tv)
end

function json.decode(str)
	local pos = 1
	local len = #str

	local function skipWs()
		while pos <= len do
			local c = string.sub(str, pos, pos)
			if c == " " or c == "\t" or c == "\r" or c == "\n" then
				pos = pos + 1
			else
				break
			end
		end
	end

	local parseValue

	local function parseString()
		pos = pos + 1
		local out = {}
		while pos <= len do
			local c = string.sub(str, pos, pos)
			if c == '"' then
				pos = pos + 1
				return table.concat(out)
			elseif c == "\\" then
				pos = pos + 1
				local esc = string.sub(str, pos, pos)
				pos = pos + 1
				if esc == "n" then
					table.insert(out, "\n")
				elseif esc == "r" then
					table.insert(out, "\r")
				elseif esc == "t" then
					table.insert(out, "\t")
				else
					table.insert(out, esc)
				end
			else
				table.insert(out, c)
				pos = pos + 1
			end
		end
		error("unterminated string")
	end

	local function parseNumber()
		local startPos = pos
		while pos <= len do
			local c = string.sub(str, pos, pos)
			if string.find("0123456789+-.eE", c, 1, true) then
				pos = pos + 1
			else
				break
			end
		end
		if pos == startPos then
			error("unexpected token at " .. tostring(pos))
		end
		return tonumber(string.sub(str, startPos, pos - 1))
	end

	local function parseArray()
		pos = pos + 1
		local arr = {}
		skipWs()
		if string.sub(str, pos, pos) == "]" then
			pos = pos + 1
			return arr
		end
		while true do
			skipWs()
			table.insert(arr, parseValue())
			skipWs()
			local c = string.sub(str, pos, pos)
			if c == "]" then
				pos = pos + 1
				return arr
			elseif c == "," then
				pos = pos + 1
			else
				error("expected ',' or ']' at " .. tostring(pos))
			end
		end
	end

	local function parseObject()
		pos = pos + 1
		local obj = {}
		skipWs()
		if string.sub(str, pos, pos) == "}" then
			pos = pos + 1
			return obj
		end
		while true do
			skipWs()
			local key = parseString()
			skipWs()
			if string.sub(str, pos, pos) ~= ":" then
				error("expected ':' at " .. tostring(pos))
			end
			pos = pos + 1
			skipWs()
			obj[key] = parseValue()
			skipWs()
			local c = string.sub(str, pos, pos)
			if c == "}" then
				pos = pos + 1
				return obj
			elseif c == "," then
				pos = pos + 1
			else
				error("expected ',' or '}' at " .. tostring(pos))
			end
		end
	end

	parseValue = function()
		skipWs()
		local c = string.sub(str, pos, pos)
		if c == '"' then
			return parseString()
		elseif c == "[" then
			return parseArray()
		elseif c == "{" then
			return parseObject()
		elseif string.sub(str, pos, pos + 3) == "true" then
			pos = pos + 4
			return true
		elseif string.sub(str, pos, pos + 4) == "false" then
			pos = pos + 5
			return false
		elseif string.sub(str, pos, pos + 3) == "null" then
			pos = pos + 4
			return nil
		else
			return parseNumber()
		end
	end

	local ok, result = pcall(parseValue)
	if not ok then
		return nil, result
	end
	return result
end

local function assertEq(actual, expected, msg)
	if actual ~= expected then
		error((msg or "assertion failed") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
	end
end

local DEFAULT_SESSION_JSON = json.encode({
	apiUrl = "https://api.fastmail.com/jmap/api/",
	eventSourceUrl = "https://api.fastmail.com/jmap/event/?types={types}&closeafter={closeafter}&ping={ping}",
	primaryAccounts = {
		["urn:ietf:params:jmap:mail"] = "u1234",
	},
})

local function jmapOk(methodResponses)
	return {
		ok = true,
		status = 200,
		body = json.encode({ methodResponses = methodResponses }),
	}
end

local function makePersistedState(emailState, notifiedIds)
	return json.encode({
		version = 1,
		accountId = "u1234",
		inboxId = "mb-inbox",
		emailState = emailState,
		notifiedIds = notifiedIds,
	})
end

local function makeEmail(fields)
	return {
		id = fields.id,
		subject = fields.subject,
		from = fields.from,
		preview = fields.preview or "",
		receivedAt = fields.receivedAt or "2026-12-01T00:00:00Z",
		mailboxIds = fields.mailboxIds or { ["mb-inbox"] = true },
		keywords = fields.keywords or {},
	}
end

local function makeMockHost(initialFiles, opts)
	local clockMs = 100000
	local files = {}
	for k, v in pairs(initialFiles or {}) do
		files[k] = v
	end
	if files["/run/agenix/fastmail-jmap-notify"] == nil and (opts == nil or opts.tokenFileContent ~= false) then
		files["/run/agenix/fastmail-jmap-notify"] = (opts and opts.tokenFileContent) or "fmu1-secret-token\n"
	end

	local cfg = {
		account = "me@jungbl33.com",
		session_url = "https://api.fastmail.com/jmap/session",
		token_file = "/run/agenix/fastmail-jmap-notify",
		poll_fallback_seconds = 300,
		max_notifications_per_sync = 25,
	}
	if opts and opts.config then
		for k, v in pairs(opts.config) do
			cfg[k] = v
		end
	end

	local sharedState = {}
	local watchers = {}
	local logs = {}
	local notifications = {}
	local pendingHttp = {}
	local pendingNotify = {}
	local activeStream = nil
	local notifyBehavior = function(_argv)
		return { exitCode = 0, stdout = "", stderr = "", timedOut = false }
	end
	local httpHandler = nil
	local streamFactory = nil
	local streamOpens = 0
	local streamStops = 0
	local httpCount = 0

	local function runNotify(argv, cb)
		local res = notifyBehavior(argv)
		if res.exitCode == 0 and not res.timedOut then
			table.insert(notifications, {
				summary = argv[#argv - 1],
				body = argv[#argv],
				argv = argv,
			})
		end
		cb(res)
	end

	local host = {
		json = json,
		state = {
			set = function(k, v)
				sharedState[k] = v
				if watchers[k] then
					for _, fn in ipairs(watchers[k]) do
						fn(v)
					end
				end
			end,
			get = function(k)
				return sharedState[k]
			end,
			watch = function(k, fn)
				watchers[k] = watchers[k] or {}
				table.insert(watchers[k], fn)
			end,
		},
		nowMs = function()
			return clockMs
		end,
		setUpdateInterval = function(_ms) end,
		log = function(msg)
			table.insert(logs, msg)
		end,
		getConfig = function(key)
			return cfg[key]
		end,
		pluginDataDir = function()
			return "/mock-data"
		end,
		fileExists = function(p)
			return files[p] ~= nil
		end,
		readFile = function(p)
			return files[p]
		end,
		writeFile = function(p, content)
			files[p] = content
			return true
		end,
		renameFile = function(from, to)
			files[to] = files[from]
			files[from] = nil
			return true
		end,
		runAsync = function(argv, cb)
			if argv[1] ~= "notify-send" then
				error("unexpected runAsync: " .. tostring(argv[1]))
			end
			if opts and opts.deferNotify then
				table.insert(pendingNotify, { argv = argv, cb = cb })
				return true
			end
			runNotify(argv, cb)
			return true
		end,
		http = function(req, cb)
			httpCount = httpCount + 1
			if opts and opts.deferHttp then
				table.insert(pendingHttp, { req = req, cb = cb })
				return true
			end
			cb(httpHandler(req))
			return true
		end,
		httpStream = function(req, onLine, onClose)
			streamOpens = streamOpens + 1
			local stopped = false
			local stream = {
				req = req,
				emitLine = function(line)
					if not stopped then
						onLine(line)
					end
				end,
				close = function(res)
					if not stopped then
						stopped = true
						if activeStream ~= nil and activeStream.req == req then
							activeStream = nil
						end
						onClose(res)
					end
				end,
			}
			activeStream = stream
			if streamFactory ~= nil then
				streamFactory(stream)
			end
			return {
				stop = function()
					if not stopped then
						stopped = true
						streamStops = streamStops + 1
						if activeStream == stream then
							activeStream = nil
						end
					end
				end,
			}
		end,
	}

	return {
		host = host,
		files = files,
		sharedState = sharedState,
		logs = logs,
		notifications = notifications,
		advanceMs = function(ms)
			clockMs = clockMs + ms
		end,
		setConfigValue = function(k, v)
			cfg[k] = v
		end,
		setTokenFileContent = function(content)
			files[cfg.token_file] = content
		end,
		setNotifyBehavior = function(fn)
			notifyBehavior = fn
		end,
		setHttpHandler = function(fn)
			httpHandler = fn
		end,
		setStreamFactory = function(fn)
			streamFactory = fn
		end,
		flushNextHttp = function(overrideRes)
			local item = table.remove(pendingHttp, 1)
			assert(item ~= nil, "expected pending http request")
			local res = overrideRes or httpHandler(item.req)
			item.cb(res)
		end,
		pendingHttpCount = function()
			return #pendingHttp
		end,
		flushNextNotify = function()
			local item = table.remove(pendingNotify, 1)
			assert(item ~= nil, "expected pending notify-send")
			runNotify(item.argv, item.cb)
		end,
		pendingNotifyCount = function()
			return #pendingNotify
		end,
		getStream = function()
			return activeStream
		end,
		streamStats = function()
			return streamOpens, streamStops
		end,
		httpCalls = function()
			return httpCount
		end,
	}
end

local jmap = require("./lib/jmap")

-- Test 1 & 2: RFC 6570 eventSourceUrl expansion, first-run bootstrap without spamming old mail,
-- and SSE real-time notifications
do
	local env = makeMockHost({})

	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		local payload = json.decode(req.body)
		local firstMethod = payload.methodCalls[1][1]
		if firstMethod == "Mailbox/get" then
			return jmapOk({
				{
					"Mailbox/get",
					{
						list = {
							{ id = "mb-sent", name = "Sent", role = "sent" },
							{ id = "mb-inbox", name = "Inbox", role = "inbox" },
						},
					},
					"mb",
				},
			})
		elseif firstMethod == "Email/query" then
			return jmapOk({
				{ "Email/query", { ids = { "old-1" }, total = 1 }, "q" },
				{ "Email/get", { state = "s10", list = { { id = "old-1" } } }, "g" },
			})
		elseif firstMethod == "Email/changes" then
			assertEq(payload.methodCalls[1][2].sinceState, "s10", "changes sinceState")
			return jmapOk({
				{
					"Email/changes",
					{ newState = "s11", hasMoreChanges = false, created = { "m-seen", "m-sent", "m-new" } },
					"c",
				},
				{
					"Email/get",
					{
						list = {
							makeEmail({
								id = "m-seen",
								subject = "Already read elsewhere",
								from = { { name = "Bob", email = "bob@example.com" } },
								preview = "seen",
								receivedAt = "2026-12-01T01:00:00Z",
								keywords = { ["$seen"] = true },
							}),
							makeEmail({
								id = "m-sent",
								subject = "My own sent mail",
								from = { { name = "Me", email = "me@jungbl33.com" } },
								preview = "sent",
								receivedAt = "2026-12-01T01:01:00Z",
								mailboxIds = { ["mb-sent"] = true },
							}),
							makeEmail({
								id = "m-new",
								subject = "Welcome to Fastmail",
								from = { { name = "Alice", email = "alice@example.com" } },
								preview = "Hello from JMAP",
								receivedAt = "2026-12-01T01:02:00Z",
							}),
						},
					},
					"g",
				},
				{ "Email/query", { ids = { "m-new" }, total = 2 }, "u" },
			})
		end
		error("unexpected method: " .. tostring(firstMethod))
	end)

	local svc = jmap.createService(env.host)
	svc.init()

	assertEq(#env.notifications, 0, "bootstrap should not spam historical mail")
	assertEq(env.sharedState.unread_count, 1, "bootstrap unread count")
	local savedAfterBoot = json.decode(env.files["/mock-data/state.json"])
	assertEq(savedAfterBoot.emailState, "s10", "persisted bootstrap emailState")
	assert(env.getStream() ~= nil, "SSE stream opened after bootstrap")
	assertEq(
		env.getStream().req.url,
		"https://api.fastmail.com/jmap/event/?types=Email&closeafter=no&ping=300",
		"eventSourceUrl expansion"
	)

	env.getStream().emitLine("event: state")
	env.getStream().emitLine('data: {"@type":"StateChange","changed":{"u1234":{"Email":"s11"}}}')
	env.getStream().emitLine("")

	assertEq(#env.notifications, 1, "only unread Inbox mail notified")
	assertEq(env.notifications[1].summary, "Alice", "sender summary")
	assertEq(env.notifications[1].body, "Welcome to Fastmail\nHello from JMAP", "subject + preview body")
	assertEq(env.sharedState.unread_count, 2, "updated unread count")
	local savedAfterSse = json.decode(env.files["/mock-data/state.json"])
	assertEq(savedAfterSse.emailState, "s11", "persisted emailState after notify-send succeeded")
end

-- Test 3: Delivery failure does NOT advance emailState, and retry does NOT duplicate already-delivered mail
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s20", { "old-1" }),
	})
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s21", hasMoreChanges = false, created = { "m1", "m2" } }, "c" },
			{
				"Email/get",
				{
					list = {
						makeEmail({
							id = "m1",
							subject = "First missed",
							from = { { email = "a@example.com" } },
							preview = "p1",
							receivedAt = "2026-12-01T02:00:00Z",
						}),
						makeEmail({
							id = "m2",
							subject = "Second missed",
							from = { { email = "b@example.com" } },
							preview = "p2",
							receivedAt = "2026-12-01T02:01:00Z",
						}),
					},
				},
				"g",
			},
			{ "Email/query", { ids = { "m2" }, total = 2 }, "u" },
		})
	end)

	local calls = 0
	env.setNotifyBehavior(function(_argv)
		calls = calls + 1
		if calls == 2 then
			return { exitCode = 1, stdout = "", stderr = "dbus temporarily busy", timedOut = false }
		end
		return { exitCode = 0, stdout = "", stderr = "", timedOut = false }
	end)

	local svc = jmap.createService(env.host)
	svc.init()

	assertEq(#env.notifications, 1, "first email delivered before second failed")
	assertEq(env.notifications[1].summary, "a@example.com", "first email sender")
	local savedPartial = json.decode(env.files["/mock-data/state.json"])
	assertEq(savedPartial.emailState, "s20", "state must not advance when notify-send fails")

	env.advanceMs(3000)
	svc.update()

	assertEq(#env.notifications, 2, "retry delivers m2 without duplicating m1")
	assertEq(env.notifications[2].summary, "b@example.com", "second email delivered on retry")
	local savedComplete = json.decode(env.files["/mock-data/state.json"])
	assertEq(savedComplete.emailState, "s21", "state advances once all notifications succeed")
end

-- Test 4: Suspend/resume + cannotCalculateChanges fallback catches up missed mail chronologically
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s-stale", { "already-notified" }),
	})
	local phase = "startup"
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		local payload = json.decode(req.body)
		local firstMethod = payload.methodCalls[1][1]
		if firstMethod == "Email/changes" then
			if phase == "startup" then
				return jmapOk({
					{ "Email/changes", { newState = "s-stale", hasMoreChanges = false, created = {} }, "c" },
					{ "Email/get", { list = {} }, "g" },
					{ "Email/query", { ids = {}, total = 0 }, "u" },
				})
			else
				return jmapOk({
					{ "error", { type = "cannotCalculateChanges" }, "c" },
					{ "Email/query", { ids = { "sleep-2" }, total = 3 }, "u" },
				})
			end
		elseif firstMethod == "Email/query" then
			return jmapOk({
				{ "Email/query", { ids = { "sleep-2", "sleep-1", "already-notified" }, total = 3 }, "q" },
				{
					"Email/get",
					{
						state = "s-recovered",
						list = {
							makeEmail({
								id = "sleep-2",
								subject = "Newer missed during suspend",
								from = { { name = "Later" } },
								preview = "two",
								receivedAt = "2026-12-01T05:00:00Z",
							}),
							makeEmail({
								id = "already-notified",
								subject = "Old unread",
								from = { { name = "Dup" } },
								preview = "dup",
								receivedAt = "2026-12-01T01:00:00Z",
							}),
							makeEmail({
								id = "sleep-1",
								subject = "Earlier missed during suspend",
								from = { { name = "Earlier" } },
								preview = "one",
								receivedAt = "2026-12-01T04:00:00Z",
							}),
						},
					},
					"g",
				},
			})
		end
		error("unexpected method in test 4: " .. tostring(firstMethod))
	end)

	local svc = jmap.createService(env.host)
	svc.init()
	local opens1, stops1 = env.streamStats()
	assertEq(opens1, 1, "initial SSE opened")
	assertEq(stops1, 0, "initial SSE active")

	svc.onSuspend()
	local _, stops2 = env.streamStats()
	assertEq(stops2, 1, "SSE closed on suspend")
	assertEq(env.sharedState.status, "suspended", "suspended status")

	phase = "resume"
	svc.onResume()

	assertEq(#env.notifications, 2, "fallback notifies both missed emails and skips already-notified")
	assertEq(env.notifications[1].summary, "Earlier", "chronological order 1st")
	assertEq(env.notifications[2].summary, "Later", "chronological order 2nd")
	local saved = json.decode(env.files["/mock-data/state.json"])
	assertEq(saved.emailState, "s-recovered", "fallback persisted recovered emailState")
	local opens2, _ = env.streamStats()
	assertEq(opens2, 2, "SSE reopened after resume")
end

-- Test 5: Missing or whitespace-only token file retries cleanly
do
	local env = makeMockHost({}, { tokenFileContent = false })
	local svc = jmap.createService(env.host)
	svc.init()
	assertEq(env.sharedState.status, "retrying", "retries when token file missing")

	local blankEnv = makeMockHost({ ["/run/agenix/fastmail-jmap-notify"] = "  \t\n" })
	local blankSvc = jmap.createService(blankEnv.host)
	blankSvc.init()
	assertEq(blankEnv.sharedState.status, "retrying", "retries when token file whitespace")
end

-- Test 6: Token rotation re-reads agenix file after 401 without restarting service
do
	local env = makeMockHost({})
	local seenAuth = {}

	env.setHttpHandler(function(req)
		table.insert(seenAuth, req.headers[1])
		if req.headers[1] == "Authorization: Bearer fmu1-secret-token" then
			return { ok = true, status = 401, body = "" }
		end
		assertEq(req.headers[1], "Authorization: Bearer fmu1-rotated-token", "uses rotated bearer token")
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		local payload = json.decode(req.body)
		local firstMethod = payload.methodCalls[1][1]
		if firstMethod == "Mailbox/get" then
			return jmapOk({
				{ "Mailbox/get", { list = { { id = "mb-inbox", name = "Inbox", role = "inbox" } } }, "mb" },
			})
		end
		return jmapOk({
			{ "Email/query", { ids = {}, total = 0 }, "q" },
			{ "Email/get", { state = "s-rot", list = {} }, "g" },
		})
	end)

	local svc = jmap.createService(env.host)
	svc.init()
	assertEq(seenAuth[1], "Authorization: Bearer fmu1-secret-token", "initial bearer token sent")
	assertEq(env.sharedState.status, "retrying", "schedules retry after 401")

	env.setTokenFileContent("fmu1-rotated-token\n")
	env.advanceMs(5000)
	svc.update()

	assertEq(seenAuth[2], "Authorization: Bearer fmu1-rotated-token", "reloads rotated token after backoff")
	assertEq(env.sharedState.unread_count, 0, "completes sync with rotated token")
	for _, entry in ipairs(env.logs) do
		assert(not string.find(entry, "fmu1-secret-token", 1, true), "old secret must never appear in logs")
		assert(not string.find(entry, "fmu1-rotated-token", 1, true), "new secret must never appear in logs")
	end
end

-- Test 7: Email/get error inside Email/changes fails sync without advancing emailState
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s30"),
	})
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s31", hasMoreChanges = false, created = { "m-lost" } }, "c" },
			{ "error", { type = "serverUnavailable" }, "g" },
			{ "Email/query", { ids = { "m-lost" }, total = 1 }, "u" },
		})
	end)

	local svc = jmap.createService(env.host)
	svc.init()

	assertEq(env.sharedState.status, "retrying", "Email/get error must enter retrying")
	local saved = json.decode(env.files["/mock-data/state.json"])
	assertEq(saved.emailState, "s30", "Email/get error must NOT advance emailState")
	assertEq(#env.notifications, 0, "no spurious notification on Email/get error")
end

-- Test 8: poll-fallback respects active syncRetry backoff after a failure
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s40"),
	})
	local mode = "ok"
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		if mode == "fail" then
			return { ok = false, status = 0, body = "" }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s40", hasMoreChanges = false, created = {} }, "c" },
			{ "Email/get", { list = {} }, "g" },
			{ "Email/query", { ids = {}, total = 0 }, "u" },
		})
	end)

	local svc = jmap.createService(env.host)
	svc.init()
	assertEq(env.sharedState.status, "connected", "initial sync connected")

	-- Elapse past pollFallbackMs (300s) and make sync fail -> schedules 2s then 5s backoff
	mode = "fail"
	env.advanceMs(310000)
	svc.update() -- fires poll-fallback, fails -> step 1 (2s)
	local callsAfterFirstFail = env.httpCalls()

	env.advanceMs(2500)
	svc.update() -- backoff elapsed -> retry fails -> step 2 (5s)
	local callsAfterSecondFail = env.httpCalls()
	assertEq(callsAfterSecondFail, callsAfterFirstFail + 1, "second attempt ran after 2s backoff")

	-- Advance 3s (inside 5s backoff window!) and call update(): poll-fallback must NOT bypass backoff
	env.advanceMs(3000)
	svc.update()
	assertEq(env.httpCalls(), callsAfterSecondFail, "poll-fallback must not fire while syncRetry backoff is active")
end

-- Test 9: SSE 503 failure backs off independently without re-running full JMAP sync every 2s
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s50"),
	})
	local syncRequests = 0
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		syncRequests = syncRequests + 1
		return jmapOk({
			{ "Email/changes", { newState = "s50", hasMoreChanges = false, created = {} }, "c" },
			{ "Email/get", { list = {} }, "g" },
			{ "Email/query", { ids = {}, total = 0 }, "u" },
		})
	end)
	env.setStreamFactory(function(stream)
		stream.close({ ok = true, status = 503 })
	end)

	local svc = jmap.createService(env.host)
	svc.init()
	local opens1, _ = env.streamStats()
	assertEq(opens1, 1, "first SSE open triggered synchronous 503 -> step 1 (2s)")
	assertEq(syncRequests, 1, "only 1 JMAP sync executed")

	-- Advance 1s (inside 2s SSE backoff): update() must neither reopen SSE nor re-sync
	env.advanceMs(1000)
	svc.update()
	local opensStill, _ = env.streamStats()
	assertEq(opensStill, 1, "SSE remains backed off before 2s")
	assertEq(syncRequests, 1, "no extra JMAP sync during SSE backoff")

	-- Advance past 2s SSE backoff -> opens SSE #2 (NO JMAP sync), fails -> step 2 (5s)
	env.advanceMs(1500)
	svc.update()
	local opens2, _ = env.streamStats()
	assertEq(opens2, 2, "SSE retried at 2s")
	assertEq(syncRequests, 1, "SSE retry did not force JMAP sync")

	-- Advance 3s (inside 5s step-2 backoff): must NOT reopen at 2s!
	env.advanceMs(3000)
	svc.update()
	local opensAt3s, _ = env.streamStats()
	assertEq(opensAt3s, 2, "SSE backoff grew to 5s rather than resetting to 2s")
end

-- Test 10: Deferred HTTP / notify-send across onSuspend/onResume & onConfigChanged reject stale callbacks cleanly
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s60"),
	}, { deferHttp = true, deferNotify = true })

	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s61", hasMoreChanges = false, created = { "m-race" } }, "c" },
			{
				"Email/get",
				{
					list = {
						makeEmail({
							id = "m-race",
							subject = "Async toast",
							from = { { name = "Race" } },
						}),
					},
				},
				"g",
			},
			{ "Email/query", { ids = { "m-race" }, total = 1 }, "u" },
		})
	end)

	local svc = jmap.createService(env.host)
	svc.init() -- queues session GET #1
	assertEq(env.pendingHttpCount(), 1, "deferred session GET queued")

	-- Suspend while session GET #1 is in flight, then complete stale session GET #1
	svc.onSuspend()
	env.flushNextHttp({
		ok = true,
		status = 200,
		body = json.encode({
			apiUrl = "https://stale.example/api",
			eventSourceUrl = "https://stale.example/event",
			primaryAccounts = { ["urn:ietf:params:jmap:mail"] = "stale-acct" },
		}),
	})
	assertEq(env.sharedState.status, "suspended", "stale session response ignored while suspended")
	assertEq(env.pendingHttpCount(), 0, "stale session response did not start sync")

	-- Resume -> session GET #2 + Email/changes + pending notify-send for m-race
	svc.onResume()
	env.flushNextHttp() -- session #2
	env.flushNextHttp() -- Email/changes #2
	assertEq(env.pendingNotifyCount(), 1, "notify-send queued")

	-- Simulate config change altering token_file while notify-send is in flight -> must NOT crash on nil session/token
	local filesUpdated = "/run/agenix/fastmail-jmap-notify-v2"
	env.files[filesUpdated] = "fmu1-new-cfg-token\n"
	env.setConfigValue("token_file", filesUpdated)
	svc.onConfigChanged()
	assertEq(env.pendingHttpCount(), 1, "onConfigChanged started fresh session fetch")

	-- Flush old notify-send callback: toast WAS displayed so m-race is persisted to prevent duplicate,
	-- while stale finishSyncSuccess must NOT clobber the active config-changed sync!
	env.flushNextNotify()
	local savedAfterRace = json.decode(env.files["/mock-data/state.json"])
	assertEq(savedAfterRace.notifiedIds[1], "m-race", "delivered toast recorded even after epoch change")
	assertEq(savedAfterRace.emailState, "s60", "stale notify callback did not prematurely advance emailState")

	-- Complete fresh session + Email/changes under new config cleanly
	env.flushNextHttp()
	env.flushNextHttp()
	local savedFinal = json.decode(env.files["/mock-data/state.json"])
	assertEq(savedFinal.emailState, "s61", "new config sync completed cleanly without duplicate toast")
	assertEq(#env.notifications, 1, "m-race notified exactly once")
end

-- Test 11: hasMoreChanges pagination cap terminates cleanly at MAX_FOLLOW_UP_SYNCS
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s0"),
	})
	local step = 0
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		step = step + 1
		return jmapOk({
			{ "Email/changes", { newState = "s" .. tostring(step), hasMoreChanges = true, created = {} }, "c" },
			{ "Email/get", { list = {} }, "g" },
			{ "Email/query", { ids = {}, total = 0 }, "u" },
		})
	end)

	local svc = jmap.createService(env.host)
	svc.init()

	assertEq(step, 11, "1 initial sync + 10 follow-up syncs before hitting MAX_FOLLOW_UP_SYNCS")
	assertEq(env.sharedState.status, "retrying", "follow-up cap enters retrying cleanly without stack overflow")
end

-- Test 12a: max_notifications_per_sync = 1 emits 1 summary
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s70"),
	}, {
		config = { max_notifications_per_sync = 1 },
	})
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s71", hasMoreChanges = false, created = { "e1", "e2" } }, "c" },
			{
				"Email/get",
				{
					list = {
						makeEmail({ id = "e1", subject = "One" }),
						makeEmail({ id = "e2", subject = "Two" }),
					},
				},
				"g",
			},
			{ "Email/query", { ids = { "e1", "e2" }, total = 2 }, "u" },
		})
	end)

	local svc = jmap.createService(env.host)
	svc.init()

	assertEq(#env.notifications, 1, "maxPerSync = 1 emits 1 summary notification, not 2")
	assertEq(env.notifications[1].body, "2 unread emails in Inbox", "maxPerSync = 1 summary text")
	local saved = json.decode(env.files["/mock-data/state.json"])
	assertEq(#saved.notifiedIds, 2, "summary marks all email ids")
end

-- Test 12b: UTF-8 truncation and malformed byte sanitization are codepoint-safe
do
	local utf8Env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s70"),
	})
	utf8Env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s71", hasMoreChanges = false, created = { "m-utf8" } }, "c" },
			{
				"Email/get",
				{
					list = {
						makeEmail({
							id = "m-utf8",
							from = { { name = string.rep("가", 90) } },
							subject = string.rep("한", 130),
							preview = "ok \xff invalid utf8 byte tail " .. string.rep("🔥", 200),
						}),
					},
				},
				"g",
			},
			{ "Email/query", { ids = { "m-utf8" }, total = 1 }, "u" },
		})
	end)

	local utf8Svc = jmap.createService(utf8Env.host)
	utf8Svc.init()

	assertEq(#utf8Env.notifications, 1, "utf8 notification delivered")
	local koSender = utf8Env.notifications[1].summary
	local koBody = utf8Env.notifications[1].body
	assert(utf8.len(koSender) ~= nil, "truncated Korean sender is valid UTF-8")
	assertEq(utf8.len(koSender), 80, "Korean sender capped at 80 codepoints")
	assert(utf8.len(koBody) ~= nil, "sanitized + truncated body with emoji is valid UTF-8")
	assert(string.find(koBody, "?", 1, true) ~= nil, "malformed UTF-8 byte replaced safely")
end

-- Test 13a: Oversized notifiedIds on state.json load normalize without eviction drift
do
	local loadedIds = { "id-dup", "id-dup" }
	for i = 1, 505 do
		table.insert(loadedIds, "id-" .. tostring(i))
	end

	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s70", loadedIds),
	})
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s71", hasMoreChanges = false, created = {} }, "c" },
			{ "Email/get", { list = {} }, "g" },
			{ "Email/query", { ids = {}, total = 0 }, "u" },
		})
	end)

	local svc = jmap.createService(env.host)
	svc.init()

	local saved = json.decode(env.files["/mock-data/state.json"])
	assertEq(#saved.notifiedIds, 500, "oversized loaded list normalized to MAX_NOTIFIED_IDS")
	local seen = {}
	for _, id in ipairs(saved.notifiedIds) do
		seen[id] = true
	end
	assert(seen["id-dup"] == nil and seen["id-5"] == nil, "oldest normalized entries evicted")
	assert(seen["id-505"] == true, "most recent entry retained")
end

-- Test 13b: RFC 6570 {?types,closeafter,ping} query template expansion
do
	local querySessionJson = json.encode({
		apiUrl = "https://api.fastmail.com/jmap/api/",
		eventSourceUrl = "https://api.fastmail.com/jmap/event/{?types,closeafter,ping}",
		primaryAccounts = {
			["urn:ietf:params:jmap:mail"] = "u1234",
		},
	})
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s70"),
	})
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = querySessionJson }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s70", hasMoreChanges = false, created = {} }, "c" },
			{ "Email/get", { list = {} }, "g" },
			{ "Email/query", { ids = {}, total = 0 }, "u" },
		})
	end)

	local svc = jmap.createService(env.host)
	svc.init()

	assert(env.getStream() ~= nil, "SSE stream opened with RFC 6570 query template")
	assertEq(
		env.getStream().req.url,
		"https://api.fastmail.com/jmap/event/?types=Email&closeafter=no&ping=300",
		"RFC 6570 query expansion"
	)
end

-- Test 13c: CRLF-terminated SSE frames trigger a real follow-up sync and advance emailState
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s70"),
	})
	local nextSyncState = "s70"
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		return jmapOk({
			{ "Email/changes", { newState = nextSyncState, hasMoreChanges = false, created = {} }, "c" },
			{ "Email/get", { list = {} }, "g" },
			{ "Email/query", { ids = {}, total = 0 }, "u" },
		})
	end)

	local svc = jmap.createService(env.host)
	svc.init()
	local callsBeforeSse = env.httpCalls()

	nextSyncState = "s71"
	env.getStream().emitLine("event: state\r")
	env.getStream().emitLine('data: {"changed":{"u1234":{"Email":"s71"}}}\r')
	env.getStream().emitLine("\r")

	assertEq(env.httpCalls(), callsBeforeSse + 1, "CRLF SSE triggered a real delta sync")
	local saved = json.decode(env.files["/mock-data/state.json"])
	assertEq(saved.emailState, "s71", "CRLF SSE advanced emailState from s70 to s71")
end

-- Test: Loading duplicate-heavy notifiedIds deduplicates before appending new notifications
do
	local dupIds = {}
	for _ = 1, 600 do
		table.insert(dupIds, "same-id")
	end
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s80", dupIds),
	})
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s81", hasMoreChanges = false, created = { "m-after" } }, "c" },
			{
				"Email/get",
				{
					list = {
						makeEmail({ id = "m-after", subject = "After dup", from = { { name = "Tester" } } }),
					},
				},
				"g",
			},
			{ "Email/query", { ids = { "m-after" }, total = 1 }, "u" },
		})
	end)

	local svc = jmap.createService(env.host)
	svc.init()
	local saved = json.decode(env.files["/mock-data/state.json"])
	assertEq(#saved.notifiedIds, 2, "600 duplicate ids normalized to 1 before appending m-after")
	assertEq(saved.notifiedIds[1], "same-id", "deduplicated existing id preserved")
	assertEq(saved.notifiedIds[2], "m-after", "new notified id appended")
end

-- Test 14: finishSyncSuccess preserves "retrying" status while sseRetry backoff is pending
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s90"),
	})
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s90", hasMoreChanges = false, created = {} }, "c" },
			{ "Email/get", { list = {} }, "g" },
			{ "Email/query", { ids = {}, total = 0 }, "u" },
		})
	end)
	local failSse = true
	env.setStreamFactory(function(stream)
		if failSse then
			stream.close({ ok = true, status = 503 })
		end
	end)

	local svc = jmap.createService(env.host)
	svc.init()
	assertEq(env.sharedState.status, "retrying", "SSE failure sets status to retrying")

	-- Manual IPC sync succeeds before SSE 2s backoff expires: status must stay retrying.
	env.advanceMs(500)
	svc.onIpc("sync")
	assertEq(env.sharedState.status, "retrying", "successful JMAP sync keeps retrying while SSE backoff is pending")

	-- Once SSE backoff expires and healthy stream traffic arrives, status becomes connected.
	failSse = false
	env.advanceMs(2000)
	svc.update()
	assert(env.getStream() ~= nil, "SSE reopens after backoff")
	env.getStream().emitLine(": heartbeat")
	assertEq(env.sharedState.status, "connected", "healthy SSE traffic clears retrying to connected")
end

-- Test 15: Reentrant suspend during httpStream startup stops the returned handle cleanly
do
	local env = makeMockHost({
		["/mock-data/state.json"] = makePersistedState("s95"),
	})
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = DEFAULT_SESSION_JSON }
		end
		return jmapOk({
			{ "Email/changes", { newState = "s95", hasMoreChanges = false, created = {} }, "c" },
			{ "Email/get", { list = {} }, "g" },
			{ "Email/query", { ids = {}, total = 0 }, "u" },
		})
	end)
	local svc = jmap.createService(env.host)
	env.setStreamFactory(function(_stream)
		svc.onSuspend()
	end)

	svc.init()
	local opens, stops = env.streamStats()
	assertEq(opens, 1, "one stream open attempted")
	assertEq(stops, 1, "returned handle stopped immediately after synchronous suspend")
	assert(env.getStream() == nil, "no active stream left after reentrant suspend")
	assertEq(env.sharedState.status, "suspended", "status remains suspended")
end

print("FASTMAIL_JMAP_LUAU_TESTS_PASSED")
