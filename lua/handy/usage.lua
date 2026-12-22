--[[ handy/usage.lua
-- :Handy usage, as the app's usage screen: each account's limits, the other plans, and
-- tokens, added up over every online machine.
--]]

local api = require("handy.api")

local M = {}

-- 2.7M, 413K, 950
local function tokens(n)
	if n >= 1e6 then
		return string.format("%.1fM", n / 1e6)
	elseif n >= 1e3 then
		return math.floor(n / 1e3) .. "K"
	end
	return tostring(n)
end

-- An RFC 3339 time as unix seconds; nil for none (Go's zero time)
local function unix(s)
	local y, mo, d, h, mi, sec = (s or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not y or tonumber(y) < 2000 then
		return
	end
	local t = os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = sec })
	local zone = os.difftime(os.time(), os.time(os.date("!*t")))
	local sign, oh, om = s:match("([+-])(%d%d):(%d%d)$")
	local offset = sign and (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "-" and -1 or 1) or 0
	return t + zone - offset
end

-- "2h 10m", "3d 4h", "12m"
local function left(t)
	local s = math.max(0, t - os.time())
	local d, h, m = math.floor(s / 86400), math.floor(s % 86400 / 3600), math.floor(s % 3600 / 60)
	if d > 0 then
		return d .. "d " .. h .. "h"
	elseif h > 0 then
		return h .. "h " .. m .. "m"
	end
	return m .. "m"
end

local function color(l)
	if l.severity == "critical" or l.percent >= 90 and l.severity ~= "warning" then
		return "HandyPaused"
	elseif l.severity == "warning" or l.percent >= 75 then
		return "HandyAttention"
	end
	return "HandyActive"
end

-- Every machine's numbers together, the way the app adds them
local function merge(all)
	local names = vim.tbl_keys(all)
	table.sort(names)
	local accounts, plans, days, models, projects, machines = {}, {}, {}, {}, {}, {}
	for _, name in ipairs(names) do
		local u = all[name]
		if #(u.limits or {}) > 0 then
			local id = (u.account or "") ~= "" and u.account or name
			local a = accounts[id]
			if not a then
				a = { email = u.email, limits = {}, at = {} }
				accounts[id] = a
				table.insert(accounts, a)
			end
			local at = unix(u.limitsAt) or 0
			for _, l in ipairs(u.limits) do
				local i = a.at[l.label]
				if not i then
					table.insert(a.limits, l)
					a.at[l.label] = { #a.limits, at }
				elseif at > i[2] then -- the freshest machine's figure
					a.limits[i[1]], i[2] = l, at
				end
			end
		end
		local week = 0
		for _, d in ipairs(u.days or {}) do
			days[d.date] = (days[d.date] or 0) + d.tokens
			week = week + d.tokens
		end
		table.insert(machines, { name = name, tokens = week })
		for _, pair in ipairs({ { u.models, models }, { u.projects, projects } }) do
			for _, c in ipairs(pair[1] or {}) do
				pair[2][c.name] = (pair[2][c.name] or 0) + c.tokens
			end
		end
		for _, p in ipairs(u.plans or {}) do
			local m = plans[p.plan]
			if not m then
				plans[p.plan] = vim.deepcopy(p)
				table.insert(plans, plans[p.plan])
			else
				m.tokens = m.tokens + p.tokens
				m.limited = m.limited or p.limited
				m.balance, m.credits, m.spent = m.balance or p.balance, m.credits or p.credits, m.spent or p.spent
			end
		end
	end
	return accounts, plans, days, models, projects, machines
end

local function top(counts, n)
	local list = {}
	for name, t in pairs(counts) do
		table.insert(list, { name = name, tokens = t })
	end
	table.sort(list, function(a, b)
		return a.tokens > b.tokens
	end)
	return vim.list_slice(list, 1, n)
end

-- The window's lines; marks: { row, from, to, highlight }
local function render(all)
	local accounts, plans, days, models, projects, machines = merge(all)
	local lines, marks = {}, {}
	local function add(...)
		local text = ""
		for _, part in ipairs({ ... }) do
			local s, hl = part, nil
			if type(part) == "table" then
				s, hl = part[1], part[2]
			end
			if hl then
				table.insert(marks, { #lines, #text, #text + #s, hl })
			end
			text = text .. s
		end
		table.insert(lines, text)
	end
	local function head(title)
		if #lines > 0 then
			add("")
		end
		add({ " " .. title, "Title" })
	end
	for _, a in ipairs(accounts) do
		head(#accounts > 1 and a.email or "Limits")
		for _, l in ipairs(a.limits) do
			local full = math.min(20, math.floor(l.percent / 5 + 0.5))
			local resets = unix(l.resetsAt)
			add(string.format("  %-14s ", l.label), { string.rep("█", full), color(l) },
				{ string.rep("░", 20 - full), "Comment" }, { string.format(" %3d%%", math.floor(l.percent + 0.5)), color(l) },
				{ resets and ("   in " .. left(resets) .. " · " .. os.date("%a %H:%M", resets)) or "", "Comment" })
		end
	end
	if #plans > 0 then
		head("Other plans")
		for _, p in ipairs(plans) do
			local state, hl = tokens(p.tokens) .. " this week", nil
			if p.limited then
				state, hl = "Limit reached", "HandyPaused"
			elseif p.balance then
				state = string.format("$%.2f left", p.balance)
				if p.balance < 2 or p.balance < (p.credits or 0) / 5 then
					hl = "HandyAttention"
				end
			elseif p.plan == "chatgpt" then
				state = "Available"
			end
			local more = p.spent and string.format(" · $%.2f this week", p.spent) or ""
			add(string.format("  %-14s ", p.name), { state, hl }, { more .. " · " .. tokens(p.tokens) .. " tokens", "Comment" })
		end
	end
	local dates = vim.tbl_keys(days)
	table.sort(dates)
	dates = vim.list_slice(dates, math.max(1, #dates - 6))
	local week, most = 0, 1
	for _, d in ipairs(dates) do
		week, most = week + days[d], math.max(most, days[d])
	end
	local bars = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }
	local spark = ""
	for _, d in ipairs(dates) do
		spark = spark .. bars[1 + math.floor(days[d] / most * 7 + 0.5)]
	end
	head("Tokens")
	add("  today " .. tokens(days[os.date("!%Y-%m-%d")] or 0) .. " · 7 days " .. tokens(week) .. "  ", { spark, "HandyActive" })
	local function counts(title, list)
		if #list == 0 then
			return
		end
		head(title)
		for _, c in ipairs(list) do
			local name = vim.fn.strcharpart(c.name, 0, 28)
			add("  " .. name .. string.rep(" ", 30 - vim.fn.strdisplaywidth(name)), { tokens(c.tokens), "Comment" })
		end
	end
	counts("By model", top(models, 5))
	counts("By project", top(projects, 5))
	if #machines > 1 then
		counts("By machine", machines)
	end
	return lines, marks
end

local function show(lines, marks)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable, vim.bo[buf].bufhidden = false, "wipe"
	local ns = vim.api.nvim_create_namespace("handy_usage")
	for _, m in ipairs(marks) do
		vim.api.nvim_buf_set_extmark(buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
	end
	local width = 0
	for _, l in ipairs(lines) do
		width = math.max(width, vim.fn.strdisplaywidth(l))
	end
	width = math.min(width + 2, vim.o.columns - 4)
	local height = math.min(#lines, vim.o.lines - 6)
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor", width = width, height = height, style = "minimal", border = "rounded",
		row = math.floor((vim.o.lines - height) / 2) - 1, col = math.floor((vim.o.columns - width) / 2),
		title = " Usage ", title_pos = "center",
	})
	vim.wo[win].wrap = false
	for _, key in ipairs({ "q", "<Esc>" }) do
		vim.keymap.set("n", key, "<cmd>close<CR>", { buffer = buf, nowait = true })
	end
end

function M.open()
	api.machines(function(err, list)
		local names = { api.here }
		for _, m in ipairs(err and {} or list or {}) do
			if m.online and (m.url or "") ~= "" and m.name ~= api.here then
				table.insert(names, m.name)
			end
		end
		local all, waiting = {}, #names
		for _, name in ipairs(names) do
			api.request(name, "GET", "/usage", nil, function(e, u)
				waiting = waiting - 1
				if not e and type(u) == "table" then
					all[name] = u
				end
				if waiting == 0 then
					if vim.tbl_isempty(all) then
						return vim.notify("handy: usage: " .. (e or "no machine answered"), vim.log.levels.ERROR)
					end
					show(render(all))
				end
			end)
		end
	end)
end

return M
