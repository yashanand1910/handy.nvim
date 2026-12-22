--[[ handy/status.lua
-- What a session is doing, worded and coloured as in the Handy app. One definition for the
-- title, the status line, the chat and the picker.
--]]

local M = {}

-- The app's colours (iOS system colours). A colorscheme can set these groups itself.
local colors = {
	dark = { HandyActive = "#0091ff", HandyAttention = "#ff9230", HandyDone = "#30d158", HandyPaused = "#ff4245" },
	light = { HandyActive = "#0088ff", HandyAttention = "#ff8d28", HandyDone = "#34c759", HandyPaused = "#ff383c" },
}

function M.highlights()
	for name, fg in pairs(colors[vim.o.background] or colors.dark) do
		vim.api.nvim_set_hl(0, name, { fg = fg, default = true })
	end
end

local kinds = {
	needs = { icon = "◆", hl = "HandyAttention", label = "Needs you" },
	working = { icon = "●", hl = "HandyActive", label = "Working" },
	background = { icon = "◐", hl = "HandyActive", label = "Background" },
	paused = { icon = "󰏤", hl = "HandyPaused", label = "Paused" },
	ready = { icon = "▶", hl = "HandyActive", label = "Can resume" },
	idle = { icon = "○" },
}

-- A plan's limit that stopped it and hasn't reset (or nobody says when it will)
function M.locked(blocked)
	return not blocked.resetsAt or blocked.resetsAt > os.time()
end

--- of(session) -> { icon, hl, label } (no hl when nothing is going on)
function M.of(a)
	a = a or {}
	if a.status == "waiting" then
		return kinds.needs
	elseif a.status == "working" then
		return kinds.working
	elseif a.blocked then
		return M.locked(a.blocked) and kinds.paused or kinds.ready
	elseif a.asks and a.asks ~= "" then
		return kinds.needs
	elseif a.background and #a.background > 0 then
		return kinds.background
	end
	return kinds.idle
end

--- todos(session) -> its todo list while something on it is left to do
function M.todos(a)
	for _, t in ipairs(a and a.todos or {}) do
		if t.status ~= "completed" then
			return a.todos
		end
	end
end

-- 0:42, 12:05, 1:02:05
local function clock(s)
	s = math.max(0, math.floor(s))
	if s < 3600 then
		return string.format("%d:%02d", s / 60, s % 60)
	end
	return string.format("%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
end

--- line(session) -> nil when there's nothing to say, else { icon, hl, label, detail, right,
-- ticking }: the app's strip above its input
function M.line(a)
	a = a or {}
	local kind = M.of(a)
	local detail, right, ticking = "", {}, false
	if kind == kinds.idle then
		if not M.todos(a) then
			return nil
		end
		kind = { icon = "○", hl = "Comment", label = "Todo" }
	elseif kind == kinds.working then
		detail = a.activity or "Thinking…"
	elseif kind == kinds.needs then
		detail = (a.status == "waiting" and a.activity) or a.asks or ""
	elseif kind == kinds.background then
		detail = #a.background == 1 and a.background[1] or (#a.background .. " tasks")
	else
		local b = a.blocked
		detail = b.message
		if kind == kinds.paused then
			if b.resetsAt then
				detail = detail .. (b.autoResume and " · auto-resume" or "")
				table.insert(right, clock(b.resetsAt - os.time()))
				ticking = true
			else
				detail = detail .. " · switch model or retry"
			end
		end
	end
	if a.since and a.since > 0 and (kind == kinds.working or kind == kinds.background or a.status == "waiting") then
		table.insert(right, clock(os.time() - a.since))
		ticking = true
	end
	if (a.total or 0) > 0 then
		table.insert(right, a.done .. "/" .. a.total)
	end
	return { icon = kind.icon, hl = kind.hl, label = kind.label, detail = detail, right = table.concat(right, " · "), ticking = ticking }
end

return M
