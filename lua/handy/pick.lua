--[[ handy/pick.lua
-- Pickers: every session on every machine, and every model.
--]]

local api = require("handy.api")
local status = require("handy.status")

local M = {}

--- select(items, { prompt, format_item }, on_choice): Telescope, in the order given
function M.select(items, opts, on_choice)
	local ok = pcall(require, "telescope.pickers")
	if not ok then
		return vim.ui.select(items, opts, on_choice)
	end
	local pickers, finders = require("telescope.pickers"), require("telescope.finders")
	local conf, actions, state = require("telescope.config").values, require("telescope.actions"), require("telescope.actions.state")
	pickers
		.new(require("telescope.themes").get_dropdown({ layout_config = { width = 0.8, height = 0.6 } }), {
			prompt_title = opts.prompt,
			finder = finders.new_table({
				results = items,
				entry_maker = function(item)
					local text = opts.format_item(item)
					local hl = opts.highlight and opts.highlight(item)
					return {
						value = item,
						ordinal = text,
						display = hl and function()
							return text, hl
						end or text,
					}
				end,
			}),
			sorter = conf.generic_sorter({}),
			attach_mappings = function(bufnr)
				actions.select_default:replace(function()
					local e = state.get_selected_entry()
					actions.close(bufnr)
					if e then
						on_choice(e.value)
					end
				end)
				return true
			end,
		})
		:find()
end

local function age(t)
	local d = os.time() - (t or 0)
	if d < 3600 then
		return math.max(1, math.floor(d / 60)) .. "m"
	elseif d < 86400 then
		return math.floor(d / 3600) .. "h"
	end
	return math.floor(d / 86400) .. "d"
end

local function title(i)
	return vim.fn.strcharpart((i.title or i.prompt or ""):gsub("\n", " "), 0, 50)
end

--- sessions(dir, on_choice(session)): a new chat in dir, then every session on every
-- online machine (newest first, a fixed order as in the app), then the recent closed ones
function M.sessions(dir, on_choice)
	api.machines(function(err, machines)
		local names = { api.here }
		for _, m in ipairs(err and {} or machines or {}) do
			if m.online and (m.url or "") ~= "" and m.name ~= api.here then
				table.insert(names, m.name)
			end
		end
		local items, recent, left = {}, {}, 2 * #names
		local function done()
			left = left - 1
			if left > 0 then
				return
			end
			table.sort(items, function(a, b)
				return (a.started or a.updated or 0) > (b.started or b.updated or 0)
			end)
			table.sort(recent, function(a, b)
				return (a.updated or 0) > (b.updated or 0)
			end)
			vim.list_extend(items, recent)
			table.insert(items, 1, { new = true, machine = api.here, dir = dir })
			M.select(items, {
				prompt = "Sessions",
				-- A session with something going on: its mark and title in colour
				highlight = function(i)
					local kind = status.of(i)
					if kind.hl then
						return { { { 0, #kind.icon + 1 + #title(i) }, kind.hl } }
					end
				end,
				format_item = function(i)
					if i.new then
						return "+ New chat in " .. vim.fn.fnamemodify(i.dir, ":~")
					end
					local where = vim.fn.fnamemodify(i.cwd or "", ":t")
					if i.machine ~= api.here then
						where = i.machine .. ":" .. where
					end
					local kind = status.of(i)
					local about = {}
					local function add(v)
						if v and v ~= "" then
							table.insert(about, v)
						end
					end
					add(kind.label)
					add(where)
					add(i.model)
					if (i.total or 0) > 0 then
						table.insert(about, i.done .. "/" .. i.total)
					end
					table.insert(about, age(i.updated))
					if i.closed then
						table.insert(about, "closed")
					elseif i.frontend == "terminal" then
						table.insert(about, "terminal")
					end
					local t = title(i)
					t = t .. string.rep(" ", 50 - vim.fn.strdisplaywidth(t))
					return string.format("%s %s  %s", i.closed and "·" or kind.icon, t,
						table.concat(about, " · "))
				end,
			}, function(i)
				on_choice(i.new and { machine = i.machine, dir = i.dir }
					or { machine = i.machine, id = i.id, dir = i.cwd, title = i.title })
			end)
		end
		for _, name in ipairs(names) do
			api.request(name, "GET", "/state", nil, function(e, st)
				for _, a in ipairs(e and {} or (st and st.sessions) or {}) do
					a.machine = name
					table.insert(items, a)
				end
				done()
			end)
			api.request(name, "GET", "/history?limit=20", nil, function(e, list)
				for _, past in ipairs(e and {} or list or {}) do
					if not past.running then
						past.machine, past.closed = name, true
						table.insert(recent, past)
					end
				end
				done()
			end)
		end
	end)
end

--- models(machine, current, on_choice(id, name)): your plans' models first, then the rest, each
-- with its Intelligence score and price (agentd /catalog ranks them)
function M.models(machine, current, on_choice)
	api.request(machine, "GET", "/catalog", nil, function(err, cat)
		if err then
			return vim.notify("handy: models: " .. err, vim.log.levels.ERROR)
		end
		local plan, rest = {}, {}
		for _, m in ipairs(cat.models or {}) do
			table.insert(m.plan ~= "openrouter" and plan or rest, m)
		end
		local items = { { id = "default", name = "Default", lab = "", plan = "claude" } }
		vim.list_extend(items, plan)
		vim.list_extend(items, rest)
		M.select(items, {
			prompt = "Model for the next turn",
			format_item = function(m)
				local score = m.scores and m.scores.intelligence
				local payer = ({ claude = "Claude plan", chatgpt = "ChatGPT plan" })[m.plan]
					or (m["in"] and string.format("$%g/$%g per M", m["in"], m["out"] or 0) or "OpenRouter")
				return string.format("%s %-34s %-12s %s  %s", m.id == current and "✓" or " ", m.name, m.lab or "",
					score and string.format("Intelligence %-5g", score) or string.rep(" ", 18), payer)
			end,
		}, function(m)
			on_choice(m.id, m.name)
		end)
	end)
end

return M
