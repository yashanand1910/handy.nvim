--[[ handy/actions.lua
-- What you can do with the chat's session right now: one menu for what the app has as
-- buttons (answer, allow, resume, the queue, opening and removing links, close).
--]]

local api = require("handy.api")
local chat = require("handy.chat")
local pick = require("handy.pick")
local status = require("handy.status")

local M = {}

local function first(text)
	return (vim.split(text, "\n", { plain = true })[1])
end

local function post(path, body)
	api.request(chat.session().machine, "POST", path, body, function(err)
		if err then
			vim.notify("handy: " .. path:sub(2) .. ": " .. err, vim.log.levels.ERROR)
		end
	end)
end

-- A link in a word: repo #12, CED-12, else the address without its scheme
local function link(url)
	local repo, n = url:match("github%.com/[^/]+/([^/]+)/[^/]+/(%d+)")
	if repo then
		return repo .. " #" .. n
	end
	return url:match("linear%.app/.-/issue/([%w]+%-%d+)") or (url:gsub("^https?://", ""))
end

-- The answers go into the input, to look over and send, worded as the app words them
local function answer(session)
	api.request(session.machine, "GET", "/sessions/" .. session.id .. "/asks", nil, function(err, data)
		local questions = not err and data and data.questions or {}
		if #questions == 0 then
			return vim.notify(err and ("handy: questions: " .. err) or "handy: no choices for it: type your answer")
		end
		local answers = {}
		local function finish()
			local out = {}
			for i, q in ipairs(questions) do
				local a = table.concat(answers[i] or {}, ", ")
				if a ~= "" then
					local sep = q.question:sub(-1) == "?" and " " or ": "
					table.insert(out, #questions == 1 and a or q.question .. sep .. a)
				end
			end
			if #out > 0 then
				chat.insert(table.concat(out, "\n"))
			end
		end
		local function ask(i)
			local q = questions[i]
			if not q then
				return finish()
			end
			local picked = answers[i] or {}
			answers[i] = picked
			local options = {}
			for _, o in ipairs(q.options) do
				if not vim.tbl_contains(picked, o) then
					table.insert(options, o)
				end
			end
			local rest = (q.multi and #picked > 0) and "Done" or "Skip"
			table.insert(options, rest)
			pick.select(options, {
				prompt = q.question .. (q.multi and " (pick any)" or ""),
				format_item = function(o)
					return o
				end,
			}, function(o)
				if not o then
					return
				end
				if o == rest then
					return ask(i + 1)
				end
				table.insert(picked, o)
				-- after this picker has closed
				vim.schedule(function()
					ask(q.multi and i or i + 1)
				end)
			end)
		end
		ask(1)
	end)
end

function M.open()
	local s, a = chat.session(), chat.agent()
	if not (s and s.id) then
		return
	end
	local items = {}
	local function add(label, run)
		table.insert(items, { label = label, run = run })
	end
	if a.status == "waiting" then
		for _, c in ipairs(a.permit or {}) do
			add(c.name, function()
				chat.permit(c.id)
			end)
		end
	end
	if a.asks and a.asks ~= "" then
		add("Answer: " .. a.asks, function()
			answer(s)
		end)
	end
	local b = a.blocked
	if b and a.status == "idle" then
		local locked = status.locked(b)
		if locked and b.resetsAt then
			add("Continue at reset: " .. (b.autoResume and "on (turn off)" or "off (turn on)"), function()
				post("/autoresume", { ID = s.id, On = b.autoResume and "false" or "true" })
			end)
		end
		add(locked and "Retry now" or "Continue", function()
			chat.send_text("Continue.")
		end)
		add("Continue on another model…", function()
			pick.models(s.machine, chat.model(), function(id, name)
				chat.set_model(id, name, function()
					chat.send_text("Continue.")
				end)
			end)
		end)
	end
	for _, q in ipairs(a.queued or {}) do
		add("Cancel queued: " .. first(q), function()
			post("/unqueue", { ID = s.id, Prompt = q })
		end)
	end
	for _, q in ipairs(a.failed or {}) do
		add("Send again: " .. first(q), function()
			post("/retry", { ID = s.id, Prompt = q })
		end)
		add("Delete: " .. first(q), function()
			post("/unqueue", { ID = s.id, Prompt = q })
		end)
	end
	if a.status == "working" or a.status == "waiting" then
		add("Stop the turn", chat.stop)
	end
	for _, url in ipairs(a.links or {}) do
		add("Open " .. link(url), function()
			local _, err = vim.ui.open(url)
			if err then
				vim.fn.setreg("+", url)
				vim.notify("handy: copied " .. url)
			end
		end)
	end
	if #(a.links or {}) > 0 then
		add("Remove a link…", function()
			pick.select(a.links, { prompt = "Stop tracking", format_item = link }, function(url)
				if url then
					post("/unlink", { ID = s.id, URL = url })
				end
			end)
		end)
	end
	if a.status and a.status ~= "closed" then
		add("Close session", function()
			post("/close", { ID = s.id })
		end)
	end
	if #items == 0 then
		return vim.notify("handy: nothing to do here")
	end
	pick.select(items, {
		prompt = "Session",
		format_item = function(i)
			return i.label
		end,
	}, function(i)
		if i then
			vim.schedule(i.run)
		end
	end)
end

return M
