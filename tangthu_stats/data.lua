--[[--
Reading statistics: the numbers (pure Lua, no KOReader module).

Everything is computed from two lists (see koreader/STATS.md, the contract
shared with the website and the backend):

  days   { date = "YYYY-MM-DD", book = key, seconds, pages, hours = {24} }
  books  { book = key, title, authors, series, pages, progress,
           finished_at, first_read, last_read }

Data.merge() combines this device's rows with the server's (other devices
and the web); Data.build() turns them into the model every view draws.
]]

local M = {}

-- ---- calendar arithmetic (no time zone involved) ------------------------------------

local floor = math.floor

-- Days since 1970-01-01 of a civil date (proleptic Gregorian).
function M.dayNum(y, m, d)
    if type(y) == "string" then
        y, m, d = y:match("^(%d+)-(%d+)-(%d+)$")
        y, m, d = tonumber(y), tonumber(m), tonumber(d)
        if not y then return nil end
    end
    y = m <= 2 and y - 1 or y
    local era = floor(y / 400)
    local yoe = y - era * 400
    local mp = (m + 9) % 12
    local doy = floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

function M.civil(n)
    n = n + 719468
    local era = floor(n / 146097)
    local doe = n - era * 146097
    local yoe = floor((doe - floor(doe / 1460) + floor(doe / 36524) - floor(doe / 146096)) / 365)
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + floor(yoe / 4) - floor(yoe / 100))
    local mp = floor((5 * doy + 2) / 153)
    local d = doy - floor((153 * mp + 2) / 5) + 1
    local m = mp < 10 and mp + 3 or mp - 9
    if m <= 2 then y = y + 1 end
    return y, m, d
end

function M.dateOf(n)
    local y, m, d = M.civil(n)
    return string.format("%04d-%02d-%02d", y, m, d)
end

-- 1 = Monday … 7 = Sunday.
function M.weekday(n) return (n + 3) % 7 + 1 end

-- Monday-first week number (consecutive weeks differ by 1).
function M.weekOf(n) return floor((n + 3) / 7) end

function M.daysInMonth(y, m)
    if m == 12 then return 31 end
    return M.dayNum(y, m + 1, 1) - M.dayNum(y, m, 1)
end

-- Local date of a unix time.
function M.localDate(t) return os.date("%Y-%m-%d", t) end

-- ---- merging --------------------------------------------------------------------------

local function zeroHours()
    local h = {}
    for i = 1, 24 do h[i] = 0 end
    return h
end

local function addHours(into, hours)
    if type(hours) ~= "table" then return end
    for i = 1, 24 do into[i] = into[i] + (tonumber(hours[i]) or 0) end
end

local function mergeBook(a, b)
    if not a then
        local c = {}
        for k, v in pairs(b) do c[k] = v end
        return c
    end
    local newer = (tonumber(b.last_read) or 0) > (tonumber(a.last_read) or 0)
    for _, f in ipairs{ "title", "authors", "series" } do
        if (newer and b[f] and b[f] ~= "") or (not a[f] or a[f] == "") then a[f] = b[f] or a[f] end
    end
    if (newer and (tonumber(b.pages) or 0) > 0) or (tonumber(a.pages) or 0) <= 0 then a.pages = b.pages or a.pages end
    a.progress = math.max(tonumber(a.progress) or 0, tonumber(b.progress) or 0)
    local fa, fb = tonumber(a.finished_at) or 0, tonumber(b.finished_at) or 0
    if fa <= 0 or (fb > 0 and fb < fa) then a.finished_at = fb else a.finished_at = fa end
    local ra, rb = tonumber(a.first_read) or 0, tonumber(b.first_read) or 0
    if ra <= 0 or (rb > 0 and rb < ra) then a.first_read = rb else a.first_read = ra end
    a.last_read = math.max(tonumber(a.last_read) or 0, tonumber(b.last_read) or 0)
    return a
end
M.mergeBook = mergeBook

-- Combines several sources ({ days = list, books = list }), renaming book keys
-- through `aliases` (digest -> "tt:<id>"). Day rows with the same date and book
-- are summed; books merged field by field (see STATS.md).
function M.merge(sources, aliases)
    aliases = aliases or {}
    local days, order, books = {}, {}, {}
    for _, src in ipairs(sources) do
        for _, r in ipairs(src.days or {}) do
            local key = aliases[r.book] or r.book
            if type(r.date) == "string" and key then
                local id = r.date .. "|" .. key
                local d = days[id]
                if not d then
                    d = { date = r.date, book = key, seconds = 0, pages = 0, hours = zeroHours() }
                    days[id] = d
                    order[#order + 1] = id
                end
                d.seconds = d.seconds + (tonumber(r.seconds) or 0)
                d.pages = d.pages + (tonumber(r.pages) or 0)
                addHours(d.hours, r.hours)
            end
        end
        for _, b in ipairs(src.books or {}) do
            local key = aliases[b.book] or b.book
            if key then
                local copy = {}
                for k, v in pairs(b) do copy[k] = v end
                copy.book = key
                books[key] = mergeBook(books[key], copy)
            end
        end
    end
    local list = {}
    for _, id in ipairs(order) do list[#list + 1] = days[id] end
    return { days = list, books = books }
end

-- ---- the model --------------------------------------------------------------------------

M.MILESTONES = { 1, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10000 }

-- Runs of consecutive integers in a sorted list: { {from, to, len}, ... }.
local function runs(sorted)
    local out, cur = {}, nil
    for _, n in ipairs(sorted) do
        if cur and n == cur.to + 1 then
            cur.to, cur.len = n, cur.len + 1
        elseif not cur or n ~= cur.to then
            cur = { from = n, to = n, len = 1 }
            out[#out + 1] = cur
        end
    end
    return out
end
M.runs = runs

--[[
Builds everything the views need.
  data   { days = list, books = map key -> book }   (from M.merge)
  opts   { today = "YYYY-MM-DD", goal = number }
]]
function M.build(data, opts)
    opts = opts or {}
    local today = opts.today or os.date("%Y-%m-%d")
    local T = M.dayNum(today)
    local model = {
        today = today, today_num = T, goal = tonumber(opts.goal) or 0,
        books = data.books or {}, by_date = {}, dates = {}, day_nums = {},
        book_days = {}, hours = zeroHours(), grid = {},
        total = { seconds = 0, pages = 0, days = 0, books = 0 },
        years = {},
    }
    for wd = 1, 7 do model.grid[wd] = zeroHours() end

    local first_seen = {}
    for _, r in ipairs(data.days or {}) do
        local n = M.dayNum(r.date)
        if n and (r.seconds or 0) > 0 then
            local d = model.by_date[r.date]
            if not d then
                d = { date = r.date, n = n, seconds = 0, pages = 0, hours = zeroHours(), books = {} }
                model.by_date[r.date] = d
            end
            d.seconds = d.seconds + r.seconds
            d.pages = d.pages + (r.pages or 0)
            addHours(d.hours, r.hours)
            d.books[r.book] = (d.books[r.book] or 0) + r.seconds
            local list = model.book_days[r.book]
            if not list then
                list = {}
                model.book_days[r.book] = list
            end
            list[#list + 1] = r
            if not first_seen[r.book] or r.date < first_seen[r.book] then first_seen[r.book] = r.date end
        end
    end
    for date in pairs(model.by_date) do model.dates[#model.dates + 1] = date end
    table.sort(model.dates)
    for i, date in ipairs(model.dates) do model.day_nums[i] = model.by_date[date].n end
    for _, list in pairs(model.book_days) do
        table.sort(list, function(a, b) return a.date < b.date end)
    end
    model.first_seen = first_seen

    -- totals, years, hours
    local tot = model.total
    for _, date in ipairs(model.dates) do
        local d = model.by_date[date]
        tot.seconds, tot.pages, tot.days = tot.seconds + d.seconds, tot.pages + d.pages, tot.days + 1
        local y, m = tonumber(date:sub(1, 4)), tonumber(date:sub(6, 7))
        local Y = model.years[y]
        if not Y then
            Y = { year = y, seconds = 0, pages = 0, days = 0, finished = 0, books = {}, months = {} }
            for i = 1, 12 do Y.months[i] = { seconds = 0, pages = 0, days = 0, books = {} } end
            model.years[y] = Y
        end
        Y.seconds, Y.pages, Y.days = Y.seconds + d.seconds, Y.pages + d.pages, Y.days + 1
        local Mo = Y.months[m]
        Mo.seconds, Mo.pages, Mo.days = Mo.seconds + d.seconds, Mo.pages + d.pages, Mo.days + 1
        for key, s in pairs(d.books) do
            Y.books[key] = (Y.books[key] or 0) + s
            Mo.books[key] = (Mo.books[key] or 0) + s
        end
        local wd = M.weekday(d.n)
        for h = 1, 24 do
            model.hours[h] = model.hours[h] + d.hours[h]
            model.grid[wd][h] = model.grid[wd][h] + d.hours[h]
        end
    end
    for _ in pairs(first_seen) do tot.books = tot.books + 1 end
    tot.first_date = model.dates[1]

    -- finished books (sorted by time)
    model.finished = {}
    for key, b in pairs(model.books) do
        local f = tonumber(b.finished_at) or 0
        if f > 0 then
            model.finished[#model.finished + 1] = { book = key, at = f, date = M.localDate(f) }
        end
    end
    table.sort(model.finished, function(a, b) return a.at < b.at end)
    for _, f in ipairs(model.finished) do
        local y = tonumber(f.date:sub(1, 4))
        if not model.years[y] then
            model.years[y] = { year = y, seconds = 0, pages = 0, days = 0, finished = 0, books = {}, months = {} }
            for i = 1, 12 do model.years[y].months[i] = { seconds = 0, pages = 0, days = 0, books = {} } end
        end
        model.years[y].finished = model.years[y].finished + 1
    end
    tot.finished = #model.finished

    -- daily streaks
    local dr = runs(model.day_nums)
    model.daily_runs = dr
    local best = nil
    for _, r in ipairs(dr) do
        if not best or r.len > best.len then best = r end -- ties: the earliest
    end
    local last = dr[#dr]
    model.streak = {
        current = (last and last.to >= T - 1 and last.to <= T) and last.len or 0,
        current_from = last and last.to >= T - 1 and last.to <= T and last.from or nil,
        best = best and best.len or 0,
        best_from = best and best.from, best_to = best and best.to,
    }
    -- weekly streaks
    local weeks, seen = {}, {}
    for _, n in ipairs(model.day_nums) do
        local w = M.weekOf(n)
        if not seen[w] then
            seen[w] = true
            weeks[#weeks + 1] = w
        end
    end
    local wr = runs(weeks)
    model.weekly_runs = wr
    local wbest = nil
    for _, r in ipairs(wr) do
        if not wbest or r.len > wbest.len then wbest = r end
    end
    local W = M.weekOf(T)
    local wlast = wr[#wr]
    model.streak.week_current = (wlast and wlast.to >= W - 1 and wlast.to <= W) and wlast.len or 0
    model.streak.week_best = wbest and wbest.len or 0
    model.streak.week_best_from = wbest and wbest.from
    model.streak.week_best_to = wbest and wbest.to

    -- last 7 days and the 7 before
    local function span(from, to)
        local s, p, list = 0, 0, {}
        for n = from, to do
            local d = model.by_date[M.dateOf(n)]
            local row = { date = M.dateOf(n), n = n, seconds = d and d.seconds or 0, pages = d and d.pages or 0 }
            list[#list + 1] = row
            s, p = s + row.seconds, p + row.pages
        end
        return list, s, p
    end
    local l7, s7, p7 = span(T - 6, T)
    local _, sp, pp = span(T - 13, T - 7)
    model.last7 = { days = l7, seconds = s7, pages = p7, avg_seconds = s7 / 7, avg_pages = p7 / 7,
        prev_seconds = sp, prev_pages = pp,
        change = sp > 0 and (s7 - sp) / sp * 100 or nil }
    local td = model.by_date[today]
    model.today_seconds, model.today_pages = td and td.seconds or 0, td and td.pages or 0

    -- records
    local rec = { day_seconds = 0, day_pages = 0 }
    for _, date in ipairs(model.dates) do
        local d = model.by_date[date]
        if d.seconds > rec.day_seconds then rec.day_seconds, rec.day_seconds_date = d.seconds, date end
        if d.pages > rec.day_pages then rec.day_pages, rec.day_pages_date = d.pages, date end
    end
    local hours = tot.seconds / 3600
    for _, m in ipairs(M.MILESTONES) do
        if hours >= m then rec.milestone_last = m elseif not rec.milestone_next then rec.milestone_next = m end
    end
    rec.milestone_left = rec.milestone_next and rec.milestone_next - hours or nil
    model.records = rec

    return model
end

-- ---- per period ---------------------------------------------------------------------------

-- Books read in a year (month = nil) or a month: list of { book, seconds, finished }.
function M.booksIn(model, year, month)
    local Y = model.years[year]
    local src = Y and (month and Y.months[month].books or Y.books) or {}
    local out = {}
    for key, s in pairs(src) do
        out[#out + 1] = { book = key, seconds = s, info = model.books[key] or { book = key } }
    end
    table.sort(out, function(a, b) return a.seconds > b.seconds end)
    return out
end

-- Books finished in a year, in order.
function M.finishedIn(model, year)
    local out = {}
    for _, f in ipairs(model.finished) do
        if tonumber(f.date:sub(1, 4)) == year then out[#out + 1] = f end
    end
    return out
end

-- Years with any reading or finished book, newest first.
function M.yearList(model)
    local ys = {}
    for y in pairs(model.years) do ys[#ys + 1] = y end
    table.sort(ys, function(a, b) return a > b end)
    return ys
end

-- ---- one book --------------------------------------------------------------------------

--[[
Pace and expected finish of a book (STATS.md §2). `live` (optional) overrides
the stored page count / progress with the open document's.
]]
function M.bookStats(model, key, live)
    local b = model.books[key] or { book = key }
    local rows = model.book_days[key] or {}
    local seconds, pages = 0, 0
    for _, r in ipairs(rows) do seconds, pages = seconds + r.seconds, pages + (r.pages or 0) end
    local total_pages = live and live.pages or tonumber(b.pages) or 0
    local progress = live and live.progress or tonumber(b.progress) or 0
    local st = { book = key, info = b, seconds = seconds, pages = pages, days = #rows,
        total_pages = total_pages, progress = progress,
        first_date = rows[1] and rows[1].date, last_date = rows[#rows] and rows[#rows].date }
    st.pace = seconds > 0 and pages / (seconds / 3600) or nil -- pages per hour
    if total_pages > 0 then
        local exact_left = math.max(0, total_pages * (1 - progress))
        st.pages_left = floor(exact_left + 0.5)
        if st.pace and st.pace > 0 then st.seconds_left = exact_left / st.pace * 3600 end
        local n, p = 0, 0
        for i = #rows, math.max(1, #rows - 13), -1 do n, p = n + 1, p + (rows[i].pages or 0) end
        if n > 0 and p > 0 and st.pages_left > 0 then
            st.per_day = p / n
            st.eta_days = math.ceil(st.pages_left / st.per_day)
            st.eta_date = M.dateOf(model.today_num + st.eta_days)
        end
    end
    local t = nil
    for _, r in ipairs(rows) do if r.date == model.today then t = r end end
    st.today_seconds, st.today_pages = t and t.seconds or 0, t and t.pages or 0
    st.avg_seconds = #rows > 0 and seconds / #rows or 0
    return st
end

-- ---- formatting (English) ----------------------------------------------------------

function M.duration(seconds, long)
    seconds = floor((seconds or 0) + 0.5)
    local h, m = floor(seconds / 3600), floor(seconds % 3600 / 60)
    if h > 0 then
        if long then
            return string.format("%d %s %d %s", h, h == 1 and "hr" or "hrs", m, m == 1 and "min" or "mins")
        end
        return m > 0 and string.format("%dh %02dm", h, m) or string.format("%dh", h)
    end
    if m > 0 or seconds >= 60 then return string.format("%d min", m) end
    return seconds > 0 and "< 1 min" or "0 min"
end

function M.hours(seconds)
    local h = (seconds or 0) / 3600
    if h >= 100 then return string.format("%d hrs", floor(h + 0.5)) end
    local s = string.format("%.1f", h)
    return s .. (s == "1.0" and " hr" or " hrs")
end

function M.number(n)
    n = floor((n or 0) + 0.5)
    local s = tostring(n)
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

M.WEEKDAYS = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }
M.MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
M.MONTHS_FULL = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" }

function M.shortDate(date)
    if not date then return "—" end
    local y, m, d = date:match("^(%d+)-(%d+)-(%d+)$")
    local mon = M.MONTHS[tonumber(m)]
    if not mon then return date end
    return string.format("%s %d, %s", mon, tonumber(d), y)
end

return M
