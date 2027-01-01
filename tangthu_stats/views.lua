--[[--
Reading statistics: the full-screen window (tabs), the lists and the sleep
screen. The numbers come from tangthu_stats/data.lua (the model), the rows
from tangthu_stats/source.lua; nothing here queries anything.
]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local KeyValuePage = require("ui/widget/keyvaluepage")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local RightContainer = require("ui/widget/container/rightcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Font = require("ui/font")
local Screen = Device.screen

local Achievements = require("tangthu_stats/achievements")
local Charts = require("tangthu_stats/charts")
local Data = require("tangthu_stats/data")

local C, text = Charts.C, Charts.text
local T = function(fmt, ...) return string.format(fmt, ...) end

local M = {}

M.TABS = {
    { id = "overview", title = "Overview" },
    { id = "year", title = "Year" },
    { id = "calendar", title = "Calendar" },
    { id = "habits", title = "Habits" },
    { id = "records", title = "Records" },
    { id = "book", title = "Book" },
}

-- ---- building blocks ------------------------------------------------------------------------

local function vspan(px) return VerticalSpan:new{ width = Screen:scaleBySize(px) } end

local function line(width, color, thickness)
    return LineWidget:new{ background = color or C.soft,
        dimen = Geom:new{ w = math.max(1, width), h = thickness or math.max(1, Size.line.thin) } }
end

local function header(title, width, right)
    local t = text(title, 15, { bold = true, color = C.ink })
    local gap = Screen:scaleBySize(8)
    local th = t:getSize().h
    local row = HorizontalGroup:new{ align = "center", t, HorizontalSpan:new{ width = gap } }
    local r = right and text(right, 12, { color = C.label })
    local line_w = width - t:getSize().w - gap - (r and r:getSize().w + gap or 0)
    table.insert(row, CenterContainer:new{ dimen = Geom:new{ w = math.max(1, line_w), h = th }, line(line_w) })
    if r then
        table.insert(row, HorizontalSpan:new{ width = gap })
        table.insert(row, r)
    end
    return row
end

-- A row of big values with small labels under them, in equal columns.
local function stats(items, width, size)
    size = size or 20
    local row = HorizontalGroup:new{ align = "top" }
    local cw = math.floor(width / #items)
    for _, it in ipairs(items) do
        local cell = VerticalGroup:new{ align = "center",
            text(it[1], size, { bold = true, color = C.black, max_width = cw - Screen:scaleBySize(4) }),
            text(it[2], 11, { color = C.label, max_width = cw - Screen:scaleBySize(4) }),
        }
        table.insert(row, CenterContainer:new{ dimen = Geom:new{ w = cw, h = cell:getSize().h }, cell })
    end
    return row
end

-- "Label ........ value" lines.
local function kv(label, value, width, opts)
    opts = opts or {}
    local v = text(value, opts.size or 14, { bold = true, color = C.black })
    local l = text(label, opts.size or 14, { color = C.label, max_width = width - v:getSize().w - Screen:scaleBySize(10) })
    local h = math.max(v:getSize().h, l:getSize().h) + Screen:scaleBySize(opts.gap or 6)
    return OverlapGroup:new{ dimen = Geom:new{ w = width, h = h },
        LeftContainer:new{ dimen = Geom:new{ w = width, h = h }, l },
        RightContainer:new{ dimen = Geom:new{ w = width, h = h }, v },
    }
end

local function tappable(widget, callback, hold)
    if not callback then return widget end
    return Charts.Tap:new{ callback = callback, hold_callback = hold, widget }
end

local function pct(x) return T("%d%%", math.floor((x or 0) * 100 + 0.5)) end

-- ---- the window ------------------------------------------------------------------------------

--[[
StatsWindow{ ctx = { model, achievements, summary, book = { key, live, ... },
  set_goal = fn, reload = fn }, tab = id, readonly = bool, width, height }
readonly = the sleep screen: no title bar, no tabs, nothing to tap.
]]
local StatsWindow = InputContainer:extend{
    ctx = nil, tab = "overview", readonly = false, width = nil, height = nil,
    covers_fullscreen = true,
}
M.StatsWindow = StatsWindow

function StatsWindow:init()
    self.width = self.width or Screen:getWidth()
    self.height = self.height or Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.metric = self.metric or "time"
    local model = self.ctx.model
    local today = Data.dayNum(model.today)
    local y, m = Data.civil(today)
    self.year = self.year or y
    self.cal_y, self.cal_m = self.cal_y or y, self.cal_m or m
    if not self.readonly then
        if Device:hasKeys() then
            self.key_events.Close = { { Device.input.group.Back } }
            self.key_events.NextTab = { { "Right" } }
            self.key_events.PrevTab = { { "Left" } }
        end
        if Device:isTouchDevice() then
            self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = function() return self.dimen end } }
        end
    end
    self:build()
end

function StatsWindow:tabs()
    local list = {}
    for _, t in ipairs(M.TABS) do
        if t.id ~= "book" or self.ctx.book then list[#list + 1] = t end
    end
    return list
end

function StatsWindow:build()
    local W, H = self.width, self.height
    local pad = Size.padding.fullscreen
    local inner = W - 2 * pad
    local group = VerticalGroup:new{ align = "left" }
    local used = 0
    if not self.readonly then
        local title = TitleBar:new{
            width = W, title = "Reading Statistics", fullscreen = true, with_bottom_line = false,
            close_callback = function() self:onClose() end,
            left_icon = self.ctx.reload and "cre.render.reload" or nil,
            left_icon_tap_callback = function() self.ctx.reload(self) end,
            show_parent = self,
        }
        table.insert(group, title)
        table.insert(group, self:tabStrip(W))
        used = title:getSize().h + group[2]:getSize().h
    else
        local t = HorizontalGroup:new{ align = "center",
            text("KeepaPage · Reading Statistics · " .. Data.shortDate(self.ctx.model.today), 13, { color = C.label }),
        }
        table.insert(group, vspan(14))
        table.insert(group, CenterContainer:new{ dimen = Geom:new{ w = W, h = t:getSize().h }, t })
        used = t:getSize().h + Screen:scaleBySize(14)
    end
    local body = self:tabBody(self.tab, inner, H - used - pad)
    table.insert(group, CenterContainer:new{ dimen = Geom:new{ w = W, h = body:getSize().h + pad }, body })
    self[1] = FrameContainer:new{
        width = W, height = H, background = Blitbuffer.COLOR_WHITE, bordersize = 0, padding = 0, margin = 0,
        group,
    }
end

function StatsWindow:tabStrip(W)
    local tabs = self:tabs()
    local cw = math.floor(W / #tabs)
    local row = HorizontalGroup:new{ align = "top" }
    local bar = Screen:scaleBySize(3)
    for _, t in ipairs(tabs) do
        local active = t.id == self.tab
        local label = text(t.title, 13, { bold = active, color = active and C.black or C.label, max_width = cw - 4 })
        local lh = label:getSize().h + Screen:scaleBySize(12)
        local cell = VerticalGroup:new{ align = "center",
            CenterContainer:new{ dimen = Geom:new{ w = cw, h = lh }, label },
            active and line(cw - Screen:scaleBySize(16), C.black, bar) or VerticalSpan:new{ width = bar },
        }
        table.insert(row, tappable(cell, function() self:switchTab(t.id) end))
    end
    return VerticalGroup:new{ align = "left", row, line(W, C.soft) }
end

function StatsWindow:tabBody(id, width, height)
    local fn = self["tab_" .. id] or self.tab_overview
    return fn(self, width, height)
end

function StatsWindow:refresh()
    self:build()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

function StatsWindow:switchTab(id)
    if id == self.tab then return end
    self.tab = id
    self:refresh()
end

function StatsWindow:moveTab(step)
    local tabs = self:tabs()
    for i, t in ipairs(tabs) do
        if t.id == self.tab then
            self:switchTab(tabs[(i - 1 + step) % #tabs + 1].id)
            return true
        end
    end
end

function StatsWindow:onNextTab() return self:moveTab(1) end
function StatsWindow:onPrevTab() return self:moveTab(-1) end

function StatsWindow:onSwipe(_, ges)
    local dir = ges and ges.direction
    if dir == "west" then return self:moveTab(1)
    elseif dir == "east" then return self:moveTab(-1)
    elseif dir == "south" then self:onClose() return true end
end

function StatsWindow:onClose()
    UIManager:close(self, "flashui")
    return true
end

function StatsWindow:onShow()
    UIManager:setDirty(self, function() return "flashui", self.dimen end)
end

function StatsWindow:toggleMetric()
    self.metric = self.metric == "time" and "pages" or "time"
    self:refresh()
end

-- ---- tab: overview -------------------------------------------------------------------------

function StatsWindow:tab_overview(W, H)
    local model, ctx = self.ctx.model, self.ctx
    local g = VerticalGroup:new{ align = "left" }
    local l7 = model.last7
    local time = self.metric == "time"
    -- last 7 days
    local change = l7.change and T("%+d%%", math.floor(l7.change + 0.5)) or "—"
    table.insert(g, vspan(6))
    local hint = not self.readonly and (time and "time · tap: pages" or "pages · tap: time") or nil
    table.insert(g, tappable(header("Last 7 Days", W, hint), not self.readonly and function() self:toggleMetric() end))
    table.insert(g, vspan(4))
    table.insert(g, stats({
        { time and Data.duration(l7.seconds) or Data.number(l7.pages), "total" },
        { time and Data.duration(l7.avg_seconds) or Data.number(l7.avg_pages), "daily avg" },
        { change, "vs prev 7 days" },
    }, W, 18))
    local values, labels, tops = {}, {}, {}
    for i, d in ipairs(l7.days) do
        values[i] = time and d.seconds or d.pages
        labels[i] = i == 7 and "Today" or Data.WEEKDAYS[Data.weekday(d.n)]
        tops[i] = time and (d.seconds > 0 and Data.duration(d.seconds) or "") or (d.pages > 0 and tostring(d.pages) or "")
    end
    table.insert(g, vspan(4))
    table.insert(g, Charts.BarChart:new{ width = W, height = math.floor(math.min(H * 0.22, Screen:scaleBySize(130))),
        values = values, labels = labels, tops = tops, highlight = 7 })

    -- streaks
    local s = model.streak
    table.insert(g, vspan(8))
    table.insert(g, header("Reading Streaks", W))
    table.insert(g, vspan(4))
    table.insert(g, tappable(stats({
        { T("%d %s", s.current, s.current == 1 and "day" or "days"), "current" },
        { T("%d %s", s.best, s.best == 1 and "day" or "days"), "best" },
        { T("%d %s", s.week_current, s.week_current == 1 and "wk" or "wks"), "week streak" },
        { T("%d %s", s.week_best, s.week_best == 1 and "wk" or "wks"), "best weeks" },
    }, W, 17), not self.readonly and function() self:switchTab("calendar") end))

    -- this year
    local year = tonumber(model.today:sub(1, 4))
    local Y = model.years[year] or { seconds = 0, days = 0, pages = 0, finished = 0 }
    table.insert(g, vspan(8))
    table.insert(g, tappable(header(T("Year %d", year), W), not self.readonly and function() self:switchTab("year") end))
    table.insert(g, vspan(4))
    table.insert(g, stats({
        { Data.hours(Y.seconds), "read" }, { tostring(Y.days), "reading days" },
        { Data.number(Y.pages), "pages" }, { tostring(Y.finished), "finished" },
    }, W, 17))

    -- goal + achievements
    table.insert(g, vspan(8))
    local goal = model.goal
    local goal_box
    if goal > 0 then
        local p = Y.finished / goal
        goal_box = VerticalGroup:new{ align = "left",
            text(T("Yearly goal: %d / %d %s · %s", Y.finished, goal, goal == 1 and "book" or "books", pct(p)), 14, { bold = true, max_width = W }),
            vspan(3),
            Charts.Progress:new{ width = W, height = Screen:scaleBySize(10), percent = p },
        }
    else
        goal_box = text(self.readonly and "Yearly goal: not set" or "Yearly goal: not set — tap to set", 14,
            { color = C.label, max_width = W })
    end
    table.insert(g, tappable(goal_box, not self.readonly and ctx.set_goal and function() ctx.set_goal(self) end))
    table.insert(g, vspan(8))
    local sum = ctx.summary
    local latest = sum.latest and T(" · latest: %s", sum.latest.def.name) or ""
    table.insert(g, tappable(text(T("Achievements: %d / %d%s", sum.unlocked, sum.total, latest), 14,
        { bold = true, max_width = W }), not self.readonly and function() M.showAchievements(ctx) end))

    -- all time
    local tot = model.total
    table.insert(g, vspan(8))
    table.insert(g, header("All Time", W, tot.first_date and ("since " .. Data.shortDate(tot.first_date)) or nil))
    table.insert(g, vspan(4))
    table.insert(g, stats({
        { Data.hours(tot.seconds), "read" }, { Data.number(tot.pages), "pages" },
        { tostring(tot.days), "reading days" }, { T("%d / %d", tot.finished, tot.books), "finished / read" },
    }, W, 17))
    return g
end

-- ---- tab: year ------------------------------------------------------------------------------

function StatsWindow:tab_year(W, H)
    local model = self.ctx.model
    local year = self.year
    local Y = model.years[year] or { seconds = 0, days = 0, pages = 0, finished = 0, months = {} }
    local time = self.metric == "time"
    local g = VerticalGroup:new{ align = "left" }
    local function yearBtn(label, y)
        return tappable(text(label, 16, { color = C.label }), function() self.year = y; self:refresh() end)
    end
    local nav = OverlapGroup:new{ dimen = Geom:new{ w = W, h = text("0", 22):getSize().h + Screen:scaleBySize(10) },
        LeftContainer:new{ dimen = Geom:new{ w = W, h = text("0", 22):getSize().h + Screen:scaleBySize(10) },
            yearBtn(T("‹ %d", year - 1), year - 1) },
        CenterContainer:new{ dimen = Geom:new{ w = W, h = text("0", 22):getSize().h + Screen:scaleBySize(10) },
            text(T("%d", year), 22, { bold = true }) },
        RightContainer:new{
            dimen = Geom:new{ w = W, h = text("0", 22):getSize().h + Screen:scaleBySize(10) },
            yearBtn(T("%d ›", year + 1), year + 1) },
    }
    table.insert(g, vspan(4))
    table.insert(g, nav)
    table.insert(g, vspan(4))
    table.insert(g, stats({
        { Data.hours(Y.seconds), "read" }, { tostring(Y.days), "reading days" },
        { Data.number(Y.pages), "pages" }, { tostring(Y.finished), "finished" },
    }, W, 18))
    table.insert(g, vspan(10))
    table.insert(g, tappable(header("By Month", W, time and "time · tap: pages" or "pages · tap: time"),
        function() self:toggleMetric() end))
    local values, labels, tops = {}, {}, {}
    local this_y, this_m = Data.civil(Data.dayNum(model.today))
    for m = 1, 12 do
        local Mo = Y.months and Y.months[m] or { seconds = 0, pages = 0 }
        values[m] = time and Mo.seconds or Mo.pages
        labels[m] = tostring(m)
        tops[m] = values[m] > 0 and (time and Data.hours(Mo.seconds):gsub(" hrs?$", "h") or Data.number(Mo.pages)) or ""
    end
    table.insert(g, vspan(4))
    table.insert(g, Charts.BarChart:new{ width = W, height = math.floor(math.min(H * 0.3, Screen:scaleBySize(170))),
        values = values, labels = labels, tops = tops, top_size = 10,
        highlight = year == this_y and this_m or nil,
        on_tap = function(m) M.showBooks(self.ctx, T("%s %d", Data.MONTHS_FULL[m], year), Data.booksIn(model, year, m)) end })
    table.insert(g, vspan(2))
    table.insert(g, text("Tap a bar to see books read in that month.", 11, { color = C.label, max_width = W }))
    table.insert(g, vspan(12))
    local books_year = Data.booksIn(model, year)
    local finished = Data.finishedIn(model, year)
    table.insert(g, tappable(kv("Books read this year", T("%d %s ›", #books_year, #books_year == 1 and "book" or "books"), W),
        function() M.showBooks(self.ctx, T("Books read in %d", year), books_year) end))
    table.insert(g, tappable(kv("Books finished", T("%d %s ›", #finished, #finished == 1 and "book" or "books"), W),
        function() M.showFinished(self.ctx, year) end))
    if model.goal > 0 then
        table.insert(g, kv("Goal", T("%d / %d %s (%s)", Y.finished, model.goal, model.goal == 1 and "book" or "books", pct(Y.finished / model.goal)), W))
    end
    if Y.days > 0 then
        table.insert(g, kv("Average per reading day", Data.duration(Y.seconds / Y.days), W))
    end
    return g
end

-- ---- tab: calendar --------------------------------------------------------------------------

function StatsWindow:tab_calendar(W, H)
    local model = self.ctx.model
    local y, m = self.cal_y, self.cal_m
    local g = VerticalGroup:new{ align = "left" }
    local function move(step)
        m = m + step
        if m < 1 then m, y = 12, y - 1 elseif m > 12 then m, y = 1, y + 1 end
        self.cal_y, self.cal_m = y, m
        self:refresh()
    end
    local nh = text("0", 20):getSize().h + Screen:scaleBySize(10)
    table.insert(g, vspan(4))
    local nav = OverlapGroup:new{ dimen = Geom:new{ w = W, h = nh },
        CenterContainer:new{ dimen = Geom:new{ w = W, h = nh }, text(T("%s %d", Data.MONTHS_FULL[m], y), 20, { bold = true }) },
    }
    if not self.readonly then
        table.insert(nav, LeftContainer:new{ dimen = Geom:new{ w = W, h = nh },
            tappable(text("‹ prev", 16, { color = C.label }), function() move(-1) end) })
        table.insert(nav, RightContainer:new{ dimen = Geom:new{ w = W, h = nh },
            tappable(text("next ›", 16, { color = C.label }), function() move(1) end) })
    end
    table.insert(g, nav)
    table.insert(g, vspan(6))
    -- the best streak is framed
    local marks = {}
    local s = model.streak
    if s.best_from then for n = s.best_from, s.best_to do marks[n] = true end end
    table.insert(g, Charts.Calendar:new{ width = W, year = y, month = m, model = model, marks = marks, size = 15 })
    -- month totals
    local secs, pages, days = 0, 0, 0
    for d = 1, Data.daysInMonth(y, m) do
        local r = model.by_date[Data.dateOf(Data.dayNum(y, m, d))]
        if r then secs, pages, days = secs + r.seconds, pages + r.pages, days + 1 end
    end
    table.insert(g, vspan(10))
    table.insert(g, stats({ { Data.duration(secs), "this month" }, { tostring(days), "reading days" },
        { Data.number(pages), "pages" } }, W, 17))
    table.insert(g, vspan(10))
    table.insert(g, header("Reading Streaks", W))
    table.insert(g, vspan(4))
    local cur = s.current > 0 and T("%d %s (since %s)", s.current, s.current == 1 and "day" or "days",
        Data.shortDate(Data.dateOf(s.current_from))) or "0 days"
    table.insert(g, kv("Current", cur, W))
    table.insert(g, kv("Best", s.best > 0 and T("%d %s (%s – %s)", s.best, s.best == 1 and "day" or "days",
        Data.shortDate(Data.dateOf(s.best_from)), Data.shortDate(Data.dateOf(s.best_to))) or "0 days", W))
    table.insert(g, kv("Weekly streak (current / best)", T("%d / %d %s", s.week_current, s.week_best,
        s.week_best == 1 and "week" or "weeks"), W))
    table.insert(g, vspan(4))
    table.insert(g, text("Shaded cells: reading days (darker = longer). Bold frame: best streak.", 11,
        { color = C.label, max_width = W }))
    return g
end

-- ---- tab: habits -----------------------------------------------------------------------------

function StatsWindow:tab_habits(W, H)
    local model = self.ctx.model
    local g = VerticalGroup:new{ align = "left" }
    table.insert(g, vspan(6))
    table.insert(g, header("Recent Weeks", W))
    table.insert(g, vspan(6))
    local cell = math.max(Screen:scaleBySize(10), math.floor(W / 30))
    table.insert(g, Charts.Heatmap:new{ width = W, model = model, cell = cell })
    -- hours of the day
    table.insert(g, vspan(12))
    local best_h, best_v = nil, 0
    for h = 1, 24 do if model.hours[h] > best_v then best_h, best_v = h - 1, model.hours[h] end end
    table.insert(g, header("Time of Day", W, best_h and T("most active at %d:00", best_h) or nil))
    table.insert(g, vspan(4))
    local labels = {}
    for h = 0, 23 do labels[h + 1] = (h % 3 == 0) and tostring(h) or "" end
    table.insert(g, Charts.BarChart:new{ width = W, height = math.floor(math.min(H * 0.2, Screen:scaleBySize(110))),
        values = model.hours, labels = labels, highlight = best_h and best_h + 1 })
    -- days of the week
    table.insert(g, vspan(12))
    local wd_values, best_wd, wv = {}, nil, 0
    for wd = 1, 7 do
        local s = 0
        for h = 1, 24 do s = s + model.grid[wd][h] end
        wd_values[wd] = s
        if s > wv then best_wd, wv = wd, s end
    end
    table.insert(g, header("Day of Week", W, best_wd and ("most active: " .. Data.WEEKDAYS[best_wd]) or nil))
    table.insert(g, vspan(4))
    local tops = {}
    for wd = 1, 7 do tops[wd] = wd_values[wd] > 0 and Data.hours(wd_values[wd]):gsub(" hrs?$", "h") or "" end
    table.insert(g, Charts.BarChart:new{ width = W, height = math.floor(math.min(H * 0.2, Screen:scaleBySize(110))),
        values = wd_values, labels = Data.WEEKDAYS, tops = tops, highlight = best_wd })
    return g
end

-- ---- tab: records ----------------------------------------------------------------------------

function StatsWindow:tab_records(W)
    local model = self.ctx.model
    local r, s, tot = model.records, model.streak, model.total
    local g = VerticalGroup:new{ align = "left" }
    table.insert(g, vspan(6))
    table.insert(g, header("Records", W))
    table.insert(g, vspan(4))
    table.insert(g, kv("Longest reading day",
        r.day_seconds > 0 and T("%s (%s)", Data.duration(r.day_seconds), Data.shortDate(r.day_seconds_date)) or "—", W))
    table.insert(g, kv("Most pages in a day",
        r.day_pages > 0 and T("%s pages (%s)", Data.number(r.day_pages), Data.shortDate(r.day_pages_date)) or "—", W))
    table.insert(g, kv("Longest daily streak", s.best > 0 and T("%d %s (%s – %s)", s.best, s.best == 1 and "day" or "days",
        Data.shortDate(Data.dateOf(s.best_from)), Data.shortDate(Data.dateOf(s.best_to))) or "—", W))
    table.insert(g, kv("Longest weekly streak", s.week_best > 0 and T("%d %s", s.week_best,
        s.week_best == 1 and "week" or "weeks") or "—", W))
    table.insert(g, vspan(8))
    table.insert(g, header("Hour Milestones", W))
    table.insert(g, vspan(4))
    table.insert(g, kv("Total time", Data.duration(tot.seconds, true), W))
    table.insert(g, kv("Reached", r.milestone_last and T("%s %s", Data.number(r.milestone_last),
        r.milestone_last == 1 and "hr" or "hrs") or "—", W))
    if r.milestone_next then
        table.insert(g, kv("Next milestone", T("%s %s (%s left)", Data.number(r.milestone_next),
            r.milestone_next == 1 and "hr" or "hrs", Data.hours(r.milestone_left * 3600)), W))
        local prev = r.milestone_last or 0
        local p = ((tot.seconds / 3600) - prev) / (r.milestone_next - prev)
        table.insert(g, vspan(2))
        table.insert(g, Charts.Progress:new{ width = W, height = Screen:scaleBySize(10), percent = p })
    end
    table.insert(g, vspan(10))
    table.insert(g, header("Summary", W))
    table.insert(g, vspan(4))
    table.insert(g, kv("First recorded day", Data.shortDate(tot.first_date), W))
    table.insert(g, kv("Total reading days", Data.number(tot.days), W))
    table.insert(g, kv("Books read / finished", T("%d / %d", tot.books, tot.finished), W))
    table.insert(g, kv("Total pages", Data.number(tot.pages), W))
    if tot.seconds > 0 then
        table.insert(g, kv("Average pace", T("%s pages / hr", Data.number(tot.pages / (tot.seconds / 3600))), W))
        table.insert(g, kv("Average per reading day", Data.duration(tot.seconds / math.max(1, tot.days)), W))
    end
    table.insert(g, vspan(8))
    local sum = self.ctx.summary
    table.insert(g, tappable(kv("Achievements", T("%d / %d ›", sum.unlocked, sum.total), W),
        not self.readonly and function() M.showAchievements(self.ctx) end))
    return g
end

-- ---- tab: this book ---------------------------------------------------------------------------

function StatsWindow:tab_book(W, H)
    local ctx, model = self.ctx, self.ctx.model
    local book = ctx.book
    local g = VerticalGroup:new{ align = "left" }
    if not book then
        table.insert(g, text("No book yet.", 14, { color = C.label }))
        return g
    end
    local st = Data.bookStats(model, book.key, book.live)
    local info = st.info
    table.insert(g, vspan(6))
    table.insert(g, TextBoxWidget:new{ text = info.title or book.title or "Book", width = W,
        face = Font:getFace("cfont", 19), bold = true })
    local authors = info.authors or book.authors
    if authors then
        table.insert(g, TextBoxWidget:new{ text = authors, width = W, face = Font:getFace("cfont", 14), fgcolor = C.label })
    end
    table.insert(g, vspan(8))
    table.insert(g, text(T("Progress: %s", pct(st.progress)), 15, { bold = true }))
    table.insert(g, vspan(3))
    table.insert(g, Charts.Progress:new{ width = W, height = Screen:scaleBySize(12), percent = st.progress })
    table.insert(g, vspan(8))
    table.insert(g, stats({
        { Data.duration(st.seconds), "read" },
        { st.pace and T("%s", Data.number(st.pace)) or "—", "pages / hr" },
        { st.seconds_left and Data.duration(st.seconds_left) or "—", "est. left" },
    }, W, 18))
    table.insert(g, vspan(8))
    if st.total_pages > 0 then
        table.insert(g, kv("Pages", T("%s / %s (%s left)", Data.number(st.total_pages - (st.pages_left or 0)),
            Data.number(st.total_pages), Data.number(st.pages_left or 0)), W))
    end
    if (tonumber(info.finished_at) or 0) > 0 then
        table.insert(g, kv("Finished", Data.shortDate(Data.localDate(info.finished_at)), W))
    elseif st.eta_date then
        table.insert(g, kv("Estimated finish", T("%s (~%d %s)", Data.shortDate(st.eta_date), st.eta_days,
            st.eta_days == 1 and "day" or "days"), W))
    end
    table.insert(g, kv("Today", T("%s · %d %s", Data.duration(st.today_seconds), st.today_pages,
        st.today_pages == 1 and "page" or "pages"), W))
    table.insert(g, kv("Average per reading day", Data.duration(st.avg_seconds), W))
    if book.chapter_left and st.pace and st.pace > 0 then
        table.insert(g, kv("Left in chapter", T("%d %s (~%s)", book.chapter_left,
            book.chapter_left == 1 and "page" or "pages",
            Data.duration(book.chapter_left / st.pace * 3600)), W))
    end
    table.insert(g, kv("Started", Data.shortDate(st.first_date), W))
    table.insert(g, kv("Days read", tostring(st.days), W))
    -- last 14 days of this book
    table.insert(g, vspan(10))
    table.insert(g, header("Last 14 Days", W))
    local values, labels = {}, {}
    local by = {}
    for _, r in ipairs(model.book_days[book.key] or {}) do by[r.date] = r end
    for i = 13, 0, -1 do
        local n = model.today_num - i
        local r = by[Data.dateOf(n)]
        values[#values + 1] = r and r.seconds or 0
        local _, _, d = Data.civil(n)
        labels[#labels + 1] = (i % 2 == 0) and tostring(d) or ""
    end
    table.insert(g, vspan(4))
    table.insert(g, Charts.BarChart:new{ width = W, height = math.floor(math.min(H * 0.18, Screen:scaleBySize(100))),
        values = values, labels = labels, highlight = 14 })
    return g
end

-- ---- compact card (sleep screen over the cover) -----------------------------------------------

function M.card(ctx, width)
    local model = ctx.model
    local pad = Size.padding.large
    local W = width - 2 * pad - 2 * Size.border.window
    local g = VerticalGroup:new{ align = "left" }
    if ctx.book then
        local st = Data.bookStats(model, ctx.book.key, ctx.book.live)
        local title = st.info.title or ctx.book.title or ""
        table.insert(g, text(title, 16, { bold = true, max_width = W }))
        table.insert(g, vspan(4))
        local right = st.eta_date and T("est. %s", Data.shortDate(st.eta_date))
            or (st.seconds_left and T("~%s left", Data.duration(st.seconds_left)) or "")
        table.insert(g, kv(T("%s read", pct(st.progress)), right, W, { size = 13, gap = 4 }))
        table.insert(g, Charts.Progress:new{ width = W, height = Screen:scaleBySize(8), percent = st.progress })
        table.insert(g, vspan(8))
    end
    local Y = model.years[tonumber(model.today:sub(1, 4))] or { finished = 0 }
    local items = {
        { Data.duration(model.today_seconds), "today" },
        { Data.duration(model.last7.seconds), "7 days" },
        { T("%d %s", model.streak.current, model.streak.current == 1 and "day" or "days"), "streak" },
    }
    if model.goal > 0 then
        items[#items + 1] = { T("%d/%d", Y.finished, model.goal), "yearly goal" }
    else
        items[#items + 1] = { tostring(Y.finished), "finished this year" }
    end
    table.insert(g, stats(items, W, 16))
    return FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE, bordersize = Size.border.window, radius = Size.radius.window,
        padding = pad, g,
    }
end

-- ---- sleep screen --------------------------------------------------------------------------------

--[[
The widget shown as the sleep screen.
  content     a tab id, or "random"
  background  "white" | "cover"
  cover       a BlitBuffer (cover mode), owned by the widget
]]
function M.sleepWidget(ctx, content, background, cover)
    local W, H = Screen:getWidth(), Screen:getHeight()
    if background == "cover" and cover then
        local ImageWidget = require("ui/widget/imagewidget")
        local image = ImageWidget:new{ image = cover, image_disposable = true, width = W, height = H,
            scale_factor = 0 }
        local card = M.card(ctx, math.floor(W * 0.9))
        local cs = card:getSize()
        local margin = math.floor(H * 0.04)
        return OverlapGroup:new{ dimen = Geom:new{ w = W, h = H },
            FrameContainer:new{ width = W, height = H, background = Blitbuffer.COLOR_WHITE, bordersize = 0,
                padding = 0, CenterContainer:new{ dimen = Geom:new{ w = W, h = H }, image } },
            CenterContainer:new{ dimen = Geom:new{ w = W, h = H * 2 - cs.h - 2 * margin }, card },
        }
    end
    if content == "random" then
        local ids = { "overview", "calendar", "habits", "records" }
        if ctx.book then ids[#ids + 1] = "book" end
        content = ids[math.random(#ids)]
    end
    if content == "book" and not ctx.book then content = "overview" end
    return StatsWindow:new{ ctx = ctx, tab = content, readonly = true, width = W, height = H }
end

-- ---- lists ------------------------------------------------------------------------------------

local function bookTitle(info, key)
    local t = info and info.title
    if not t or t == "" then t = key and key:match("^tt:") and "KeepaPage Book" or "Untitled Book" end
    return t
end

-- Books of a period: title → time read (· finished).
function M.showBooks(ctx, title, list)
    local pairs_ = {}
    for _, it in ipairs(list) do
        local info = it.info or {}
        local done = (tonumber(info.finished_at) or 0) > 0 and " ✓" or ""
        pairs_[#pairs_ + 1] = { bookTitle(info, it.book) .. done, Data.duration(it.seconds),
            callback = function() M.showBookInfo(ctx, it.book) end }
    end
    if #pairs_ == 0 then pairs_[1] = { "No books yet.", "" } end
    UIManager:show(KeyValuePage:new{ title = title, kv_pairs = pairs_ })
end

function M.showFinished(ctx, year)
    local model = ctx.model
    local pairs_ = {}
    for i, f in ipairs(Data.finishedIn(model, year)) do
        local info = model.books[f.book] or {}
        pairs_[#pairs_ + 1] = { T("%d. %s", i, bookTitle(info, f.book)), Data.shortDate(f.date),
            callback = function() M.showBookInfo(ctx, f.book) end }
    end
    if #pairs_ == 0 then pairs_[1] = { "No books finished this year.", "" } end
    UIManager:show(KeyValuePage:new{ title = T("Books finished in %d", year), kv_pairs = pairs_ })
end

function M.showBookInfo(ctx, key)
    local st = Data.bookStats(ctx.model, key)
    local info = st.info
    local kvs = {
        { "Book", bookTitle(info, key) },
        { "Author", info.authors or "—" },
        { "Progress", pct(st.progress) },
        { "Time read", Data.duration(st.seconds, true) },
        { "Pages read", Data.number(st.pages) },
        { "Pace", st.pace and T("%s pages / hr", Data.number(st.pace)) or "—" },
        { "Days read", tostring(st.days) },
        { "Started", Data.shortDate(st.first_date) },
        { "Last read", Data.shortDate(st.last_date) },
    }
    if (tonumber(info.finished_at) or 0) > 0 then
        kvs[#kvs + 1] = { "Finished", Data.shortDate(Data.localDate(info.finished_at)) }
    elseif st.eta_date then
        kvs[#kvs + 1] = { "Estimated finish", Data.shortDate(st.eta_date) }
    end
    UIManager:show(KeyValuePage:new{ title = "Book Statistics", kv_pairs = kvs })
end

function M.showAchievements(ctx)
    local items = ctx.achievements
    local unlocked, locked = {}, {}
    for _, it in ipairs(items) do
        if it.unlocked then unlocked[#unlocked + 1] = it else locked[#locked + 1] = it end
    end
    table.sort(unlocked, function(a, b) return a.date > b.date end)
    table.sort(locked, function(a, b) return a.progress > b.progress end)
    local seen = ctx.seen_achievements or {}
    local kvs = {}
    for _, it in ipairs(unlocked) do
        local star = seen[it.def.id] and "" or "★ "
        kvs[#kvs + 1] = { star .. "✓ " .. it.def.name, Data.shortDate(it.date),
            callback = function()
                UIManager:show(require("ui/widget/infomessage"):new{
                    text = T("%s\n%s\nUnlocked on %s", it.def.name, it.def.desc, Data.shortDate(it.date)) })
            end }
    end
    if #unlocked > 0 and #locked > 0 then kvs[#kvs + 1] = "----" end
    for _, it in ipairs(locked) do
        kvs[#kvs + 1] = { "· " .. it.def.name, Achievements.progressText(it),
            callback = function()
                UIManager:show(require("ui/widget/infomessage"):new{
                    text = T("%s\n%s\nProgress: %s", it.def.name, it.def.desc, Achievements.progressText(it)) })
            end }
    end
    UIManager:show(KeyValuePage:new{ title = T("Achievements (%d / %d)", #unlocked, #items), kv_pairs = kvs })
    if ctx.on_achievements_seen then ctx.on_achievements_seen(unlocked) end
end

return M
