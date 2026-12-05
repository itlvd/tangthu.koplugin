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
    def("books_1", "Cuốn sách đầu tiên", "Đọc xong 1 cuốn sách", "books", 1, "cuốn"),
    def("books_5", "Năm cuốn", "Đọc xong 5 cuốn sách", "books", 5, "cuốn"),
    def("books_10", "Mười cuốn", "Đọc xong 10 cuốn sách", "books", 10, "cuốn"),
    def("books_25", "Mọt sách", "Đọc xong 25 cuốn sách", "books", 25, "cuốn"),
    def("books_50", "Tủ sách biết đi", "Đọc xong 50 cuốn sách", "books", 50, "cuốn"),
    def("books_100", "Trăm cuốn", "Đọc xong 100 cuốn sách", "books", 100, "cuốn"),
    def("hours_1", "Giờ đầu tiên", "Đọc tổng cộng 1 giờ", "hours", 1, "giờ"),
    def("hours_10", "Mười giờ", "Đọc tổng cộng 10 giờ", "hours", 10, "giờ"),
    def("hours_50", "Năm mươi giờ", "Đọc tổng cộng 50 giờ", "hours", 50, "giờ"),
    def("hours_100", "Trăm giờ", "Đọc tổng cộng 100 giờ", "hours", 100, "giờ"),
    def("hours_250", "Hai trăm rưỡi giờ", "Đọc tổng cộng 250 giờ", "hours", 250, "giờ"),
    def("hours_500", "Năm trăm giờ", "Đọc tổng cộng 500 giờ", "hours", 500, "giờ"),
    def("hours_1000", "Nghìn giờ", "Đọc tổng cộng 1000 giờ", "hours", 1000, "giờ"),
    def("pages_100", "Trăm trang", "Đọc tổng cộng 100 trang", "pages", 100, "trang"),
    def("pages_1000", "Nghìn trang", "Đọc tổng cộng 1.000 trang", "pages", 1000, "trang"),
    def("pages_5000", "Năm nghìn trang", "Đọc tổng cộng 5.000 trang", "pages", 5000, "trang"),
    def("pages_10000", "Vạn trang", "Đọc tổng cộng 10.000 trang", "pages", 10000, "trang"),
    def("pages_50000", "Năm vạn trang", "Đọc tổng cộng 50.000 trang", "pages", 50000, "trang"),
    def("days_10", "Mười ngày đọc", "Đọc vào 10 ngày khác nhau", "days", 10, "ngày"),
    def("days_100", "Trăm ngày đọc", "Đọc vào 100 ngày khác nhau", "days", 100, "ngày"),
    def("days_365", "Một năm ngày đọc", "Đọc vào 365 ngày khác nhau", "days", 365, "ngày"),
    def("days_1000", "Nghìn ngày đọc", "Đọc vào 1.000 ngày khác nhau", "days", 1000, "ngày"),
    def("streak_3", "Khởi động", "Đọc 3 ngày liền", "streak", 3, "ngày"),
    def("streak_7", "Một tuần không nghỉ", "Đọc 7 ngày liền", "streak", 7, "ngày"),
    def("streak_30", "Một tháng không nghỉ", "Đọc 30 ngày liền", "streak", 30, "ngày"),
    def("streak_100", "Trăm ngày không nghỉ", "Đọc 100 ngày liền", "streak", 100, "ngày"),
    def("streak_365", "Cả năm không nghỉ", "Đọc 365 ngày liền", "streak", 365, "ngày"),
    def("wstreak_4", "Một tháng đều đặn", "Tuần nào cũng đọc, 4 tuần liền", "wstreak", 4, "tuần"),
    def("wstreak_12", "Một quý đều đặn", "Tuần nào cũng đọc, 12 tuần liền", "wstreak", 12, "tuần"),
    def("wstreak_52", "Một năm đều đặn", "Tuần nào cũng đọc, 52 tuần liền", "wstreak", 52, "tuần"),
    def("day_time_60", "Một giờ trọn vẹn", "Đọc 1 giờ trong một ngày", "day_time", 3600, "phút"),
    def("day_time_180", "Say sưa", "Đọc 3 giờ trong một ngày", "day_time", 10800, "phút"),
    def("day_time_360", "Không rời trang sách", "Đọc 6 giờ trong một ngày", "day_time", 21600, "phút"),
    def("day_pages_50", "Năm mươi trang một ngày", "Đọc 50 trang trong một ngày", "day_pages", 50, "trang"),
    def("day_pages_100", "Trăm trang một ngày", "Đọc 100 trang trong một ngày", "day_pages", 100, "trang"),
    def("day_pages_200", "Hai trăm trang một ngày", "Đọc 200 trang trong một ngày", "day_pages", 200, "trang"),
    def("night_owl", "Cú đêm", "Đọc ít nhất 10 phút từ 0 giờ đến 4 giờ sáng", "night_owl", 1),
    def("early_bird", "Dậy sớm", "Đọc ít nhất 10 phút từ 4 giờ đến 7 giờ sáng", "early_bird", 1),
    def("variety_10", "Đọc đa dạng", "Đọc 10 cuốn sách khác nhau", "variety", 10, "cuốn"),
    def("variety_50", "Nhà sưu tầm", "Đọc 50 cuốn sách khác nhau", "variety", 50, "cuốn"),
    def("weekend_reader", "Cuối tuần bên sách", "Đọc 3 giờ trong một cuối tuần (thứ Bảy và Chủ nhật)", "weekend", 1),
    def("book_in_week", "Đọc một mạch", "Đọc xong một cuốn trong vòng 7 ngày kể từ lúc bắt đầu", "book_in_week", 1),
    def("book_in_day", "Trong một ngày", "Bắt đầu và đọc xong một cuốn trong cùng một ngày", "book_in_day", 1),
    def("long_book", "Sách dày", "Đọc xong một cuốn từ 500 trang", "long_book", 1),
    def("goal_reached", "Về đích", "Đạt mục tiêu đọc của một năm", "goal_reached", 1),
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

-- "6 / 365 ngày", "45 / 60 phút", "1,5 / 10 giờ".
function M.progressText(item)
    local a = item.def
    if a.kind == "day_time" then
        return string.format("%d / %d phút", math.floor(item.value / 60), a.target / 60)
    elseif a.kind == "hours" then
        return string.format("%s / %d giờ", (string.format("%.1f", item.value):gsub("%.", ",")), a.target)
    elseif a.unit then
        return string.format("%s / %s %s", Data.number(item.value), Data.number(a.target), a.unit)
    end
    return item.unlocked and "Đã đạt" or "Chưa đạt"
end

return M
