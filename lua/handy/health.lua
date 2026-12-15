--[[ handy/health.lua
-- :checkhealth handy: what handy.nvim needs, and what this machine's agentd suggests
-- setting up (its /setup), each with the command that fixes it.
--]]

local api = require("handy.api")

local M = {}

local install = "go install github.com/yashanand1910/handy/agentd@latest && agentd setup"

-- get(path) -> data, err: a request to this machine's agentd, waited for
local function get(path)
	local done, res, err, code = false, nil, nil, nil
	api.request(nil, "GET", path, nil, function(e, d, c)
		done, res, err, code = true, d, e, c
	end)
	vim.wait(10000, function()
		return done
	end, 50)
	if not done then
		return nil, "no answer in 10 s", nil
	end
	return res, err, code
end

function M.check()
	local h = vim.health
	h.start("handy.nvim")
	if vim.fn.has("nvim-0.10") == 1 then
		h.ok("Neovim " .. tostring(vim.version()))
	else
		h.error("Neovim 0.10 or newer is needed (vim.system)")
	end
	if vim.fn.executable("curl") == 1 then
		h.ok("curl")
	else
		h.error("curl is missing", { "Install curl with your package manager" })
	end
	if pcall(require, "telescope.pickers") then
		h.ok("Telescope: pickers use it")
	else
		h.info("Telescope isn't installed: pickers use vim.ui.select")
	end

	h.start("agentd")
	if not api.token then
		return h.error("No token in " .. api.token_file, {
			"Install and set up agentd on this machine: " .. install,
			"Or point setup({ token_file = ... }) at its token",
		})
	end
	h.ok("Token in " .. api.token_file)
	local _, err = get("/ping")
	if err then
		return h.error("agentd isn't answering at " .. api.url .. ": " .. err, {
			"Start it (systemctl --user start agentd), or install it: " .. install,
			"Or point setup({ url = ... }) at it",
		})
	end
	h.ok("agentd at " .. api.url .. " (" .. api.here .. ")")

	h.start("agentd setup")
	local setup, serr, code = get("/setup")
	if serr then
		if code == 404 then
			return h.info("This agentd predates /setup: update it for suggestions (" .. install .. ")")
		end
		return h.warn("/setup: " .. serr)
	end
	local names = vim.tbl_keys(setup.features or {})
	table.sort(names)
	for _, name in ipairs(names) do
		if setup.features[name] then
			h.ok(name)
		end
	end
	local suggestions = setup.suggestions or {}
	if #suggestions == 0 then
		return h.ok("Nothing left to set up")
	end
	for _, s in ipairs(suggestions) do
		h.warn(s.title .. ((s.detail or "") ~= "" and (": " .. s.detail) or ""), (s.fix or "") ~= "" and { s.fix } or nil)
	end
end

return M
