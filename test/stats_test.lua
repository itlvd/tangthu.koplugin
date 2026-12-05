-- Tests of the reading statistics numbers (tangthu_stats/data.lua and
-- achievements.lua): plain Lua, no KOReader module needed.
-- Run with test/run.sh, or: luajit test/stats_test.lua .

local plugin_dir = assert(arg[1], "usage: luajit stats_test.lua <plugin dir>")
package.path = plugin_dir .. "/?.lua;" .. package.path

local Data = require("tangthu_stats/data")
local Ach = require("tangthu_stats/achievements")

local failures = 0
local function check(cond, msg)
    if not cond then
        failures = failures + 1
        print("FAIL: " .. msg)
    end
end
local function eq(a, b, msg) check(a == b, msg .. ": expected " .. tostring(b) .. ", got " .. tostring(a)) end

-- ---- calendar ---------------------------------------------------------------------------

eq(Data.dayNum("1970-01-01"), 0, "epoch")
eq(Data.dateOf(Data.dayNum("2024-02-29")), "2024-02-29", "leap day round trip")
eq(Data.dateOf(Data.dayNum("2026-12-31") + 1), "2027-01-01", "year rollover")
eq(Data.weekday(Data.dayNum("2026-12-07")), 1, "2026-12-07 is a Monday")
eq(Data.weekday(Data.dayNum("2026-12-06")), 7, "2026-12-06 is a Sunday")
eq(Data.weekOf(Data.dayNum("2026-12-07")) - Data.weekOf(Data.dayNum("2026-12-06")), 1, "a week starts on Monday")
eq(Data.weekOf(Data.dayNum("2026-12-13")), Data.weekOf(Data.dayNum("2026-12-07")), "Sunday ends the week")
eq(Data.daysInMonth(2024, 2), 29, "February 2024")
eq(Data.daysInMonth(2026, 12), 31, "December")
eq(Data.number(1234567), "1,234,567", "thousands separator")
eq(Data.duration(3725), "1h 02m", "short duration")
eq(Data.duration(3725, true), "1 hr 2 mins", "long duration")
eq(Data.hours(3600), "1.0 hr", "singular hours")
eq(Data.hours(5400), "1.5 hrs", "plural hours")
eq(Data.shortDate("2026-12-05"), "Dec 5, 2026", "short date")

-- ---- merge --------------------------------------------------------------------------------

local function hours(at, s)
    local h = {}
    for i = 1, 24 do h[i] = 0 end
    h[at + 1] = s
    return h
end

local kindle = {
    days = {
        { date = "2026-12-01", book = "aaaa", seconds = 600, pages = 10, hours = hours(21, 600) },
        { date = "2026-12-02", book = "aaaa", seconds = 1200, pages = 20, hours = hours(1, 1200) },
    },
    books = { { book = "aaaa", title = "Gió", authors = "", pages = 300, progress = 0.5, finished_at = 0,
        first_read = 100, last_read = 200 } },
}
local web = {
    days = { { date = "2026-12-02", book = "tt:gio", seconds = 300, pages = 2, hours = hours(1, 300) } },
    books = { { book = "tt:gio", title = "Gió (web)", authors = "Ẩn danh", pages = 0, progress = 0.7, finished_at = 0,
        first_read = 50, last_read = 300 } },
}
local merged = Data.merge({ kindle, web }, { aaaa = "tt:gio" })
eq(#merged.days, 2, "rows of the same date and book are summed")
local b = merged.books["tt:gio"]
check(b ~= nil, "book renamed through the alias")
eq(b.title, "Gió (web)", "title from the most recently read")
eq(b.authors, "Ẩn danh", "an empty field never wins")
eq(b.pages, 300, "a page count of 0 is unknown")
eq(b.progress, 0.7, "progress = max")
eq(b.first_read, 50, "first_read = min")
for _, d in ipairs(merged.days) do
    if d.date == "2026-12-02" then
        eq(d.seconds, 1500, "seconds summed")
        eq(d.pages, 22, "pages summed")
        eq(d.hours[2], 1500, "hours summed")
    end
end

-- ---- model ---------------------------------------------------------------------------------

-- A history: Mon 2026-11-02 .. ; reading days chosen to test streaks.
local days = {}
local function day(date, key, s, p, h)
    days[#days + 1] = { date = date, book = key, seconds = s, pages = p, hours = hours(h or 20, s) }
end
-- run of 3 days (2026-11-02..04), gap, run of 5 days (11-10..14, Tue..Sat), gap,
-- today-1 and today (current streak 2), today = 2026-12-05 (Saturday)
day("2026-11-02", "b1", 3600, 40)
day("2026-11-03", "b1", 1800, 20)
day("2026-11-04", "b1", 7200, 90, 2)   -- 2 h at 02:00: night owl
day("2026-11-10", "b2", 600, 5)
day("2026-11-11", "b2", 600, 5)
day("2026-11-12", "b2", 600, 5)
day("2026-11-13", "b2", 600, 5)
day("2026-11-14", "b2", 9000, 120)     -- Saturday 2.5 h
day("2026-11-15", "b2", 1800, 10, 5)   -- Sunday 0.5 h at 05:00: weekend = 3 h; early bird
day("2026-12-04", "b3", 300, 3)
day("2026-12-05", "b3", 900, 12)
day("2026-12-05", "b1", 0, 7)          -- a 0-second row counts nowhere
local books = {
    b1 = { book = "b1", title = "Một", pages = 600, progress = 1, finished_at = os.time{ year = 2026, month = 11, day = 4, hour = 23 }, first_read = 0, last_read = 0 },
    b2 = { book = "b2", title = "Hai", pages = 150, progress = 1, finished_at = os.time{ year = 2026, month = 11, day = 15, hour = 12 }, first_read = 0, last_read = 0 },
    b3 = { book = "b3", title = "Ba", pages = 100, progress = 0.25, finished_at = 0, first_read = 0, last_read = 0 },
}
local model = Data.build({ days = days, books = books }, { today = "2026-12-05", goal = 2 })

eq(model.total.days, 11, "reading days")
eq(model.total.seconds, 3600 + 1800 + 7200 + 4 * 600 + 9000 + 1800 + 300 + 900, "total seconds")
eq(model.total.pages, 40 + 20 + 90 + 20 + 120 + 10 + 3 + 12, "0-second rows add no pages")
eq(model.total.books, 3, "distinct books read")
eq(model.total.finished, 2, "finished books")
eq(model.total.first_date, "2026-11-02", "first date")
eq(model.streak.current, 2, "current daily streak ends today")
eq(model.streak.best, 6, "best daily streak")
eq(Data.dateOf(model.streak.best_from), "2026-11-10", "best streak start")
eq(Data.dateOf(model.streak.best_to), "2026-11-15", "best streak end")
-- weeks: 11-02 week, 11-09 week (10..15) → run of 2; 11-30 week (12-04, 12-05) → run of 1 current
eq(model.streak.week_best, 2, "best weekly streak")
eq(model.streak.week_current, 1, "current weekly streak")
eq(model.last7.seconds, 1200, "last 7 days")
eq(model.last7.days[7].date, "2026-12-05", "the chart ends today")
eq(model.last7.prev_seconds, 0, "previous 7 days")
check(model.last7.change == nil, "no change without a previous week")
eq(model.records.day_seconds, 9000, "longest day")
eq(model.records.day_seconds_date, "2026-11-14", "longest day date")
eq(model.records.day_pages, 120, "most pages")
eq(model.records.milestone_last, 5, "last milestone")
eq(model.records.milestone_next, 10, "next milestone")
eq(model.years[2026].months[11].days, 9, "November reading days")
eq(model.years[2026].finished, 2, "finished this year")
eq(model.hours[3], 7200, "time at 02:00")

-- yesterday-only still counts as current
local m2 = Data.build({ days = days, books = books }, { today = "2026-12-06" })
eq(m2.streak.current, 2, "not reading yet today keeps the streak")
local m3 = Data.build({ days = days, books = books }, { today = "2026-12-07" })
eq(m3.streak.current, 0, "a missed day breaks it")

-- book pace / expected finish
local st = Data.bookStats(model, "b3")
eq(st.pages, 15, "book pages read")
eq(math.floor(st.pace + 0.5), 45, "pace = pages per hour")
eq(st.pages_left, 75, "pages left")
eq(st.eta_days, 10, "eta = ceil(75 / 7.5)")
eq(st.eta_date, "2026-12-15", "eta date")
eq(st.today_seconds, 900, "today's time on the book")

-- ---- achievements ----------------------------------------------------------------------------

local items, summary = Ach.evaluate(model, 2)
eq(#Ach.LIST, 45, "45 achievements")
local by = {}
for _, it in ipairs(items) do by[it.def.id] = it end
eq(by.books_1.date, "2026-11-04", "first finished book")
check(not by.books_5.unlocked and by.books_5.value == 2, "books_5 locked, 2 / 5")
eq(by.hours_1.date, "2026-11-02", "1 hour reached on the first day")
eq(by.hours_10.unlocked, false, "10 h not reached")
eq(by.streak_3.date, "2026-11-04", "3-day streak date = start + 2")
eq(by.streak_7.unlocked, false, "no 7-day streak")
eq(by.day_time_60.date, "2026-11-02", "1 h in a day")
eq(by.day_time_180.unlocked, false, "never 3 h in a day")
eq(by.day_pages_100.date, "2026-11-14", "100 pages in a day")
eq(by.night_owl.date, "2026-11-04", "night owl")
eq(by.early_bird.date, "2026-11-15", "early bird (05:00)")
eq(by.weekend_reader.date, "2026-11-15", "weekend: Saturday + Sunday reach 3 h on Sunday")
eq(by.book_in_week.date, "2026-11-04", "book_in_week: b1 read 11-02..11-04")
eq(by.book_in_day.unlocked, false, "no book finished the day it started")
eq(by.long_book.date, "2026-11-04", "600-page book")
eq(by.goal_reached.date, "2026-11-15", "goal of 2 reached with the second book")
eq(by.variety_10.value, 3, "3 distinct books")
eq(by.wstreak_4.value, 2, "weekly streak value")
eq(Ach.progressText(by.day_time_180), "150 / 180 min", "progress text in minutes")
eq(summary.total, 45, "summary total")
eq(by.days_10.date, "2026-12-04", "10th reading day")
eq(summary.latest.date, "2026-12-04", "latest unlocked")
local _, no_goal = Ach.evaluate(model, 0)
check(no_goal.unlocked == summary.unlocked - 1, "no goal: goal_reached locked")

if failures > 0 then
    print(failures .. " failure(s)")
    os.exit(1)
end
print("stats tests: all passed")
