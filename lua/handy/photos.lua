--[[ handy/photos.lua
-- Pictures for a message: the clipboard's, where nvim has a desktop clipboard to ask (not
-- over SSH), else a file.
--]]

local M = {}

local readers = {
	{ "wl-paste", "--type", "image/png" },
	{ "xclip", "-selection", "clipboard", "-t", "image/png", "-o" },
	{ "pngpaste", "-" },
}

-- The clipboard's picture, written to a file
local function clipboard()
	for _, cmd in ipairs(readers) do
		if vim.fn.executable(cmd[1]) == 1 then
			local r = vim.system(cmd):wait(3000)
			if r.code == 0 and vim.startswith(r.stdout or "", "\137PNG") then
				local file = vim.fn.tempname() .. ".png"
				local f = assert(io.open(file, "wb"))
				f:write(r.stdout)
				f:close()
				return file
			end
		end
	end
end

--- pick(file|nil, cb(file)): the given file, else the clipboard's picture, else ask
function M.pick(file, cb)
	local function check(path)
		if not path or path == "" then
			return
		end
		path = vim.fn.fnamemodify(vim.fn.expand(vim.trim(path)), ":p")
		if vim.fn.filereadable(path) == 0 then
			return vim.notify("handy: no such file: " .. path, vim.log.levels.ERROR)
		end
		cb(path)
	end
	file = file or clipboard()
	if file then
		return check(file)
	end
	vim.ui.input({ prompt = "Photo file (no picture on the clipboard): ", completion = "file" }, check)
end

return M
