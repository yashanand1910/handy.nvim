--[[ handy/review.lua
-- Review what the chat's session changed: its last turn (or the whole session), one file at
-- a time, in nvim's own diff mode. Before (left, from agentd /sessions/{id}/edits) against
-- the file now (right, the real file):
--   ]c [c   next / previous change      do   undo the change under the cursor (then :w)
--   ]f [f   next / previous file        U    undo the whole file      q   close
-- :Handy undo undoes everything in the review, after asking.
--]]

local api = require("handy.api")
local chat = require("handy.chat")

local M = {}

local R -- the open review: { files, i, tab, left, right, title, mapped = { buf = true } }

local function lines_of(text)
	local l = vim.split(text or "", "\n", { plain = true })
	local eol = l[#l] == ""
	if eol then
		table.remove(l)
	end
	return l, eol
end

local function rel(path)
	return vim.fn.fnamemodify(path, ":~:.")
end

local keys -- set below

local function show(i)
	R.i = i
	local f = R.files[i]
	vim.api.nvim_set_current_tabpage(R.tab)
	vim.cmd("diffoff!")
	-- Right: the real file
	vim.api.nvim_set_current_win(R.right)
	vim.cmd.edit(vim.fn.fnameescape(f.path))
	local right_buf = vim.api.nvim_get_current_buf()
	keys(right_buf)
	-- Left: the file before, read-only
	local left_buf = vim.api.nvim_create_buf(false, true)
	vim.bo[left_buf].bufhidden = "wipe"
	local before = f.problem and { "Can't review this file: " .. f.problem .. "." } or lines_of(f.before)
	vim.api.nvim_buf_set_lines(left_buf, 0, -1, false, before)
	vim.bo[left_buf].modifiable = false
	if not f.problem then
		vim.bo[left_buf].filetype = vim.bo[right_buf].filetype
	end
	vim.api.nvim_win_set_buf(R.left, left_buf)
	keys(left_buf)
	local label = f.problem and "can't review" or (f.before == vim.NIL or f.before == nil) and "new file" or "before"
	for _, w in ipairs({ R.left, R.right }) do
		vim.wo[w][0].winhighlight = "FoldColumn:Normal" -- as in the chat: no bar down the side
	end
	vim.wo[R.left].winbar = "%#Comment# " .. label
	vim.wo[R.right].winbar = string.format(
		"%%#Normal# %d/%d %s%%#Comment#  ]c change · do undo it · ]f next file · U undo file · q close",
		i, #R.files, rel(f.path):gsub("%%", "%%%%"))
	if not f.problem then
		for _, w in ipairs({ R.left, R.right }) do
			vim.api.nvim_win_call(w, function()
				vim.cmd("diffthis")
			end)
		end
		vim.api.nvim_win_call(R.right, function()
			vim.cmd("normal! gg")
			pcall(vim.cmd, "normal! ]c")
		end)
	end
	vim.api.nvim_set_current_win(R.right)
end

function M.close()
	if not R then
		return
	end
	pcall(vim.api.nvim_del_augroup_by_name, "handy_review")
	for buf in pairs(R.mapped) do
		if vim.api.nvim_buf_is_valid(buf) then
			for _, lhs in ipairs({ "]f", "[f", "U", "q" }) do
				pcall(vim.keymap.del, "n", lhs, { buffer = buf })
			end
		end
	end
	if vim.api.nvim_tabpage_is_valid(R.tab) then
		vim.api.nvim_set_current_tabpage(R.tab)
		vim.cmd("diffoff!")
		if #vim.api.nvim_list_tabpages() > 1 then
			vim.cmd("tabclose")
		end
	end
	R = nil
end

-- Put one file back as it was before (a file the session created is deleted)
local function undo_file(f)
	if f.problem then
		return false
	end
	if f.before == nil or f.before == vim.NIL then
		os.remove(f.path)
		local b = vim.fn.bufnr(f.path)
		if b > 0 then
			pcall(vim.api.nvim_buf_delete, b, { force = true })
		end
		return true
	end
	local lines, eol = lines_of(f.before)
	local b = vim.fn.bufadd(f.path)
	vim.fn.bufload(b)
	vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
	vim.bo[b].eol, vim.bo[b].fixeol = eol, eol
	vim.api.nvim_buf_call(b, function()
		vim.cmd("silent write")
	end)
	return true
end

keys = function(buf)
	R.mapped[buf] = true
	local function map(lhs, fn, desc)
		vim.keymap.set("n", lhs, fn, { buffer = buf, desc = desc, nowait = true })
	end
	map("]f", function()
		show(R.i % #R.files + 1)
	end, "Review: next file")
	map("[f", function()
		show((R.i - 2) % #R.files + 1)
	end, "Review: previous file")
	map("U", function()
		local f = R.files[R.i]
		local new = f.before == nil or f.before == vim.NIL
		local q = new and ("Delete " .. rel(f.path) .. ", which the session created?")
			or ("Undo every change to " .. rel(f.path) .. "?")
		if vim.fn.confirm(q, "&Yes\n&No", 2) == 1 and undo_file(f) then
			table.remove(R.files, R.i)
			if #R.files == 0 then
				return M.close()
			end
			show(math.min(R.i, #R.files))
		end
	end, "Review: undo the whole file")
	map("q", M.close, "Close the review")
end

--- open(scope): "turn" (the last turn that changed files) or "session"
function M.open(scope)
	local s = chat.session() or chat.last
	if not (s and s.id) then
		return vim.notify("handy: open a chat first", vim.log.levels.WARN)
	end
	if s.machine ~= api.here then
		return vim.notify("handy: its files are on " .. s.machine .. ": review it there", vim.log.levels.WARN)
	end
	api.request(nil, "GET", "/sessions/" .. s.id .. "/edits?scope=" .. scope, nil, function(err, data)
		if err then
			return vim.notify("handy: review: " .. err, vim.log.levels.ERROR)
		end
		local files = data.files or {}
		if #files == 0 then
			return vim.notify("handy: " .. (scope == "session" and "the session hasn't" or "its turns haven't")
				.. " changed any file")
		end
		M.close()
		vim.cmd("tabnew")
		R = { files = files, tab = vim.api.nvim_get_current_tabpage(), mapped = {}, prompt = data.prompt }
		R.left = vim.api.nvim_get_current_win()
		vim.cmd("rightbelow vsplit")
		-- Before and after stay half each when the screen changes size
		vim.api.nvim_create_autocmd({ "VimResized", "TabEnter" }, {
			group = vim.api.nvim_create_augroup("handy_review", { clear = true }),
			callback = function()
				vim.schedule(function()
					if R and vim.api.nvim_get_current_tabpage() == R.tab then
						vim.cmd("wincmd =")
					end
				end)
			end,
		})
		R.right = vim.api.nvim_get_current_win()
		show(1)
		if data.prompt and data.prompt ~= "" then
			vim.notify("Reviewing the turn for: " .. vim.split(data.prompt, "\n")[1]:sub(1, 80))
		end
	end)
end

--- undo_all(): everything in the open review, after asking
function M.undo_all()
	if not R then
		return vim.notify("handy: open a review first (<leader>ar)", vim.log.levels.WARN)
	end
	local n = 0
	for _, f in ipairs(R.files) do
		if not f.problem then
			n = n + 1
		end
	end
	if vim.fn.confirm(string.format("Undo every change to %d file%s?", n, n == 1 and "" or "s"), "&Yes\n&No", 2) ~= 1 then
		return
	end
	local left = {}
	for _, f in ipairs(R.files) do
		if not undo_file(f) then
			table.insert(left, f)
		end
	end
	if #left == 0 then
		return M.close()
	end
	R.files = left
	show(1)
end

return M
