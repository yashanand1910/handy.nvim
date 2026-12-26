-- What's typed and not sent carries on across devices: each session's machine keeps it
-- (agentd /draft, shared with the app), and the newest edit wins.
local api = require("handy.api")

local M = {}

local known = {} -- machine and key -> { machine, key, text, at, unsent }
local buf, machine, key -- the input, and whose draft it holds
local timer = assert(vim.uv.new_timer())

local function entry(m, k)
	local id = m .. "\n" .. k
	known[id] = known[id] or { machine = m, key = k, text = "", at = 0 }
	return known[id]
end

local function typed()
	return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local function show(text)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
end

local function upload(e)
	local at = e.at
	local body = { Key = e.key, Text = e.text, At = string.format("%.0f", at) }
	api.request(e.machine, "POST", "/draft", body, function(err)
		if not err and e.at == at then
			e.unsent = false
		end
	end)
end

function M.flush()
	timer:stop()
	for _, e in pairs(known) do
		if e.unsent then
			upload(e)
		end
	end
end

local function record(e, text)
	if text == e.text then
		return
	end
	local s, us = vim.uv.gettimeofday()
	e.text, e.at, e.unsent = text, math.max(s * 1000 + math.floor(us / 1000), e.at + 1), true
	timer:stop()
	timer:start(700, 0, vim.schedule_wrap(M.flush)) -- once you pause
end

-- The input may have changed
function M.changed()
	if key then
		record(entry(machine, key), typed())
	end
end

-- The input is now for this chat: show its draft
function M.use(input, m, k)
	M.changed()
	buf, machine, key = input, m, k
	show(entry(m, k).text)
end

-- A new chat got its session: what was typed meanwhile moves with it
function M.moved(k)
	local text = typed()
	record(entry(machine, key), "")
	key = k
	record(entry(machine, key), text)
end

-- A machine's "drafts" event: { key = { text, at } }
function M.receive(m, all)
	M.changed() -- what was just typed is newer
	for k, d in pairs(all) do
		local e = entry(m, k)
		if d.at > e.at then
			e.text, e.at, e.unsent = d.text, d.at, false
			if m == machine and k == key and d.text ~= typed() then
				show(d.text)
			end
		end
	end
	for _, e in pairs(known) do
		if e.unsent and e.machine == m then
			upload(e) -- typed while it was out of reach
		end
	end
end

return M
