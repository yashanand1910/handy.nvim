--[[ handy/api.lua
-- agentd over HTTP: requests and event streams, on this machine or any other.
-- Every machine's agentd takes the same token; this one listens on 127.0.0.1:7787 (or
-- setup's url), the others are reached at the urls this one's /machines lists.
--]]

local M = {}

local function read(path)
	local f = io.open(path)
	if not f then
		return nil
	end
	local s = vim.trim(f:read("*a") or "")
	f:close()
	return s ~= "" and s or nil
end

local conf = vim.env.HOME .. "/.config/agentd/"
M.url = (vim.env.HANDY_AGENTD or "http://127.0.0.1:7787"):gsub("/+$", "") -- HANDY_AGENTD: a test agentd
M.token_file = conf .. "token"
M.token = read(M.token_file)
M.here = read(conf .. "name") or vim.fn.hostname()
M.tmux_pane = vim.env.TMUX_PANE

-- setup's options: url (this machine's agentd), token_file
function M.configure(opts)
	M.url = opts.url and opts.url:gsub("/+$", "") or M.url -- "x/" would ask for "x//state"
	if opts.token_file then
		M.token_file = vim.fn.expand(opts.token_file)
		M.token = read(M.token_file)
	end
end

local json_opts = { luanil = { object = true, array = true } }

-- Other machines' urls, from this machine's /machines
local urls = {}

local function hint(msg)
	if M.warned ~= msg then -- both streams retry the same failure
		M.warned = msg
		vim.notify("handy: " .. msg .. " (see :checkhealth handy)", vim.log.levels.ERROR)
	end
end

-- forget a machine's url after a failed connection: the next try asks /machines again
local function forget(machine)
	if machine and machine ~= M.here then
		urls[machine] = nil
	end
end

local function ready()
	M.token = M.token or read(M.token_file)
	if M.token then
		return true
	end
	local err = "no agentd token in " .. M.token_file
	hint(err)
	return false, err
end

-- with_base(machine, cb(base|nil)): this machine's url, else the machine's from /machines
local function with_base(machine, cb)
	if machine == nil or machine == M.here then
		return cb(M.url)
	end
	if urls[machine] then
		return cb(urls[machine])
	end
	M.machines(function()
		cb(urls[machine])
	end)
end

--- request(machine, method, path, body|nil, cb(err, data))
function M.request(machine, method, path, body, cb)
	local ok, err = ready()
	if not ok then
		return cb(err)
	end
	with_base(machine, function(base)
		if not base then
			return cb("no url for " .. machine .. ": it isn't in this agentd's /machines")
		end
		local args = { "curl", "-sS", "--max-time", "30", "-X", method, "-w", "\n%{http_code}",
			"-H", "Authorization: Bearer " .. M.token }
		if body then
			vim.list_extend(args, { "-H", "Content-Type: application/json", "--data-binary", "@-" })
		end
		table.insert(args, base .. path)
		vim.system(args, { stdin = body and vim.json.encode(body) or nil, text = true }, function(r)
			vim.schedule(function()
				if r.code ~= 0 then
					if base == M.url then
						hint("agentd isn't answering at " .. M.url)
					end
					forget(machine)
					return cb(vim.trim(r.stderr or "") ~= "" and vim.trim(r.stderr) or "can't reach " .. (machine or M.here))
				end
				local text, code = (r.stdout or ""):match("^(.*)\n(%d+)$")
				code = tonumber(code)
				if not code or code >= 400 then
					return cb(vim.trim(text or r.stdout or "request failed"), nil, code)
				end
				local ok, data = pcall(vim.json.decode, text, json_opts)
				cb(nil, ok and data or text, code)
			end)
		end)
	end)
end

-- curl to a machine's agentd, for bodies that aren't JSON
local function curl(machine, path, args, cb)
	local ok, err = ready()
	if not ok then
		return cb(err)
	end
	with_base(machine, function(base)
		if not base then
			return cb("no url for " .. machine .. ": it isn't in this agentd's /machines")
		end
		local cmd = { "curl", "-sS", "--max-time", "60", "-H", "Authorization: Bearer " .. M.token }
		vim.list_extend(cmd, args)
		table.insert(cmd, base .. path)
		vim.system(cmd, { text = true }, function(r)
			vim.schedule(function()
				cb(r.code ~= 0 and vim.trim(r.stderr or "") or nil, r.stdout)
			end)
		end)
	end)
end

--- upload(machine, file, cb(err, path)): keep a picture on a machine; path is where
function M.upload(machine, file, cb)
	curl(machine, "/upload", { "--data-binary", "@" .. file }, function(err, out)
		if err then
			return cb(err)
		end
		local ok, data = pcall(vim.json.decode, out)
		if not (ok and type(data) == "table" and data.path) then
			return cb(vim.trim(out))
		end
		cb(nil, data.path)
	end)
end

--- download(machine, path, file, cb(err))
function M.download(machine, path, file, cb)
	curl(machine, path, { "-f", "-o", file }, cb)
end

--- machines(cb(err, list)): every machine this agentd knows ({name, url, online}), and
-- remembers their urls for requests to them
function M.machines(cb)
	M.request(nil, "GET", "/machines", nil, function(err, list)
		for _, m in ipairs(err and {} or list or {}) do
			urls[m.name] = (m.url or "") ~= "" and m.url or nil
		end
		cb(err, list)
	end)
end

--- stream(machine, path, on_event(name, data), on_exit()) -> handle with :kill()
-- Server-sent events: agentd's data is one JSON line per event.
function M.stream(machine, path, on_event, on_exit)
	if not ready() then
		on_exit()
		return nil
	end
	-- The url may need a /machines first: the handle kills whatever has started by then
	local proc, killed
	local handle = {
		kill = function(_, sig)
			killed = true
			if proc then
				proc:kill(sig)
			end
		end,
	}
	with_base(machine, function(base)
		if killed then
			return
		end
		if not base then
			return on_exit()
		end
		local pending, name = "", "message"
		proc = vim.system({ "curl", "-sSN", "-H", "Authorization: Bearer " .. M.token, base .. path }, {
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
		}, function(r)
			vim.schedule(function()
				if not killed and r.code ~= 0 then
					if base == M.url then
						hint("agentd isn't answering at " .. M.url)
					end
					forget(machine)
				end
				on_exit()
			end)
		end)
	end)
	return handle
end

return M
