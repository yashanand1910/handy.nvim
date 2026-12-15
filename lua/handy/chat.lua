--[[ handy/chat.lua
-- The chat pane: a session's transcript on the right (a plain buffer: search it, yank from
-- it), and an input below it. The session runs in agentd, not here: closing the pane or
-- nvim leaves it working, and the app shows the same chat.
--]]

local api = require("handy.api")

local M = {}

local ns = vim.api.nvim_create_namespace("handy")
local ns_queue = vim.api.nvim_create_namespace("handy_queue")

-- The one pane of this nvim
local S = {
	session = nil, -- { machine, id (nil until a new chat's first message), dir, model }
	chat_buf = nil,
	input_buf = nil,
	chat_win = nil,
	input_win = nil,
	streams = {}, -- the session's messages, and its machine's state
	after = nil, -- the newest message shown, to resume the stream after a drop
	msg_end = 0, -- lines holding messages; the reply being written follows them
	last_role = nil,
	live = "",
	agent = nil, -- the session as its machine reports it (status, model, queue...)
	asked = nil, -- the permission prompt already put to you
	chosen = nil, -- { id, name } of the model you switched to, named before its first reply
	unzoom = nil, -- the layout to go back to while the pane is zoomed
}

local function valid(win)
	return win and vim.api.nvim_win_is_valid(win)
end

function M.is_open()
	return valid(S.chat_win)
end

function M.session()
	return S.session
end

-- The model the session is on (or a new chat will start on)
function M.model()
	return (S.agent and S.agent.modelId) or (S.session and S.session.model)
end

-- The markdown query's conceal_lines makes every edit reparse all injections once per row
-- (quadratic): long chats would freeze while a reply streams in.
local function no_conceal_lines(buf)
	vim.schedule(function()
		local hl = vim.treesitter.highlighter.active[buf]
		if not hl or rawget(hl, "_no_conceal_line") then
			return
		end
		rawset(hl, "_conceal_line", nil)
		rawset(hl, "_no_conceal_line", true)
		setmetatable(hl, {
			__index = getmetatable(hl),
			__newindex = function(t, k, v)
				if k ~= "_conceal_line" then
					rawset(t, k, v)
				end
			end,
		})
	end)
end

local function scratch(name)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(buf, name)
	vim.bo[buf].filetype = "handy"
	vim.bo[buf].swapfile = false
	return buf
end

local function ensure_bufs()
	if not (S.chat_buf and vim.api.nvim_buf_is_valid(S.chat_buf)) then
		S.chat_buf = scratch("handy://chat")
		vim.bo[S.chat_buf].modifiable = false
		pcall(vim.treesitter.start, S.chat_buf, "markdown")
		no_conceal_lines(S.chat_buf)
		M.keys(S.chat_buf)
	end
	if not (S.input_buf and vim.api.nvim_buf_is_valid(S.input_buf)) then
		S.input_buf = scratch("handy://input")
		pcall(vim.treesitter.start, S.input_buf, "markdown")
		M.keys(S.input_buf)
		vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufEnter", "BufLeave" }, {
			buffer = S.input_buf,
			callback = function()
				vim.schedule(M.fit_input)
			end,
		})
	end
end

-- The input grows with its text, up to a third of the screen
function M.fit_input()
	if not (valid(S.input_win) and valid(S.chat_win)) then
		return
	end
	local h = vim.api.nvim_win_text_height(S.input_win, {}).all
	vim.api.nvim_win_set_height(S.input_win, math.max(1, math.min(h, math.floor(vim.o.lines / 3))))
end

local function open_windows()
	ensure_bufs()
	if valid(S.chat_win) then
		return
	end
	-- 40% of the screen, at least 60 columns while that leaves half for the code
	local width = math.floor(math.max(vim.o.columns * 0.4, math.min(60, vim.o.columns * 0.5)))
	vim.cmd("botright vsplit")
	S.chat_win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(S.chat_win, S.chat_buf)
	vim.api.nvim_win_set_width(S.chat_win, width)
	vim.cmd("belowright split")
	S.input_win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(S.input_win, S.input_buf)
	for _, win in ipairs({ S.chat_win, S.input_win }) do
		local wo = vim.wo[win]
		wo.wrap, wo.linebreak, wo.number, wo.relativenumber = true, true, false, false
		wo.signcolumn, wo.foldcolumn, wo.winfixwidth, wo.spell = "no", "0", true, false
		wo.conceallevel = 2
	end
	vim.wo[S.input_win].winbar = "%#Comment# <CR> send · <C-s> send from insert · <C-c> stop · q close"
	M.fit_input()
	local group = vim.api.nvim_create_augroup("handy_pane", { clear = true })
	vim.api.nvim_create_autocmd("WinClosed", {
		group = group,
		callback = function(ev)
			local w = tonumber(ev.match)
			if w == S.chat_win or w == S.input_win then
				vim.schedule(M.close)
			end
		end,
	})
end

-- Stop following the session and close the pane. The session keeps running in agentd.
function M.close()
	for _, h in pairs(S.streams) do
		pcall(function()
			h:kill(15)
		end)
	end
	S.streams = {}
	pcall(vim.api.nvim_del_augroup_by_name, "handy_pane")
	for _, w in ipairs({ S.input_win, S.chat_win }) do
		if valid(w) and #vim.api.nvim_list_wins() > 1 then
			vim.api.nvim_win_close(w, true)
		end
	end
	S.chat_win, S.input_win, S.unzoom = nil, nil, nil
end

-- The pane to the full width of the screen, and back: <C-l> from the code moves into the
-- pane, and <C-l> again in it zooms it
function M.zoom()
	if not valid(S.chat_win) then
		return
	end
	if S.unzoom then
		vim.cmd(S.unzoom)
		S.unzoom = nil
	else
		S.unzoom = vim.fn.winrestcmd()
		vim.api.nvim_win_set_width(S.chat_win, vim.o.columns)
	end
end

-- --- the transcript ---

local function set_lines(first, last, lines)
	vim.bo[S.chat_buf].modifiable = true
	vim.api.nvim_buf_set_lines(S.chat_buf, first, last, false, lines)
	vim.bo[S.chat_buf].modifiable = false
end

-- Follow the end while you're at it (or not in the chat); stay put if you scrolled up
local function following()
	if not valid(S.chat_win) then
		return false
	end
	if vim.api.nvim_get_current_win() ~= S.chat_win then
		return true
	end
	return vim.api.nvim_win_get_cursor(S.chat_win)[1] >= vim.api.nvim_buf_line_count(S.chat_buf) - 1
end

local function to_end(follow)
	if follow and valid(S.chat_win) then
		vim.api.nvim_win_set_cursor(S.chat_win, { vim.api.nvim_buf_line_count(S.chat_buf), 0 })
	end
end

local function split(text)
	return vim.split(text or "", "\n", { plain = true })
end

-- A message's lines: yours as a quote under your name, replies as they are, tool steps as
-- one dim line each.
local function message_lines(m, prev)
	local out, dim = {}, {}
	if m.role == "user" then
		if prev ~= "user" then
			table.insert(out, "")
		end
		table.insert(out, "> **You**" .. (m.at and ("  " .. os.date("%H:%M", m.at)) or ""))
		for _, l in ipairs(split(m.text)) do
			table.insert(out, l == "" and ">" or "> " .. l)
		end
		table.insert(out, "")
	elseif m.role == "tool" then
		if prev == "assistant" then
			table.insert(out, "")
		end
		table.insert(out, "  󰘦 " .. split(m.text)[1])
		dim[#out] = true
	else
		if prev == "tool" then
			table.insert(out, "")
		end
		vim.list_extend(out, split(m.text))
	end
	return out, dim
end

local function add_messages(msgs, reset)
	local follow = following()
	if reset then
		set_lines(0, -1, {})
		vim.api.nvim_buf_clear_namespace(S.chat_buf, ns, 0, -1)
		S.msg_end, S.last_role = 0, nil
	end
	local lines, dims = {}, {}
	for _, m in ipairs(msgs) do
		local l, d = message_lines(m, S.last_role)
		for i in pairs(d) do
			dims[#lines + i] = true
		end
		vim.list_extend(lines, l)
		S.last_role = m.role
		S.after = m.id
	end
	if S.msg_end == 0 and lines[1] == "" then
		table.remove(lines, 1)
		local shifted = {}
		for i in pairs(dims) do
			shifted[i - 1] = true
		end
		dims = shifted
	end
	-- Into the message region; the reply being written (if any) is redrawn after it
	set_lines(S.msg_end, -1, lines)
	for i in pairs(dims) do
		local row = S.msg_end + i - 1
		vim.api.nvim_buf_set_extmark(S.chat_buf, ns, row, 0, { end_row = row + 1, hl_group = "Comment", hl_eol = false })
	end
	S.msg_end = S.msg_end + #lines
	M.set_live(S.live, true)
	to_end(follow)
end

-- The reply as it's written: the lines after the messages, replaced on every update
function M.set_live(text, redraw)
	if text == S.live and not redraw then
		return
	end
	local follow = following()
	S.live = text or ""
	local lines = {}
	if S.live ~= "" then
		lines = split(S.live)
		if S.last_role == "tool" then
			table.insert(lines, 1, "")
		end
	end
	set_lines(S.msg_end, -1, lines)
	to_end(follow)
end

-- --- the session's state: status line, queue, permission prompts ---

local function esc(s)
	return (s or ""):gsub("%%", "%%%%")
end

local function age(t)
	local d = os.time() - (t or os.time())
	if d < 60 then
		return d .. "s"
	elseif d < 3600 then
		return math.floor(d / 60) .. "m"
	end
	return math.floor(d / 3600) .. "h"
end

function M.winbar()
	if not valid(S.chat_win) then
		return
	end
	local s, a = S.session, S.agent or {}
	local status = a.status or (s.id and "…" or "new chat")
	local icon = ({ working = "%#DiagnosticWarn#● ", waiting = "%#DiagnosticError#● ", idle = "%#DiagnosticOk#● " })[status]
		or "%#Comment#○ "
	local doing = ""
	if a.status ~= "idle" and a.activity then
		doing = " · " .. esc(a.activity)
	elseif a.asks and a.asks ~= "" then
		doing = " · asks: " .. esc(a.asks)
	end
	if a.since and a.since > 0 and a.status ~= "idle" then
		doing = doing .. " · " .. age(a.since)
	end
	local title = (a.title or a.prompt or vim.fn.fnamemodify(s.dir or "", ":t")):gsub("\n", " ")
	if vim.fn.strchars(title) > 48 then
		title = vim.fn.strcharpart(title, 0, 47) .. "…"
	end
	local model = a.model or ""
	if S.chosen and (a.modelId == S.chosen.id or not s.id) then
		model = S.chosen.name
	end
	vim.wo[S.chat_win].winbar = icon
		.. "%<%#Normal#"
		.. esc(title)
		.. "%#Comment#"
		.. doing
		.. "%="
		.. esc(model)
		.. ((a.effort and a.effort ~= "") and (" · " .. a.effort) or "")
		.. (s.machine ~= api.here and (" · " .. esc(s.machine)) or "")
		.. " "
end

-- Replies waiting for the turn to end, and ones that never arrived, under the chat
local function show_queue()
	vim.api.nvim_buf_clear_namespace(S.chat_buf, ns_queue, 0, -1)
	local a = S.agent or {}
	local virt = {}
	for _, q in ipairs(a.queued or {}) do
		table.insert(virt, { { "  󰔟 queued: " .. split(q)[1], "Comment" } })
	end
	for _, q in ipairs(a.failed or {}) do
		table.insert(virt, { { "  󰅚 didn't arrive: " .. split(q)[1] .. "  (:Handy retry)", "DiagnosticError" } })
	end
	if #virt > 0 then
		local last = math.max(0, vim.api.nvim_buf_line_count(S.chat_buf) - 1)
		vim.api.nvim_buf_set_extmark(S.chat_buf, ns_queue, last, 0, { virt_lines = virt })
	end
end

local function on_state(st)
	local s = S.session
	if not s or not s.id then
		return
	end
	local found
	for _, a in ipairs(st.sessions or {}) do
		if a.id == s.id then
			found = a
		end
	end
	S.agent = found or { status = "closed" }
	M.winbar()
	show_queue()
	-- A permission prompt: ask once, here, while the pane shows it
	local a = S.agent
	local key = a.status == "waiting" and a.permit and #a.permit > 0 and (a.activity or "?") or nil
	if key and key ~= S.asked then
		S.asked = key
		require("handy.pick").select(a.permit, {
			prompt = a.activity or "Allow?",
			format_item = function(c)
				return c.name
			end,
		}, function(choice)
			if choice then
				M.permit(choice.id)
			end
		end)
	elseif not key then
		S.asked = nil
	end
end

-- --- streams ---

local function follow_session()
	-- Reopening the last chat reuses its session, but close() replaces the streams.
	local s, streams = S.session, S.streams
	local function active()
		return S.streams == streams and M.is_open()
	end
	local function messages()
		if not active() then
			return
		end
		local path = "/events?session=" .. s.id .. "&after=" .. (S.after or "")
		if s.machine == api.here and api.tmux_pane then
			path = path .. "&pane=" .. vim.uri_encode(api.tmux_pane)
		end
		streams.messages = api.stream(s.machine, path, function(name, data)
			if not active() then
				return
			end
			if name == "messages" then
				add_messages(data.messages or {}, data.reset)
			elseif name == "live" then
				M.set_live(data.text)
			end
		end, function()
			if active() then
				vim.defer_fn(messages, 2000) -- dropped: pick up where it left off
			end
		end)
	end
	local function state()
		if not active() then
			return
		end
		streams.state = api.stream(s.machine, "/events", function(name, data)
			if active() and name == "state" then
				on_state(data)
			end
		end, function()
			if active() then
				vim.defer_fn(state, 2000)
			end
		end)
	end
	messages()
	state()
end

--- open({ machine, id, dir, model }): show a session (id nil: a new chat in dir)
function M.open(session)
	local same = S.session and session.id and S.session.id == session.id and S.session.machine == session.machine
	if same and M.is_open() then
		vim.api.nvim_set_current_win(S.input_win)
		return
	end
	M.close()
	S.session, S.after, S.agent, S.asked, S.live, S.chosen = session, nil, nil, nil, "", nil
	if session.id then
		M.last = session
	end
	open_windows()
	add_messages({}, true)
	M.winbar()
	if session.id then
		follow_session()
	else
		set_lines(0, -1, { "New chat in " .. vim.fn.fnamemodify(session.dir, ":~"), "" })
		vim.api.nvim_buf_set_extmark(S.chat_buf, ns, 0, 0, { end_row = 1, hl_group = "Comment" })
	end
	vim.api.nvim_set_current_win(S.input_win)
end

-- --- actions ---

local function notify_err(what)
	return function(err)
		if err then
			vim.notify("handy: " .. what .. ": " .. err, vim.log.levels.ERROR)
		end
	end
end

function M.send()
	local s = S.session
	if not s then
		return
	end
	local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(S.input_buf, 0, -1, false), "\n"))
	if text == "" then
		return
	end
	vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, {})
	local function restore(err)
		if err and vim.trim(table.concat(vim.api.nvim_buf_get_lines(S.input_buf, 0, -1, false), "")) == "" then
			vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, split(text)) -- not lost
		end
	end
	if s.id then
		api.request(s.machine, "POST", "/send", { ID = s.id, Prompt = text }, function(err)
			restore(err)
			notify_err("send")(err)
		end)
		return
	end
	-- A new chat: agentd starts the session with this as its first message
	set_lines(0, -1, { "Starting…" })
	api.request(s.machine, "POST", "/new", { Repo = s.dir, Prompt = text, Model = s.model }, function(err, data)
		if err or not (data and data.id) then
			restore(err or "no session id")
			set_lines(0, -1, { "New chat in " .. vim.fn.fnamemodify(s.dir, ":~"), "" })
			return notify_err("new chat")(err or "no session id")
		end
		if S.session == s then
			s.id = data.id
			M.last = s
			add_messages({}, true)
			follow_session()
		end
	end)
end

function M.stop()
	local s = S.session
	if s and s.id then
		api.request(s.machine, "POST", "/stop", { ID = s.id }, notify_err("stop"))
	end
end

function M.permit(option)
	local s = S.session
	if s and s.id then
		api.request(s.machine, "POST", "/permit", { ID = s.id, Option = option }, notify_err("permission"))
	end
end

function M.retry()
	local s, a = S.session, S.agent or {}
	for _, q in ipairs(a.failed or {}) do
		api.request(s.machine, "POST", "/retry", { ID = s.id, Prompt = q }, notify_err("retry"))
	end
end

--- set_model(id, name): the session's model from its next turn (a new chat starts on it)
function M.set_model(model, name)
	local s = S.session
	if not s then
		return
	end
	S.chosen = { id = model, name = name }
	if not s.id then
		s.model = model
		return M.winbar()
	end
	api.request(s.machine, "POST", "/model", { ID = s.id, Model = model }, function(err)
		notify_err("model")(err)
		if err then
			S.chosen = nil
		end
		M.winbar()
	end)
end

--- set_effort(level): how hard it thinks from the next request, for any model
function M.set_effort(level)
	local s = S.session
	if not (s and s.id) then
		return vim.notify("handy: send the first message, then set its effort", vim.log.levels.WARN)
	end
	api.request(s.machine, "POST", "/effort", { ID = s.id, Effort = level }, notify_err("effort"))
end

function M.effort()
	return S.agent and S.agent.effort
end

--- insert(text): add to the input (context from the editor), and go there to write
function M.insert(text)
	local lines = vim.api.nvim_buf_get_lines(S.input_buf, 0, -1, false)
	if #lines == 1 and lines[1] == "" then
		lines = {}
	end
	vim.list_extend(lines, split(text))
	vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, lines)
	if valid(S.input_win) then
		vim.api.nvim_set_current_win(S.input_win)
		vim.api.nvim_win_set_cursor(S.input_win, { #lines, #lines[#lines] })
		M.fit_input()
	end
end

function M.keys(buf)
	local function map(mode, lhs, fn, desc)
		vim.keymap.set(mode, lhs, fn, { buffer = buf, desc = desc, nowait = true })
	end
	if buf == S.input_buf then
		map("n", "<CR>", M.send, "Send")
		map("i", "<C-s>", function()
			vim.cmd("stopinsert")
			M.send()
		end, "Send")
	end
	map("n", "<C-c>", M.stop, "Stop the turn")
	map({ "n", "i" }, "<C-l>", M.zoom, "Zoom the pane (again: back)")
	map("n", "q", M.close, "Close the chat (the session keeps running)")
end

return M
