--[[--
Reading statistics: the 45 achievements (koreader/STATS.md §3, the same list
and rules as the website). Each is evaluated by replaying the history in date
order, which gives the date it was unlocked.
]]

local Data = require("tangthu_stats/data")

local M = {}

-- { id, name, description, kind, target, unit }
local function def(id, name, desc, kind, target, unit)
    return { id = id, name = name, desc = desc, kind = kind, target = target, unit = unit }
end

M.LIST = {
    def("books_1", "First Book", "Finish 1 book", "books", 1, "books"),
    def("books_5", "Five Books", "Finish 5 books", "books", 5, "books"),
    def("books_10", "Ten Books", "Finish 10 books", "books", 10, "books"),
    def("books_25", "Bookworm", "Finish 25 books", "books", 25, "books"),
    def("books_50", "Walking Library", "Finish 50 books", "books", 50, "books"),
    def("books_100", "Centurion Reader", "Finish 100 books", "books", 100, "books"),
    def("hours_1", "First Hour", "Read for 1 hour total", "hours", 1, "hrs"),
    def("hours_10", "Ten Hours", "Read for 10 hours total", "hours", 10, "hrs"),
    def("hours_50", "Fifty Hours", "Read for 50 hours total", "hours", 50, "hrs"),
    def("hours_100", "One Hundred Hours", "Read for 100 hours total", "hours", 100, "hrs"),
    def("hours_250", "250 Hours", "Read for 250 hours total", "hours", 250, "hrs"),
    def("hours_500", "500 Hours", "Read for 500 hours total", "hours", 500, "hrs"),
    def("hours_1000", "One Thousand Hours", "Read for 1,000 hours total", "hours", 1000, "hrs"),
    def("pages_100", "100 Pages", "Read 100 pages total", "pages", 100, "pages"),
    def("pages_1000", "1,000 Pages", "Read 1,000 pages total", "pages", 1000, "pages"),
    def("pages_5000", "5,000 Pages", "Read 5,000 pages total", "pages", 5000, "pages"),
    def("pages_10000", "10,000 Pages", "Read 10,000 pages total", "pages", 10000, "pages"),
    def("pages_50000", "50,000 Pages", "Read 50,000 pages total", "pages", 50000, "pages"),
    def("days_10", "10 Reading Days", "Read on 10 different days", "days", 10, "days"),
    def("days_100", "100 Reading Days", "Read on 100 different days", "days", 100, "days"),
    def("days_365", "A Year of Reading Days", "Read on 365 different days", "days", 365, "days"),
    def("days_1000", "1,000 Reading Days", "Read on 1,000 different days", "days", 1000, "days"),
    def("streak_3", "Warm-Up", "Read 3 days in a row", "streak", 3, "days"),
    def("streak_7", "Unbroken Week", "Read 7 days in a row", "streak", 7, "days"),
    def("streak_30", "Unbroken Month", "Read 30 days in a row", "streak", 30, "days"),
    def("streak_100", "100-Day Streak", "Read 100 days in a row", "streak", 100, "days"),
    def("streak_365", "Full-Year Streak", "Read 365 days in a row", "streak", 365, "days"),
    def("wstreak_4", "Steady Month", "Read every week for 4 consecutive weeks", "wstreak", 4, "weeks"),
    def("wstreak_12", "Steady Quarter", "Read every week for 12 consecutive weeks", "wstreak", 12, "weeks"),
    def("wstreak_52", "Steady Year", "Read every week for 52 consecutive weeks", "wstreak", 52, "weeks"),
    def("day_time_60", "Full Hour", "Read for 1 hour in a single day", "day_time", 3600, "min"),
    def("day_time_180", "Absorbed", "Read for 3 hours in a single day", "day_time", 10800, "min"),
    def("day_time_360", "Unputdownable", "Read for 6 hours in a single day", "day_time", 21600, "min"),
    def("day_pages_50", "50 Pages in a Day", "Read 50 pages in a single day", "day_pages", 50, "pages"),
    def("day_pages_100", "100 Pages in a Day", "Read 100 pages in a single day", "day_pages", 100, "pages"),
    def("day_pages_200", "200 Pages in a Day", "Read 200 pages in a single day", "day_pages", 200, "pages"),
    def("night_owl", "Night Owl", "Read at least 10 minutes between midnight and 4 AM", "night_owl", 1),
    def("early_bird", "Early Bird", "Read at least 10 minutes between 4 AM and 7 AM", "early_bird", 1),
    def("variety_10", "Wide Reader", "Read 10 different books", "variety", 10, "books"),
    def("variety_50", "Book Collector", "Read 50 different books", "variety", 50, "books"),
    def("weekend_reader", "Weekend Reader", "Read 3 hours over a weekend (Saturday and Sunday)", "weekend", 1),
    def("book_in_week", "Page-Turner", "Finish a book within 7 days of starting it", "book_in_week", 1),
    def("book_in_day", "One-Day Read", "Start and finish a book on the same day", "book_in_day", 1),
    def("long_book", "Tome Conqueror", "Finish a book of at least 500 pages", "long_book", 1),
    def("goal_reached", "Goal Reached", "Reach your yearly reading goal", "goal_reached", 1),
}

-- First date at which a running total reaches `target`, over the dates in order.
local function crossing(model, field, target)
    local sum = 0
    for _, date in ipairs(model.dates) do
        sum = sum + model.by_date[date][field]
        if sum >= target then return date end
    end
end

-- First date whose day passes `test`.
local function firstDay(model, test)
    for _, date in ipairs(model.dates) do
        if test(model.by_date[date]) then return date end
    end
end

local function hoursSum(d, from, to)
    local s = 0
    for h = from, to do s = s + d.hours[h + 1] end
    return s
end

-- Finished books with their first reading and finish dates.
local function finishes(model)
    local out = {}
    for _, f in ipairs(model.finished) do
        local b = model.books[f.book] or {}
        local first = model.first_seen[f.book]
        if not first and (tonumber(b.first_read) or 0) > 0 then first = Data.localDate(b.first_read) end
        out[#out + 1] = { book = f.book, date = f.date, first = first, pages = tonumber(b.pages) or 0 }
    end
    return out
end

-- value (number) and unlock date (or nil) of one achievement.
local function evaluate(a, model, goal)
    local k, target = a.kind, a.target
    if k == "books" then
        local f = model.finished
        return #f, f[target] and f[target].date
    elseif k == "hours" then
        return model.total.seconds / 3600, crossing(model, "seconds", target * 3600)
    elseif k == "pages" then
        return model.total.pages, crossing(model, "pages", target)
    elseif k == "days" then
        return #model.dates, model.dates[target]
    elseif k == "streak" then
        for _, r in ipairs(model.daily_runs) do
            if r.len >= target then return model.streak.best, Data.dateOf(r.from + target - 1) end
        end
        return model.streak.best, nil
    elseif k == "wstreak" then
        for _, r in ipairs(model.weekly_runs) do
            if r.len >= target then
                local week = r.from + target - 1
                for i, n in ipairs(model.day_nums) do
                    if Data.weekOf(n) == week then return model.streak.week_best, model.dates[i] end
                end
            end
        end
        return model.streak.week_best, nil
    elseif k == "day_time" then
        return model.records.day_seconds, firstDay(model, function(d) return d.seconds >= target end)
    elseif k == "day_pages" then
        return model.records.day_pages, firstDay(model, function(d) return d.pages >= target end)
    elseif k == "night_owl" or k == "early_bird" then
        local from, to = 0, 3
        if k == "early_bird" then from, to = 4, 6 end
        local date = firstDay(model, function(d) return hoursSum(d, from, to) >= 600 end)
        return date and 1 or 0, date
    elseif k == "variety" then
        local firsts = {}
        for _, date in pairs(model.first_seen) do firsts[#firsts + 1] = date end
        table.sort(firsts)
        return #firsts, firsts[target]
    elseif k == "weekend" then
        for _, date in ipairs(model.dates) do
            local d = model.by_date[date]
            local wd = Data.weekday(d.n)
            if wd == 6 or wd == 7 then
                local sat = wd == 6 and d or model.by_date[Data.dateOf(d.n - 1)]
                local sat_s = sat and sat.seconds or 0
                if wd == 6 and sat_s >= 10800 then return 1, date end
                if wd == 7 and sat_s + d.seconds >= 10800 then return 1, date end
            end
        end
        return 0, nil
    elseif k == "book_in_week" or k == "book_in_day" or k == "long_book" then
        local best = nil
        for _, f in ipairs(finishes(model)) do
            local ok
            if k == "long_book" then
                ok = f.pages >= 500
            elseif f.first then
                local diff = Data.dayNum(f.date) - Data.dayNum(f.first)
                ok = (k == "book_in_week" and diff <= 7) or (k == "book_in_day" and diff == 0)
            end
            if ok and (not best or f.date < best) then best = f.date end
        end
        return best and 1 or 0, best
    elseif k == "goal_reached" then
        if not goal or goal <= 0 then return 0, nil end
        local per_year, best = {}, nil
        for _, f in ipairs(model.finished) do
            local y = f.date:sub(1, 4)
            per_year[y] = (per_year[y] or 0) + 1
            if per_year[y] == goal and (not best or f.date < best) then best = f.date end
        end
        return best and 1 or 0, best
    end
    return 0, nil
end

--[[
All achievements: { def, value, target, unlocked, date, progress (0..1) },
in list order, plus a summary { unlocked = n, total = n, latest = item }.
]]
function M.evaluate(model, goal)
    local items, unlocked, latest = {}, 0, nil
    for _, a in ipairs(M.LIST) do
        local value, date = evaluate(a, model, goal)
        local item = { def = a, value = value or 0, target = a.target, unlocked = date ~= nil, date = date }
        item.progress = item.unlocked and 1 or math.min(1, (item.value or 0) / a.target)
        if item.unlocked then
            unlocked = unlocked + 1
            if not latest or date > latest.date then latest = item end
        end
        items[#items + 1] = item
    end
    return items, { unlocked = unlocked, total = #M.LIST, latest = latest }
end

-- "6 / 365 days", "45 / 60 min", "1.5 / 10 hrs".
function M.progressText(item)
    local a = item.def
    if a.kind == "day_time" then
        return string.format("%d / %d min", math.floor(item.value / 60), a.target / 60)
    elseif a.kind == "hours" then
        return string.format("%.1f / %d hrs", item.value, a.target)
    elseif a.unit then
        return string.format("%s / %s %s", Data.number(item.value), Data.number(a.target), a.unit)
    end
    return item.unlocked and "Unlocked" or "Locked"
end

return M
