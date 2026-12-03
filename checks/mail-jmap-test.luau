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

local function makeMockHost(initialFiles, opts)
	local clockMs = 100000
	local files = {}
	for k, v in pairs(initialFiles or {}) do
		files[k] = v
	end
	if files["/run/agenix/fastmail-jmap-notify"] == nil and (opts == nil or opts.tokenFileContent ~= false) then
		files["/run/agenix/fastmail-jmap-notify"] = (opts and opts.tokenFileContent) or "fmu1-secret-token\n"
	end
	local sharedState = {}
	local watchers = {}
	local logs = {}
	local notifications = {}
	local httpQueue = {}
	local activeStream = nil
	local notifyBehavior = function(_argv)
		return { exitCode = 0, stdout = "", stderr = "", timedOut = false }
	end
	local httpHandler = nil
	local streamOpens = 0
	local streamStops = 0

	local host = {
		json = json,
		string = {
			trim = function(s)
				return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
			end,
		},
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
			local defaults = {
				account = "me@jungbl33.com",
				session_url = "https://api.fastmail.com/jmap/session",
				token_file = "/run/agenix/fastmail-jmap-notify",
				poll_fallback_seconds = 300,
				max_notifications_per_sync = 25,
			}
			return defaults[key]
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
			if argv[1] == "notify-send" then
				local res = notifyBehavior(argv)
				if res.exitCode == 0 and not res.timedOut then
					table.insert(notifications, {
						summary = argv[#argv - 1],
						body = argv[#argv],
						argv = argv,
					})
				end
				cb(res)
				return true
			end
			error("unexpected runAsync: " .. tostring(argv[1]))
		end,
		http = function(req, cb)
			local res = httpHandler(req)
			cb(res)
			return true
		end,
		httpStream = function(req, onLine, onClose)
			streamOpens = streamOpens + 1
			local stopped = false
			activeStream = {
				req = req,
				emitLine = function(line)
					if not stopped then
						onLine(line)
					end
				end,
				close = function(res)
					if not stopped then
						stopped = true
						activeStream = nil
						onClose(res)
					end
				end,
			}
			return {
				stop = function()
					if not stopped then
						stopped = true
						streamStops = streamStops + 1
						activeStream = nil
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
		setTokenFileContent = function(content)
			files["/run/agenix/fastmail-jmap-notify"] = content
		end,
		setNotifyBehavior = function(fn)
			notifyBehavior = fn
		end,
		setHttpHandler = function(fn)
			httpHandler = fn
		end,
		getStream = function()
			return activeStream
		end,
		streamStats = function()
			return streamOpens, streamStops
		end,
	}
end

local jmap = require("./lib/jmap")

-- Test 1: RFC 6570 eventSourceUrl expansion
assertEq(
	jmap.expandEventSourceUrl("https://api.fastmail.com/jmap/event/?types={types}&closeafter={closeafter}&ping={ping}", 300),
	"https://api.fastmail.com/jmap/event/?types=Email&closeafter=no&ping=300",
	"eventSourceUrl expansion"
)

-- Test 2: First-run bootstrap records state & unread count without spamming old mail, then SSE pushes real-time notifications
do
	local env = makeMockHost({})
	local sessionBody = json.encode({
		apiUrl = "https://api.fastmail.com/jmap/api/",
		eventSourceUrl = "https://api.fastmail.com/jmap/event/?types={types}&closeafter={closeafter}&ping={ping}",
		primaryAccounts = {
			["urn:ietf:params:jmap:mail"] = "u1234",
		},
	})

	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = sessionBody }
		end
		local payload = json.decode(req.body)
		local firstMethod = payload.methodCalls[1][1]
		if firstMethod == "Mailbox/get" then
			return {
				ok = true,
				status = 200,
				body = json.encode({
					methodResponses = {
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
					},
				}),
			}
		elseif firstMethod == "Email/query" then
			return {
				ok = true,
				status = 200,
				body = json.encode({
					methodResponses = {
						{ "Email/query", { ids = { "old-1" }, total = 1 }, "q" },
						{ "Email/get", { state = "s10", list = { { id = "old-1" } } }, "g" },
					},
				}),
			}
		elseif firstMethod == "Email/changes" then
			assertEq(payload.methodCalls[1][2].sinceState, "s10", "changes sinceState")
			return {
				ok = true,
				status = 200,
				body = json.encode({
					methodResponses = {
						{
							"Email/changes",
							{ newState = "s11", hasMoreChanges = false, created = { "m-seen", "m-sent", "m-new" } },
							"c",
						},
						{
							"Email/get",
							{
								list = {
									{
										id = "m-seen",
										subject = "Already read elsewhere",
										from = { { name = "Bob", email = "bob@example.com" } },
										preview = "seen",
										receivedAt = "2026-12-01T01:00:00Z",
										mailboxIds = { ["mb-inbox"] = true },
										keywords = { ["$seen"] = true },
									},
									{
										id = "m-sent",
										subject = "My own sent mail",
										from = { { name = "Me", email = "me@jungbl33.com" } },
										preview = "sent",
										receivedAt = "2026-12-01T01:01:00Z",
										mailboxIds = { ["mb-sent"] = true },
										keywords = {},
									},
									{
										id = "m-new",
										subject = "Welcome to Fastmail",
										from = { { name = "Alice", email = "alice@example.com" } },
										preview = "Hello from JMAP",
										receivedAt = "2026-12-01T01:02:00Z",
										mailboxIds = { ["mb-inbox"] = true },
										keywords = {},
									},
								},
							},
							"g",
						},
						{ "Email/query", { ids = { "m-new" }, total = 2 }, "u" },
					},
				}),
			}
		end
		error("unexpected method: " .. tostring(firstMethod))
	end)

	local svc = jmap.createService(env.host)
	svc.init()

	-- Bootstrap must not spam existing old-1, must persist state s10, and open SSE
	assertEq(#env.notifications, 0, "bootstrap should not spam historical mail")
	assertEq(env.sharedState.unread_count, 1, "bootstrap unread count")
	local savedAfterBoot = json.decode(env.files["/mock-data/state.json"])
	assertEq(savedAfterBoot.emailState, "s10", "persisted bootstrap emailState")
	assert(env.getStream() ~= nil, "SSE stream opened after bootstrap")

	-- Emit SSE state event for s11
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
		["/mock-data/state.json"] = json.encode({
			version = 1,
			accountId = "u1234",
			inboxId = "mb-inbox",
			emailState = "s20",
			notifiedIds = { "old-1" },
		}),
	})
	local sessionBody = json.encode({
		apiUrl = "https://api.fastmail.com/jmap/api/",
		eventSourceUrl = "https://api.fastmail.com/jmap/event/?types={types}&closeafter={closeafter}&ping={ping}",
		primaryAccounts = { ["urn:ietf:params:jmap:mail"] = "u1234" },
	})
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = sessionBody }
		end
		return {
			ok = true,
			status = 200,
			body = json.encode({
				methodResponses = {
					{ "Email/changes", { newState = "s21", hasMoreChanges = false, created = { "m1", "m2" } }, "c" },
					{
						"Email/get",
						{
							list = {
								{
									id = "m1",
									subject = "First missed",
									from = { { email = "a@example.com" } },
									preview = "p1",
									receivedAt = "2026-12-01T02:00:00Z",
									mailboxIds = { ["mb-inbox"] = true },
									keywords = {},
								},
								{
									id = "m2",
									subject = "Second missed",
									from = { { email = "b@example.com" } },
									preview = "p2",
									receivedAt = "2026-12-01T02:01:00Z",
									mailboxIds = { ["mb-inbox"] = true },
									keywords = {},
								},
							},
						},
						"g",
					},
					{ "Email/query", { ids = { "m2" }, total = 2 }, "u" },
				},
			}),
		}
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

	-- m1 succeeded, m2 failed -> emailState must stay s20 while m1 is recorded to prevent duplicate!
	assertEq(#env.notifications, 1, "first email delivered before second failed")
	assertEq(env.notifications[1].summary, "a@example.com", "first email sender")
	local savedPartial = json.decode(env.files["/mock-data/state.json"])
	assertEq(savedPartial.emailState, "s20", "state must not advance when notify-send fails")

	-- Advance clock past retry backoff (2s) and trigger update()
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
		["/mock-data/state.json"] = json.encode({
			version = 1,
			accountId = "u1234",
			inboxId = "mb-inbox",
			emailState = "s-stale",
			notifiedIds = { "already-notified" },
		}),
	})
	local sessionBody = json.encode({
		apiUrl = "https://api.fastmail.com/jmap/api/",
		eventSourceUrl = "https://api.fastmail.com/jmap/event/?types={types}&closeafter={closeafter}&ping={ping}",
		primaryAccounts = { ["urn:ietf:params:jmap:mail"] = "u1234" },
	})
	local phase = "startup"
	env.setHttpHandler(function(req)
		if req.method == "GET" then
			return { ok = true, status = 200, body = sessionBody }
		end
		local payload = json.decode(req.body)
		local firstMethod = payload.methodCalls[1][1]
		if firstMethod == "Email/changes" then
			if phase == "startup" then
				return {
					ok = true,
					status = 200,
					body = json.encode({
						methodResponses = {
							{ "Email/changes", { newState = "s-stale", hasMoreChanges = false, created = {} }, "c" },
							{ "Email/get", { list = {} }, "g" },
							{ "Email/query", { ids = {}, total = 0 }, "u" },
						},
					}),
				}
			else
				return {
					ok = true,
					status = 200,
					body = json.encode({
						methodResponses = {
							{ "error", { type = "cannotCalculateChanges" }, "c" },
							{ "Email/query", { ids = { "sleep-2" }, total = 3 }, "u" },
						},
					}),
				}
			end
		elseif firstMethod == "Email/query" then
			return {
				ok = true,
				status = 200,
				body = json.encode({
					methodResponses = {
						{ "Email/query", { ids = { "sleep-2", "sleep-1", "already-notified" }, total = 3 }, "q" },
						{
							"Email/get",
							{
								state = "s-recovered",
								list = {
									{
										id = "sleep-2",
										subject = "Newer missed during suspend",
										from = { { name = "Later" } },
										preview = "two",
										receivedAt = "2026-12-01T05:00:00Z",
										mailboxIds = { ["mb-inbox"] = true },
										keywords = {},
									},
									{
										id = "already-notified",
										subject = "Old unread",
										from = { { name = "Dup" } },
										preview = "dup",
										receivedAt = "2026-12-01T01:00:00Z",
										mailboxIds = { ["mb-inbox"] = true },
										keywords = {},
									},
									{
										id = "sleep-1",
										subject = "Earlier missed during suspend",
										from = { { name = "Earlier" } },
										preview = "one",
										receivedAt = "2026-12-01T04:00:00Z",
										mailboxIds = { ["mb-inbox"] = true },
										keywords = {},
									},
								},
							},
							"g",
						},
					},
				}),
			}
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

-- Test 5: Missing or empty token file retries cleanly without leaking secrets in logs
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
	local sessionBody = json.encode({
		apiUrl = "https://api.fastmail.com/jmap/api/",
		eventSourceUrl = "https://api.fastmail.com/jmap/event/?types={types}&closeafter={closeafter}&ping={ping}",
		primaryAccounts = {
			["urn:ietf:params:jmap:mail"] = "u1234",
		},
	})

	env.setHttpHandler(function(req)
		table.insert(seenAuth, req.headers[1])
		if req.headers[1] == "Authorization: Bearer fmu1-secret-token" then
			return { ok = true, status = 401, body = "" }
		end
		assertEq(req.headers[1], "Authorization: Bearer fmu1-rotated-token", "uses rotated bearer token")
		if req.method == "GET" then
			return { ok = true, status = 200, body = sessionBody }
		end
		local payload = json.decode(req.body)
		local firstMethod = payload.methodCalls[1][1]
		if firstMethod == "Mailbox/get" then
			return {
				ok = true,
				status = 200,
				body = json.encode({
					methodResponses = {
						{ "Mailbox/get", { list = { { id = "mb-inbox", name = "Inbox", role = "inbox" } } }, "mb" },
					},
				}),
			}
		end
		return {
			ok = true,
			status = 200,
			body = json.encode({
				methodResponses = {
					{ "Email/query", { ids = {}, total = 0 }, "q" },
					{ "Email/get", { state = "s-rot", list = {} }, "g" },
				},
			}),
		}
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

print("FASTMAIL_JMAP_LUAU_TESTS_PASSED")
