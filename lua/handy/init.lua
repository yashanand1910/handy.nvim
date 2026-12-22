--[[ handy.nvim
-- Your Claude Code sessions in nvim. agentd runs them (one host per session); this is a
-- window onto them, like the Handy app: the same chats, live, on any machine.
--
-- Keys (setup({ keys = true }) sets them; or map the functions yourself):
--   <leader>aa   open a new chat, or bring back the one you had; in visual mode: ask about the selection
--   <leader>an   new chat where you're editing (visual: about the selection)
--   <leader>al   every session on every machine
--   <leader>am   the chat's model, from the next turn     <leader>ae   its effort (any model)
--   <leader>ab   add this file to the message      <leader>ad   add this file's diagnostics
--   <leader>ap   add a photo (the clipboard's, else a file)
--   <leader>ax   stop the turn
--   <leader>ar   review the last turn's edits (<leader>aR: the whole session's), and undo them
--
-- In the pane: <C-s> (any mode) or <CR> (normal mode, in the input) sends, <CR> in the chat
-- (or in an empty input) opens the session's menu or unfolds steps, <C-c> stops, q closes
-- the pane (the session keeps running). :Handy open <id> [machine] opens a session by id (the app's Jump in).
--]]

local api = require("handy.api")
local chat = require("handy.chat")
local pick = require("handy.pick")
local status = require("handy.status")

local M = {}

-- Where you're editing: the current file's git root, else nvim's directory
local function here()
	local file = vim.api.nvim_buf_get_name(0)
	local start = (file ~= "" and not file:match("^%a+://")) and vim.fs.dirname(file) or vim.fn.getcwd()
	local root = vim.fs.root(start, ".git")
	return root or vim.fn.getcwd()
end

-- A file's path as the session sees it: relative to its directory when inside it
local function rel(path, dir)
	if dir and vim.startswith(path, dir .. "/") then
		return path:sub(#dir + 2)
	end
	return vim.fn.fnamemodify(path, ":~")
end

function M.new(dir)
	chat.open({ machine = api.here, dir = dir or here() })
end

function M.open(id, machine)
	chat.open({ machine = machine or api.here, id = id })
end

function M.pick()
	pick.sessions(here(), chat.open)
end

-- Back to the chat you had, else a new one here. One you never sent from is nothing to go
-- back to from another project
local function reopen()
	local last = chat.last
	if last and (last.id or last.dir == here()) then
		return chat.open(last)
	end
	M.new()
end

-- Show the chat, or close it if it's open
function M.toggle()
	if chat.is_open() then
		return chat.close()
	end
	reopen()
end

function M.effort()
	local cur = chat.effort()
	pick.select({ "low", "medium", "high", "xhigh", "max" }, {
		prompt = "Effort from the next turn (any model)",
		format_item = function(e)
			return (e == cur and "✓ " or "  ") .. e
		end,
	}, function(e)
		if e then
			chat.set_effort(e)
		end
	end)
end

function M.model()
	local s = chat.session()
	if not s then
		return vim.notify("handy: open a chat first", vim.log.levels.WARN)
	end
	pick.models(s.machine, chat.model(), chat.set_model)
end

-- Make sure a chat is open (the one you had, or a new one here), then run f
local function with_chat(f, fresh)
	if fresh then
		M.new()
	elseif not chat.is_open() then
		reopen()
	end
	f()
end

-- The visual selection, as a reference the session can read: path, lines, and the code
local function selection()
	local file = vim.api.nvim_buf_get_name(0)
	local a, b = vim.fn.line("v"), vim.fn.line(".")
	if a > b then
		a, b = b, a
	end
	local lines = vim.api.nvim_buf_get_lines(0, a - 1, b, false)
	local ft = vim.bo.filetype
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
	return function()
		local s = chat.session()
		local where = file ~= "" and string.format("`%s` lines %d-%d:", rel(file, s and s.dir), a, b)
			or string.format("Lines %d-%d:", a, b)
		return where .. "\n```" .. ft .. "\n" .. table.concat(lines, "\n") .. "\n```\n"
	end
end

function M.ask_selection(fresh)
	local text = selection()
	with_chat(function()
		chat.insert(text())
		vim.cmd("startinsert!")
	end, fresh)
end

function M.add_file()
	local file = vim.api.nvim_buf_get_name(0)
	if file == "" or file:match("^%a+://") then
		return
	end
	with_chat(function()
		local s = chat.session()
		chat.insert("`" .. rel(file, s and s.dir) .. "` ")
	end)
end

function M.add_diagnostics()
	local file = vim.api.nvim_buf_get_name(0)
	local diags = vim.diagnostic.get(0)
	if #diags == 0 then
		return vim.notify("handy: no diagnostics here")
	end
	with_chat(function()
		local s = chat.session()
		local out = { "Diagnostics in `" .. rel(file, s and s.dir) .. "`:" }
		for _, d in ipairs(diags) do
			local sev = vim.diagnostic.severity[d.severity] or "?"
			table.insert(out, string.format("- line %d (%s): %s", d.lnum + 1, sev:lower(), d.message:gsub("\n", " ")))
		end
		chat.insert(table.concat(out, "\n") .. "\n")
	end)
end

function M.add_photo(file)
	with_chat(function()
		chat.add_photo(file)
	end)
end

local commands = {
	open = function(args)
		if args[2] then
			M.open(args[2], args[3])
		else
			M.toggle()
		end
	end,
	new = function()
		M.new()
	end,
	pick = M.pick,
	model = M.model,
	effort = function()
		M.effort()
	end,
	actions = function()
		require("handy.actions").open()
	end,
	usage = function()
		require("handy.usage").open()
	end,
	photo = function(args)
		M.add_photo(args[2] and table.concat(args, " ", 2) or nil)
	end,
	stop = chat.stop,
	retry = chat.retry,
	close = chat.close,
	review = function(args)
		require("handy.review").open(args[2] == "session" and "session" or "turn")
	end,
	undo = function()
		require("handy.review").undo_all()
	end,
}

-- The keys setup({ keys = true }) maps
local keys = {
	{ "n", "<leader>aa", function() M.toggle() end, "Handy chat" },
	{ "v", "<leader>aa", function() M.ask_selection(false) end, "Handy: ask about the selection" },
	{ "n", "<leader>an", function() M.new() end, "Handy: new chat here" },
	{ "v", "<leader>an", function() M.ask_selection(true) end, "Handy: new chat about the selection" },
	{ "n", "<leader>al", function() M.pick() end, "Handy: sessions" },
	{ "n", "<leader>am", function() M.model() end, "Handy: model" },
	{ "n", "<leader>ae", function() M.effort() end, "Handy: effort" },
	{ "n", "<leader>ab", function() M.add_file() end, "Handy: add this file" },
	{ "n", "<leader>ad", function() M.add_diagnostics() end, "Handy: add diagnostics" },
	{ "n", "<leader>ap", function() M.add_photo() end, "Handy: add a photo" },
	{ "n", "<leader>ax", function() chat.stop() end, "Handy: stop" },
	{ "n", "<leader>ar", function() require("handy.review").open("turn") end, "Handy: review the last turn" },
	{ "n", "<leader>aR", function() require("handy.review").open("session") end, "Handy: review the session" },
}

--- setup({ url, token_file, keys }): url is this machine's agentd (default
-- http://127.0.0.1:7787, or $HANDY_AGENTD), token_file its token (default
-- ~/.config/agentd/token), keys = true maps the <leader>a keys above
function M.setup(opts)
	opts = opts or {}
	api.configure(opts)
	if opts.keys then
		for _, k in ipairs(keys) do
			vim.keymap.set(k[1], k[2], k[3], { desc = k[4] })
		end
	end
	vim.treesitter.language.register("markdown", "handy")
	status.highlights()
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = vim.api.nvim_create_augroup("handy_colors", { clear = true }),
		callback = status.highlights,
	})
	vim.api.nvim_create_user_command("Handy", function(o)
		local f = commands[o.fargs[1] or "open"]
		if not f then
			return vim.notify("handy: unknown command " .. o.fargs[1], vim.log.levels.ERROR)
		end
		f(o.fargs)
	end, {
		nargs = "*",
		complete = function()
			return vim.tbl_keys(commands)
		end,
	})
end

return M
