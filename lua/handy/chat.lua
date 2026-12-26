--[[ handy/chat.lua
-- The chat pane: a session's transcript on the right (a plain buffer: search it, yank from
-- it), and an input below it. The session runs in agentd, not here: closing the pane or
-- nvim leaves it working, and the app shows the same chat.
--]]

local api = require("handy.api")
local drafts = require("handy.drafts")
local status = require("handy.status")

local M = {}

local ns = vim.api.nvim_create_namespace("handy")
local ns_tail = vim.api.nvim_create_namespace("handy_tail")
local ns_step = vim.api.nvim_create_namespace("handy_step")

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
	tail_rows = 0, -- what's under the last line: todos, background tasks, the queue
	run = nil, -- { first, last } rows of the steps in a row at the end, to fold once it's over
	timer = nil, -- ticks the status line's clock while something is timed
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

-- The session as its machine reports it
function M.agent()
	return S.agent or {}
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

local function scratch(name, filetype)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(buf, name)
	vim.bo[buf].filetype = filetype
	vim.bo[buf].swapfile = false
	-- What a wrapped line indents under: list markers, quotes, tool steps and errors
	vim.bo[buf].formatlistpat = [[^\s*\(\d\+[.)]\|[-*+>]\|✓\|󰀦\)\s\+]]
	return buf
end

local function ensure_bufs()
	if not (S.chat_buf and vim.api.nvim_buf_is_valid(S.chat_buf)) then
		S.chat_buf = scratch("handy://chat", "handy")
		vim.bo[S.chat_buf].modifiable = false
		pcall(vim.treesitter.start, S.chat_buf, "markdown")
		no_conceal_lines(S.chat_buf)
		M.keys(S.chat_buf)
	end
	if not (S.input_buf and vim.api.nvim_buf_is_valid(S.input_buf)) then
		-- Its own filetype: markdown renderers set up for the chat leave what you type alone
		S.input_buf = scratch("handy://input", "handyinput")
		pcall(vim.treesitter.start, S.input_buf, "markdown")
		M.keys(S.input_buf)
		vim.api.nvim_buf_attach(S.input_buf, false, {
			on_lines = function()
				vim.schedule(function()
					M.fit_input()
					drafts.changed()
				end)
			end,
		})
	end
end

-- Below this many columns there's no room for both: whichever of the pane and the code
-- you're in gets the screen
local NARROW = 100

local function in_pane()
	local w = vim.api.nvim_get_current_win()
	return w == S.chat_win or w == S.input_win
end

-- The input is as tall as its text: one row when empty, up to the whole column but for a few
-- rows of chat. The status line above it, when there is one, takes a row of its own.
function M.fit_input()
	if not (valid(S.input_win) and valid(S.chat_win)) then
		return
	end
	-- Out of the way on a narrow screen it's a column wide, which would wrap a letter a line
	if vim.o.columns < NARROW and not in_pane() then
		return
	end
	local h = vim.api.nvim_win_text_height(S.input_win, {}).all
	local bar = vim.wo[S.input_win].winbar ~= "" and 1 or 0
	local room = vim.api.nvim_win_get_height(S.chat_win) + vim.api.nvim_win_get_height(S.input_win)
	local height = math.max(1, math.min(h, room - 4 - bar))
	vim.api.nvim_win_set_height(S.input_win, height + bar)
	-- It all fits: show it from the first line (nvim scrolled before the window grew)
	if h <= height then
		vim.api.nvim_win_call(S.input_win, function()
			vim.fn.winrestview({ topline = 1 })
		end)
	end
end

-- Put back the user's smallest window width, which a narrow screen needs at 0
local function restore_minwidth()
	if S.winminwidth then
		vim.o.winminwidth, S.winminwidth = S.winminwidth, nil
	end
end

-- The pane takes 40% of the screen, at least 60 columns while that leaves half for the code. On a narrow one it's all of it while
-- you're in the pane, and out of the way while you're in the code
local function fit_width()
	S.columns = vim.o.columns
	local width = math.floor(math.max(vim.o.columns * 0.4, math.min(60, vim.o.columns * 0.5)))
	if vim.o.columns < NARROW then
		-- 0 lets the side you're not in vanish, rather than leave a column of letters
		S.winminwidth = S.winminwidth or vim.o.winminwidth
		vim.o.winminwidth = 0
		width = in_pane() and vim.o.columns or 0
	else
		restore_minwidth()
		if S.unzoom then
			width = vim.o.columns
		end
	end
	vim.api.nvim_win_set_width(S.chat_win, width)
end

local following, to_end -- the chat's place in the transcript, further down

-- Moving between the pane and the code on a narrow screen (a float over them moves neither)
local function follow_focus()
	if not (valid(S.chat_win) and vim.o.columns < NARROW) then
		return
	end
	if vim.api.nvim_win_get_tabpage(S.chat_win) ~= vim.api.nvim_get_current_tabpage() then
		return
	end
	if vim.api.nvim_win_get_config(0).relative ~= "" then
		return
	end
	local hidden = vim.api.nvim_win_get_width(S.chat_win) == 0
	fit_width()
	if in_pane() then
		M.fit_input()
		-- Hidden, the chat lost its place: back to the end if that's where you were
		if hidden and following() then
			vim.api.nvim_win_call(S.chat_win, function()
				vim.cmd("normal! Gzb")
			end)
			to_end(true)
		end
	else
		vim.cmd("wincmd =") -- the code windows the pane had squeezed
	end
end

-- After the screen changed size (nvim leaves the pane as wide as it was, and lays out other
-- tabs only once they're entered)
local function refit()
	if valid(S.chat_win) and vim.api.nvim_win_get_tabpage(S.chat_win) == vim.api.nvim_get_current_tabpage() then
		if S.columns ~= vim.o.columns then
			fit_width()
		end
		M.fit_input()
	end
end

local function open_windows()
	ensure_bufs()
	if valid(S.chat_win) then
		return
	end
	vim.cmd("botright vsplit")
	S.chat_win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(S.chat_win, S.chat_buf)
	fit_width()
	vim.cmd("belowright split")
	S.input_win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(S.input_win, S.input_buf)
	for _, win in ipairs({ S.chat_win, S.input_win }) do
		local wo = vim.wo[win]
		wo.wrap, wo.linebreak, wo.number, wo.relativenumber = true, true, false, false
		-- Wrapped lines stay under their indent or list item, with no marker
		wo.breakindent, wo.breakindentopt, wo.showbreak = true, "list:-1", "NONE"
		-- An empty fold column is the margin, painted like the rest (a colour of its own
		-- shows as a bar, above all with a transparent background)
		wo.winhighlight = "FoldColumn:Normal"
		wo.signcolumn, wo.foldcolumn, wo.foldmethod, wo.foldenable = "no", "1", "manual", false
		wo.winfixwidth, wo.spell, wo.list = true, false, false
		vim.api.nvim_win_call(win, function()
			vim.opt_local.fillchars:append({ eob = " " })
		end)
	end
	vim.wo[S.chat_win].conceallevel = 2
	-- Finished steps fold into one line, as in the app
	vim.wo[S.chat_win].foldenable, vim.wo[S.chat_win].foldtext = true, "v:lua.require'handy.chat'.foldtext()"
	vim.api.nvim_win_call(S.chat_win, function()
		vim.opt_local.fillchars:append({ fold = " ", foldopen = " ", foldclose = " ", foldsep = " " })
	end)
	vim.wo[S.input_win].conceallevel, vim.wo[S.input_win].scrolloff = 0, 0
	vim.wo[S.input_win].winfixheight, vim.wo[S.input_win].winbar = true, ""
	M.fit_input()
	local group = vim.api.nvim_create_augroup("handy_pane", { clear = true })
	vim.api.nvim_create_autocmd({ "VimResized", "TabEnter" }, {
		group = group,
		callback = function()
			vim.schedule(refit)
		end,
	})
	vim.api.nvim_create_autocmd("WinEnter", {
		group = group,
		callback = function()
			vim.schedule(follow_focus)
		end,
	})
	-- Zooming and resizing change how the input's lines wrap
	vim.api.nvim_create_autocmd("WinResized", {
		group = group,
		callback = function()
			vim.schedule(M.fit_input)
		end,
	})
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
	drafts.flush()
	if S.timer then
		S.timer:stop()
		S.timer:close()
		S.timer = nil
	end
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
	restore_minwidth()
	S.chat_win, S.input_win, S.unzoom = nil, nil, nil
end

-- The pane to the full width of the screen, and back: <C-l> from the code moves into the
-- pane, and <C-l> again in it zooms it (on a narrow screen it has the width already)
function M.zoom()
	if not valid(S.chat_win) or vim.o.columns < NARROW then
		return
	end
	local was = S.unzoom
	if was then
		S.unzoom = nil
		if was.columns == vim.o.columns and was.lines == vim.o.lines then
			vim.cmd(was.windows)
		else -- the screen changed while zoomed: the old sizes don't fit it
			vim.cmd("wincmd =")
			fit_width()
		end
	else
		S.unzoom = { windows = vim.fn.winrestcmd(), columns = vim.o.columns, lines = vim.o.lines }
		vim.api.nvim_win_set_width(S.chat_win, vim.o.columns)
	end
end

-- --- the transcript ---

local function set_lines(first, last, lines)
	vim.bo[S.chat_buf].modifiable = true
	vim.api.nvim_buf_set_lines(S.chat_buf, first, last, false, lines)
	vim.bo[S.chat_buf].modifiable = false
	-- Markdown renderers redraw on changes to the current buffer only, and you're usually in
	-- the input
	if valid(S.chat_win) then
		vim.api.nvim_exec_autocmds("TextChanged", { buffer = S.chat_buf, modeline = false })
	end
end

-- Follow the end while you're at it (or not in the chat); stay put if you scrolled up
function following()
	if not valid(S.chat_win) then
		return false
	end
	if vim.api.nvim_get_current_win() ~= S.chat_win then
		return true
	end
	return vim.api.nvim_win_get_cursor(S.chat_win)[1] >= vim.api.nvim_buf_line_count(S.chat_buf) - 1
end

function to_end(follow)
	if follow and valid(S.chat_win) then
		vim.api.nvim_win_set_cursor(S.chat_win, { vim.api.nvim_buf_line_count(S.chat_buf), 0 })
		-- What hangs below the last line: scroll it into view, once the chat fills the window
		if S.tail_rows > 0 then
			vim.api.nvim_win_call(S.chat_win, function()
				vim.cmd("normal! zb")
				local shown = vim.api.nvim_win_text_height(S.chat_win, { start_row = vim.fn.line("w0") - 1 }).all
				local over = shown - vim.fn.getwininfo(S.chat_win)[1].height
				if over > 0 then
					vim.cmd("normal! " .. over .. "\5")
				end
			end)
		end
	end
end

local function split(text)
	return vim.split(text or "", "\n", { plain = true })
end

-- s as inline code, so markdown leaves a tool step's ~, * and _ alone
local function code(s)
	local longest = 0
	for run in s:gmatch("`+") do
		longest = math.max(longest, #run)
	end
	local fence = string.rep("`", longest + 1)
	local pad = (s:sub(1, 1) == "`" or s:sub(-1) == "`") and " " or ""
	return fence .. pad .. s .. pad .. fence
end

-- A line of yours that is an uploaded photo's path, as a markdown image of it (drawn
-- where nvim draws images). One on another machine is fetched first.
local function photo(line)
	local path, name = line:match("^%s*(/%S+/%.local/state/agentd/uploads/(photo%-[%w_.%-]+%.jpg))%s*$")
	if not path then
		return
	end
	local s = S.session
	if s and s.machine ~= api.here then
		local dir = vim.fn.stdpath("cache") .. "/handy"
		vim.fn.mkdir(dir, "p")
		path = dir .. "/" .. name
		if vim.fn.filereadable(path) == 0 then
			api.download(s.machine, "/uploads/" .. name, path, function(err)
				if not err and S.chat_buf and vim.api.nvim_buf_is_valid(S.chat_buf) and valid(S.chat_win) then
					vim.api.nvim_exec_autocmds("TextChanged", { buffer = S.chat_buf, modeline = false })
				end
			end)
		end
	end
	return "![Photo](" .. path .. ")"
end

-- A message's lines: yours as a quote under your name, replies as they are, tool steps as
-- one dim line each, ticked. marks: line -> { dim = true } or the whole line's highlight
local function message_lines(m, prev)
	local out, marks = {}, {}
	if m.role == "user" then
		if prev ~= "user" then
			table.insert(out, "")
		end
		table.insert(out, "> **You**" .. (m.at and ("  " .. os.date("%H:%M", m.at)) or ""))
		for _, l in ipairs(split(m.text)) do
			table.insert(out, l == "" and ">" or "> " .. (photo(l) or l))
		end
		table.insert(out, "")
	elseif m.role == "tool" then
		if prev == "assistant" then
			table.insert(out, "")
		end
		table.insert(out, "  ✓ " .. code(split(m.text)[1]))
		marks[#out] = { tool = true }
	elseif m.role == "error" then
		table.insert(out, "")
		table.insert(out, "  󰀦 " .. code(split(m.text)[1]))
		marks[#out] = { hl = "HandyPaused" }
	else
		if prev == "tool" or prev == "assistant" or prev == "error" then
			table.insert(out, "")
		end
		vim.list_extend(out, split(m.text))
	end
	return out, marks
end

-- A folded run of steps: how many, and the last one
function M.foldtext()
	local last = vim.fn.getline(vim.v.foldend):gsub("^%s*✓ ", ""):gsub("^`+%s?", ""):gsub("%s?`+$", "")
	return {
		{ "  ✓ ", "HandyDone" },
		{ (vim.v.foldend - vim.v.foldstart + 1) .. " steps · " .. last, "Comment" },
	}
end

local function add_messages(msgs, reset)
	local follow = following()
	if reset then
		set_lines(0, -1, {})
		vim.api.nvim_buf_clear_namespace(S.chat_buf, ns, 0, -1)
		S.msg_end, S.last_role, S.run = 0, nil, nil
		if valid(S.chat_win) then
			vim.api.nvim_win_call(S.chat_win, function()
				vim.cmd("normal! zE")
			end)
		end
	end
	local lines, marks, folds = {}, {}, {}
	for _, m in ipairs(msgs) do
		local l, found = message_lines(m, S.last_role)
		if S.msg_end == 0 and #lines == 0 and l[1] == "" then
			table.remove(l, 1)
			local shifted = {}
			for i, mark in pairs(found) do
				shifted[i - 1] = mark
			end
			found = shifted
		end
		for i, mark in pairs(found) do
			marks[#lines + i] = mark
		end
		vim.list_extend(lines, l)
		local row = S.msg_end + #lines - 1
		if m.role == "tool" then
			S.run = { S.run and S.run[1] or row, row }
		elseif S.run then
			-- the run is over: nothing more joins it
			if S.run[2] > S.run[1] then
				table.insert(folds, S.run)
			end
			S.run = nil
		end
		S.last_role = m.role
		S.after = m.id
	end
	-- Into the message region; the reply being written (if any) is redrawn after it
	set_lines(S.msg_end, -1, lines)
	for i, mark in pairs(marks) do
		local row = S.msg_end + i - 1
		vim.api.nvim_buf_set_extmark(S.chat_buf, ns, row, 0, { end_row = row + 1, hl_group = mark.hl or "Comment" })
		if mark.tool then -- the green tick
			vim.api.nvim_buf_set_extmark(S.chat_buf, ns, row, 2, { end_col = 2 + #"✓", hl_group = "HandyDone", priority = 4500 })
		end
	end
	S.msg_end = S.msg_end + #lines
	M.set_live(S.live, true)
	if valid(S.chat_win) then
		vim.api.nvim_win_call(S.chat_win, function()
			for _, f in ipairs(folds) do
				vim.cmd((f[1] + 1) .. "," .. (f[2] + 1) .. "fold")
			end
		end)
	end
	to_end(follow)
end

-- While the turn is on its latest step, that step's line stands out from the finished ones
local function mark_step()
	vim.api.nvim_buf_clear_namespace(S.chat_buf, ns_step, 0, -1)
	local a = S.agent or {}
	if S.last_role ~= "tool" or S.live ~= "" or not (a.status == "working" or a.status == "waiting") then
		return
	end
	local kind = status.of(a)
	local row = S.msg_end - 1
	vim.api.nvim_buf_set_extmark(S.chat_buf, ns_step, row, 0, { end_row = row + 1, hl_group = kind.hl, priority = 5000 })
	-- over the step's tick
	vim.api.nvim_buf_set_extmark(S.chat_buf, ns_step, row, 2, { virt_text = { { kind.icon, kind.hl } }, virt_text_pos = "overlay" })
end

local todo_marks = {
	completed = { "✓ ", "HandyDone", "Comment" },
	in_progress = { "● ", "HandyActive", "Normal" },
	pending = { "○ ", "Comment", "Comment" },
}

-- Under the chat: the todos, the background tasks (when the status line can only count
-- them), replies waiting for the turn to end, and ones that never arrived
local function show_tail()
	vim.api.nvim_buf_clear_namespace(S.chat_buf, ns_tail, 0, -1)
	local a = S.agent or {}
	local virt = {}
	for _, t in ipairs(status.todos(a) or {}) do
		local mark = todo_marks[t.status] or todo_marks.pending
		table.insert(virt, { { "  " .. mark[1], mark[2] }, { t.text, mark[3] } })
	end
	if a.background and #a.background > 1 then
		for _, b in ipairs(a.background) do
			table.insert(virt, { { "  ◐ ", "HandyActive" }, { b, "Comment" } })
		end
	end
	for _, q in ipairs(a.queued or {}) do
		table.insert(virt, { { "  󰔟 ", "HandyActive" }, { "queued: " .. split(q)[1], "Comment" } })
	end
	for _, q in ipairs(a.failed or {}) do
		table.insert(virt, { { "  󰅚 didn't arrive: " .. split(q)[1], "HandyPaused" } })
	end
	S.tail_rows = #virt
	if #virt > 0 then
		table.insert(virt, 1, { { "" } })
		S.tail_rows = #virt
		local last = math.max(0, vim.api.nvim_buf_line_count(S.chat_buf) - 1)
		vim.api.nvim_buf_set_extmark(S.chat_buf, ns_tail, last, 0, { virt_lines = virt })
	end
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
		if S.last_role == "tool" or S.last_role == "assistant" then
			table.insert(lines, 1, "")
		end
	end
	set_lines(S.msg_end, -1, lines)
	mark_step()
	show_tail()
	to_end(follow)
end

-- --- the session's state: title, status line, permission prompts ---

local function esc(s)
	return (s or ""):gsub("%%", "%%%%")
end

local function cut(text, room)
	text = text:gsub("\n", " ")
	if vim.fn.strdisplaywidth(text) <= room then
		return text
	end
	return room > 1 and vim.fn.strcharpart(text, 0, room - 1) .. "…" or ""
end

function M.winbar()
	if not valid(S.chat_win) then
		return
	end
	local s, a = S.session, S.agent or {}
	local kind = status.of(a)
	local model = a.model or ""
	if S.chosen and (a.modelId == S.chosen.id or not s.id) then
		model = S.chosen.name
	end
	local right = model
		.. ((a.effort and a.effort ~= "") and (" · " .. a.effort) or "")
		.. (s.machine ~= api.here and (" · " .. s.machine) or "")
		.. (a.status == "closed" and " · closed" or "")
	local title = a.title or a.prompt or s.title or (s.id and vim.fn.fnamemodify(s.dir or "", ":t")) or "New chat"
	title = cut(title, vim.api.nvim_win_get_width(S.chat_win) - vim.fn.strdisplaywidth(right) - 8)
	vim.wo[S.chat_win].winbar = "%#" .. (kind.hl or "Comment") .. "#" .. kind.icon .. " %#Normal#" .. esc(title)
		.. "%#Comment#%=  " .. esc(right) .. " "
end

-- The app's strip above its input: there only while there's something to say
function M.status_line()
	if not (valid(S.input_win) and valid(S.chat_win)) then
		return
	end
	local line = status.line(S.agent)
	local bar = ""
	if line then
		local room = vim.api.nvim_win_get_width(S.input_win)
			- vim.fn.strdisplaywidth(line.label .. line.right) - 10
		local detail = line.detail ~= "" and cut(line.detail, room) or ""
		bar = " %#" .. line.hl .. "#" .. line.icon .. " " .. line.label .. "%#Comment#"
			.. (detail ~= "" and " · " .. esc(detail) or "")
			.. "%=" .. esc(line.right) .. " "
	end
	if vim.wo[S.input_win].winbar ~= bar then
		local had = vim.wo[S.input_win].winbar ~= ""
		vim.wo[S.input_win].winbar = bar
		if had ~= (bar ~= "") then
			M.fit_input()
		end
	end
	local ticking = line and line.ticking
	if ticking and not S.timer then
		S.timer = vim.uv.new_timer()
		S.timer:start(1000, 1000, vim.schedule_wrap(M.status_line))
	elseif not ticking and S.timer then
		S.timer:stop()
		S.timer:close()
		S.timer = nil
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
	-- An nvim Jump in started goes when the session it shows closes (not if it never ran while
	-- we watched: someone may be about to resume it), unless it holds unsaved edits
	if M.jumped then
		if found and found.status ~= "closed" then
			S.session.seen = true
		elseif S.session.seen then
			vim.schedule(function()
				vim.cmd("silent! confirm qall")
			end)
		end
	end
	M.winbar()
	M.status_line()
	mark_step()
	local follow, rows = following(), S.tail_rows
	show_tail()
	if S.tail_rows ~= rows then
		to_end(follow)
	end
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
			elseif active() and name == "drafts" then
				drafts.receive(s.machine, data)
			end
		end, function()
			if active() then
				vim.defer_fn(state, 2000)
			end
		end)
	end
	messages()
	if streams.state then
		streams.state:kill(15) -- a new chat's, which only listened for its draft
	end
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
	if S.session ~= session then
		S.chosen = nil
	end
	S.session, S.after, S.agent, S.asked, S.live = session, nil, nil, nil, ""
	M.jumped = M.jumped or session.jump
	M.last = session
	open_windows()
	add_messages({}, true)
	M.winbar()
	M.status_line()
	drafts.use(S.input_buf, session.machine, session.id or ("new:" .. session.machine .. session.dir))
	if session.id then
		follow_session()
	else
		set_lines(0, -1, { "New chat in " .. vim.fn.fnamemodify(session.dir, ":~"), "" })
		vim.api.nvim_buf_set_extmark(S.chat_buf, ns, 0, 0, { end_row = 1, hl_group = "Comment" })
		local streams = S.streams
		local function listen()
			if S.streams ~= streams or session.id then
				return
			end
			streams.state = api.stream(session.machine, "/events", function(name, data)
				if S.streams == streams and name == "drafts" then
					drafts.receive(session.machine, data)
				end
			end, function()
				vim.defer_fn(listen, 2000)
			end)
		end
		listen()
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

-- send_text(text, on_fail(err)): a message to the session, or a new chat's first
function M.send_text(text, on_fail)
	local s = S.session
	if not s then
		return
	end
	local function failed(what, err)
		if err then
			if on_fail then
				on_fail(err)
			end
			vim.notify("handy: " .. what .. ": " .. err, vim.log.levels.ERROR)
		end
	end
	if s.id then
		return api.request(s.machine, "POST", "/send", { ID = s.id, Prompt = text }, function(err)
			failed("send", err)
		end)
	end
	-- A new chat: agentd starts the session with this as its first message
	set_lines(0, -1, { "Starting…" })
	api.request(s.machine, "POST", "/new", { Repo = s.dir, Prompt = text, Model = s.model }, function(err, data)
		if err or not (data and data.id) then
			set_lines(0, -1, { "New chat in " .. vim.fn.fnamemodify(s.dir, ":~"), "" })
			return failed("new chat", err or "no session id")
		end
		if S.session == s then
			s.id = data.id
			drafts.moved(s.id)
			M.last = s
			add_messages({}, true)
			follow_session()
		end
	end)
end

function M.send()
	if not S.session then
		return
	end
	local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(S.input_buf, 0, -1, false), "\n"))
	if text == "" then
		return
	end
	vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, {})
	M.send_text(text, function()
		if vim.trim(table.concat(vim.api.nvim_buf_get_lines(S.input_buf, 0, -1, false), "")) == "" then
			vim.api.nvim_buf_set_lines(S.input_buf, 0, -1, false, split(text)) -- not lost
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

--- set_model(id, name, done): the session's model from its next turn (a new chat starts on it)
function M.set_model(model, name, done)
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
		elseif done then
			done()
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
		-- With nothing typed, <CR> is the session's menu, as it is in the chat
		map("n", "<CR>", function()
			if vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "")) == "" then
				return require("handy.actions").open()
			end
			M.send()
		end, "Send")
	else
		map("n", "<CR>", function()
			if vim.fn.foldclosed(".") > 0 or vim.fn.foldlevel(".") > 0 then
				return vim.cmd("normal! za")
			end
			require("handy.actions").open()
		end, "Unfold steps, else the session's menu")
	end
	map({ "n", "i", "x", "s" }, "<C-s>", function()
		if vim.fn.mode() == "i" then
			vim.cmd("stopinsert")
		elseif vim.fn.mode() ~= "n" then
			vim.cmd.normal({ args = { "\27" }, bang = true }) -- leave visual or select
		end
		M.send()
	end, "Send")
	map("n", "<C-c>", M.stop, "Stop the turn")
	map({ "n", "i" }, "<C-l>", M.zoom, "Zoom the pane (again: back)")
	map("n", "q", M.close, "Close the chat (the session keeps running)")
end

return M
