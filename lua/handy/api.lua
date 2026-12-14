--[[ handy/api.lua
-- agentd over HTTP: requests and event streams, on this machine or any other.
-- Every machine's agentd takes the same token; this one listens on 127.0.0.1:7787,
-- the others are reached through their tunnels.
--]]

local M = {}

local function read(path)
	local f = io.open(path)
	if not f then
		return nil
	end
	local s = f:read("*a")
	f:close()
	return vim.trim(s)
end

local conf = vim.env.HOME .. "/.config/agentd/"
M.token = read(conf .. "token")
M.here = read(conf .. "name") or vim.fn.hostname()
M.tmux_pane = vim.env.TMUX_PANE

local json_opts = { luanil = { object = true, array = true } }

function M.base(machine)
	if machine == nil or machine == M.here then
		return vim.env.HANDY_AGENTD or "http://127.0.0.1:7787" -- HANDY_AGENTD: a test agentd
	end
	return "https://handy-" .. machine .. ".yashanand.dev"
end

local function ready()
	if M.token then
		return true
	end
	vim.notify("handy: no agentd token in " .. conf .. "token", vim.log.levels.ERROR)
	return false
end

--- request(machine, method, path, body|nil, cb(err, data))
function M.request(machine, method, path, body, cb)
	if not ready() then
		return
	end
	local args = { "curl", "-sS", "--max-time", "30", "-X", method, "-w", "\n%{http_code}",
		"-H", "Authorization: Bearer " .. M.token }
	if body then
		vim.list_extend(args, { "-H", "Content-Type: application/json", "--data-binary", "@-" })
	end
	table.insert(args, M.base(machine) .. path)
	vim.system(args, { stdin = body and vim.json.encode(body) or nil, text = true }, function(r)
		vim.schedule(function()
			if r.code ~= 0 then
				return cb(vim.trim(r.stderr or "") ~= "" and vim.trim(r.stderr) or "can't reach " .. machine)
			end
			local text, code = (r.stdout or ""):match("^(.*)\n(%d+)$")
			code = tonumber(code)
			if not code or code >= 400 then
				return cb(vim.trim(text or r.stdout or "request failed"))
			end
			local ok, data = pcall(vim.json.decode, text, json_opts)
			cb(nil, ok and data or text)
		end)
	end)
end

--- stream(machine, path, on_event(name, data), on_exit()) -> handle with :kill()
-- Server-sent events: agentd's data is one JSON line per event.
function M.stream(machine, path, on_event, on_exit)
	if not ready() then
		return nil
	end
	local pending, name = "", "message"
	return vim.system({ "curl", "-sSN", "-H", "Authorization: Bearer " .. M.token, M.base(machine) .. path }, {
		stdout = function(_, chunk)
			if not chunk then
				return
			end
			pending = pending .. chunk
			while true do
				local i = pending:find("\n", 1, true)
				if not i then
					break
				end
				local line = pending:sub(1, i - 1):gsub("\r$", "")
				pending = pending:sub(i + 1)
				local ev = line:match("^event: (.*)")
				local data = line:match("^data: (.*)")
				if ev then
					name = ev
				elseif data then
					local n = name
					vim.schedule(function()
						local ok, obj = pcall(vim.json.decode, data, json_opts)
						if ok then
							on_event(n, obj)
						end
					end)
					name = "message"
				end
			end
		end,
	}, function()
		vim.schedule(on_exit)
	end)
end

return M
