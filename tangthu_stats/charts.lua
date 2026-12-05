--[[--
Reading statistics: small drawing widgets (bar chart, month calendar,
heatmap, progress bar). Plain rectangles and text, so they look the same on
every e-ink screen and in night mode.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local Widget = require("ui/widget/widget")
local Device = require("device")
local Screen = Device.screen
local Data = require("tangthu_stats/data")

local M = {}

local function gray(v)
    if Blitbuffer.Color8 then return Blitbuffer.Color8(v) end
    if v >= 0xE0 then return Blitbuffer.COLOR_WHITE end
    if v >= 0xB0 then return Blitbuffer.COLOR_LIGHT_GRAY end
    if v >= 0x70 then return Blitbuffer.COLOR_DARK_GRAY end
    return Blitbuffer.COLOR_BLACK
end
M.gray = gray

M.C = {
    black = Blitbuffer.COLOR_BLACK,
    white = Blitbuffer.COLOR_WHITE,
    ink = gray(0x22),
    bar = gray(0x77),
    mid = gray(0x99),
    soft = gray(0xCC),
    faint = gray(0xEE),
    label = gray(0x55),
}
local C = M.C

local function text(str, size, opts)
    opts = opts or {}
    return TextWidget:new{
        text = str, face = Font:getFace("cfont", size), bold = opts.bold, fgcolor = opts.color,
        max_width = opts.max_width,
    }
end
M.text = text

local function paintCentered(w, bb, cx, y)
    local s = w:getSize()
    w:paintTo(bb, math.floor(cx - s.w / 2), y)
end

-- ---- tappable area -----------------------------------------------------------------------

-- Wraps a widget so that a tap (and optionally a hold) on it calls back.
M.Tap = InputContainer:extend{ callback = nil, hold_callback = nil }

function M.Tap:init()
    local range = function() return self.dimen end
    if Device:isTouchDevice() then
        self.ges_events.Tap = { GestureRange:new{ ges = "tap", range = range } }
        if self.hold_callback then
            self.ges_events.Hold = { GestureRange:new{ ges = "hold", range = range } }
        end
    end
end

function M.Tap:onTap()
    if self.callback then self.callback() end
    return true
end

function M.Tap:onHold()
    if self.hold_callback then self.hold_callback() end
    return true
end

-- ---- bar chart -------------------------------------------------------------------------------

--[[
BarChart{ width, height, values = {...}, labels = {...}, tops = {...} (text
above each bar, optional), highlight = index, on_tap = function(index) }
]]
M.BarChart = InputContainer:extend{
    width = 300, height = 120, values = nil, labels = nil, tops = nil, highlight = nil,
    label_size = 12, top_size = 11, on_tap = nil, dashed = nil, -- dashed: value drawn as a line
}

function M.BarChart:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    local n = #self.values
    self.slot = self.width / math.max(1, n)
    self.label_w, self.top_w = {}, {}
    local lh, th = 0, 0
    for i = 1, n do
        local l = self.labels and self.labels[i]
        if l and l ~= "" then
            self.label_w[i] = text(l, self.label_size, { color = C.label, bold = i == self.highlight,
                max_width = math.max(8, math.floor(self.slot * 1.6)) })
            lh = math.max(lh, self.label_w[i]:getSize().h)
        end
        local t = self.tops and self.tops[i]
        if t and t ~= "" then
            self.top_w[i] = text(t, self.top_size, { color = C.label, max_width = math.max(8, math.floor(self.slot * 1.4)) })
            th = math.max(th, self.top_w[i]:getSize().h)
        end
    end
    self.label_h, self.top_h = lh, th
    if self.on_tap and Device:isTouchDevice() then
        self.ges_events.Tap = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } }
    end
end

function M.BarChart:getSize() return self.dimen end

function M.BarChart:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local n = #self.values
    local gap = Screen:scaleBySize(2)
    local chart_h = self.height - self.label_h - self.top_h - gap * 2
    local max = 0
    for _, v in ipairs(self.values) do if v > max then max = v end end
    local base_y = y + self.top_h + gap + chart_h
    local bar_w = math.max(1, math.floor(self.slot * (n > 16 and 0.7 or 0.56)))
    for i, v in ipairs(self.values) do
        local cx = x + (i - 0.5) * self.slot
        local h = max > 0 and math.floor(chart_h * v / max + 0.5) or 0
        if v > 0 and h < 2 then h = 2 end
        local bx = math.floor(cx - bar_w / 2)
        if h > 0 then
            bb:paintRect(bx, base_y - h, bar_w, h, i == self.highlight and C.black or C.bar)
        end
        if self.top_w[i] and v > 0 then
            paintCentered(self.top_w[i], bb, cx, base_y - h - gap - self.top_h)
        end
        if self.label_w[i] then
            paintCentered(self.label_w[i], bb, cx, base_y + gap)
        end
    end
    bb:paintRect(x, base_y, self.width, math.max(1, Size.line.thin), C.mid)
end

function M.BarChart:onTap(_, ges)
    if not self.on_tap or not ges or not ges.pos then return end
    local i = math.floor((ges.pos.x - self.dimen.x) / self.slot) + 1
    if i >= 1 and i <= #self.values then self.on_tap(i) end
    return true
end

-- ---- progress bar ---------------------------------------------------------------------------

M.Progress = Widget:extend{ width = 200, height = 12, percent = 0 }

function M.Progress:init() self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height } end
function M.Progress:getSize() return self.dimen end
function M.Progress:paintTo(bb, x, y)
    local b = math.max(1, Size.border.thin)
    bb:paintRect(x, y, self.width, self.height, C.faint)
    local fill = math.floor(self.width * math.max(0, math.min(1, self.percent)) + 0.5)
    if fill > 0 then bb:paintRect(x, y, fill, self.height, C.ink) end
    bb:paintBorder(x, y, self.width, self.height, b, C.mid)
end

-- ---- month calendar ---------------------------------------------------------------------------

--[[
Calendar{ width, year, month, model, marks = { [dayNum] = true } (days drawn
with a bold frame, e.g. the best streak) }
Reading days are filled; the darker the longer. Today is framed.
]]
M.Calendar = Widget:extend{ width = 300, year = 2026, month = 1, model = nil, marks = nil, size = 14 }

function M.Calendar:init()
    self.cell_w = math.floor(self.width / 7)
    self.cell_h = math.floor(math.min(self.cell_w * 0.78, Screen:scaleBySize(self.size * 2.9)))
    self.head = {}
    for i, wd in ipairs(Data.WEEKDAYS) do self.head[i] = text(wd, self.size - 2, { color = C.label, bold = i >= 6 }) end
    self.head_h = self.head[1]:getSize().h + Screen:scaleBySize(4)
    self.first = Data.dayNum(self.year, self.month, 1)
    self.ndays = Data.daysInMonth(self.year, self.month)
    self.offset = Data.weekday(self.first) - 1
    self.rows = math.ceil((self.offset + self.ndays) / 7)
    self.dimen = Geom:new{ x = 0, y = 0, w = self.cell_w * 7, h = self.head_h + self.rows * self.cell_h }
    -- shades by time read that day (quartiles of this month)
    local secs = {}
    for d = 1, self.ndays do
        local r = self.model.by_date[Data.dateOf(self.first + d - 1)]
        if r then secs[#secs + 1] = r.seconds end
    end
    table.sort(secs)
    self.q1 = secs[math.max(1, math.floor(#secs / 3))] or 0
    self.q2 = secs[math.max(1, math.floor(#secs * 2 / 3))] or 0
end

function M.Calendar:getSize() return self.dimen end

function M.Calendar:paintTo(bb, x, y)
    for i = 1, 7 do paintCentered(self.head[i], bb, x + (i - 0.5) * self.cell_w, y) end
    local pad = Screen:scaleBySize(2)
    for d = 1, self.ndays do
        local n = self.first + d - 1
        local pos = self.offset + d - 1
        local cx = x + (pos % 7) * self.cell_w
        local cy = y + self.head_h + math.floor(pos / 7) * self.cell_h
        local r = self.model.by_date[Data.dateOf(n)]
        local fg = C.ink
        if r then
            local shade = r.seconds > self.q2 and C.black or (r.seconds > self.q1 and C.label or C.mid)
            bb:paintRect(cx + pad, cy + pad, self.cell_w - 2 * pad, self.cell_h - 2 * pad, shade)
            fg = C.white
        end
        if self.marks and self.marks[n] then
            bb:paintBorder(cx + 1, cy + 1, self.cell_w - 2, self.cell_h - 2, math.max(2, Size.border.thick), C.black)
        end
        if n == self.model.today_num then
            bb:paintBorder(cx + pad, cy + pad, self.cell_w - 2 * pad, self.cell_h - 2 * pad,
                math.max(2, Size.border.thick), r and C.white or C.black)
        end
        local t = text(tostring(d), self.size, { color = fg, bold = r ~= nil })
        local s = t:getSize()
        t:paintTo(bb, math.floor(cx + (self.cell_w - s.w) / 2), math.floor(cy + (self.cell_h - s.h) / 2))
        t:free()
    end
end

-- ---- heatmap (weeks × weekdays) ----------------------------------------------------------------

--[[
Heatmap{ width, model, weeks (default: as many as fit) } — the last weeks up
to today, one column per week (Monday on top), shaded by time read.
]]
M.Heatmap = Widget:extend{ width = 300, model = nil, cell = nil, size = 11 }

function M.Heatmap:init()
    local label_w = text("T7", self.size):getSize().w + Screen:scaleBySize(4)
    self.label_w = label_w
    self.cell = self.cell or Screen:scaleBySize(14)
    self.weeks = math.max(4, math.floor((self.width - label_w) / self.cell))
    self.month_h = text("Th12", self.size):getSize().h + Screen:scaleBySize(2)
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.month_h + self.cell * 7 }
    local T = self.model.today_num
    self.last_week = Data.weekOf(T)
    -- quantiles over the shown range
    local secs = {}
    local start = (self.last_week - self.weeks + 1) * 7 - 3
    for n = start, T do
        local r = self.model.by_date[Data.dateOf(n)]
        if r then secs[#secs + 1] = r.seconds end
    end
    table.sort(secs)
    self.qs = {}
    for i = 1, 3 do self.qs[i] = secs[math.max(1, math.floor(#secs * i / 4))] or 0 end
    self.start = start
end

function M.Heatmap:getSize() return self.dimen end

function M.Heatmap:paintTo(bb, x, y)
    local shades = { C.soft, C.mid, C.label, C.black }
    local gap = math.max(1, Screen:scaleBySize(2))
    for wd = 1, 7, 2 do
        local t = text(Data.WEEKDAYS[wd], self.size, { color = C.label })
        t:paintTo(bb, x, y + self.month_h + (wd - 1) * self.cell + math.floor((self.cell - t:getSize().h) / 2))
        t:free()
    end
    local T = self.model.today_num
    local gx = x + self.label_w
    local last_month = nil
    for w = 0, self.weeks - 1 do
        local monday = self.start + w * 7
        local _, m, d = Data.civil(monday)
        if m ~= last_month and (d <= 7 or w == 0) then
            if w < self.weeks - 1 then
                local t = text(Data.MONTHS[m], self.size, { color = C.label })
                t:paintTo(bb, gx + w * self.cell, y)
                t:free()
            end
            last_month = m
        end
        for wd = 1, 7 do
            local n = monday + wd - 1
            if n <= T then
                local cx, cy = gx + w * self.cell, y + self.month_h + (wd - 1) * self.cell
                local r = self.model.by_date[Data.dateOf(n)]
                if r then
                    local level = 1
                    for i = 1, 3 do if r.seconds > self.qs[i] then level = i + 1 end end
                    bb:paintRect(cx, cy, self.cell - gap, self.cell - gap, shades[level])
                else
                    bb:paintBorder(cx, cy, self.cell - gap, self.cell - gap, 1, C.soft)
                end
                if n == T then
                    bb:paintBorder(cx, cy, self.cell - gap, self.cell - gap, math.max(1, Size.border.thick), C.black)
                end
            end
        end
    end
end

return M
