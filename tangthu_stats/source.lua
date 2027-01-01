--[[--
Reading statistics: where the rows come from.

  * this device: KOReader's own statistics database (statistics.sqlite3,
    written by the built-in Statistics plugin). It is only ever read. What was
    read is kept in a cache file and refreshed incrementally (only the days
    since the last scan are queried again; a full rescan once a week picks up
    statistics deleted in KOReader).
  * the reader's other devices and the website: what the server returned at
    the last sync, kept in the same cache file.
]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local Data = require("tangthu_stats/data")
local logger = require("logger")

local M = { revision = 0 }

M.FULL_RESCAN = 7 * 86400

function M.dbPath() return DataStorage:getSettingsDir() .. "/statistics.sqlite3" end

local function exists(path)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if ok and lfs then return lfs.attributes(path, "mode") == "file" end
    local f = io.open(path, "rb")
    if f then f:close() end
    return f ~= nil
end

function M.hasDb() return exists(M.dbPath()) end

-- ---- cache ----------------------------------------------------------------------------

local cache_obj, cache

function M.cache()
    if not cache then
        cache_obj = LuaSettings:open(DataStorage:getSettingsDir() .. "/tangthu_stats.lua")
        cache = {
            days = cache_obj:readSetting("days", {}),     -- "date|md5" -> day row
            books = cache_obj:readSetting("books", {}),   -- md5 -> book
            meta = cache_obj:readSetting("meta", {}),     -- scanned, full_at, uploaded, ...
            remote = cache_obj:readSetting("remote", {}), -- books, days, goal, aliases, fetched_at
        }
    end
    return cache
end

function M.save()
    if not cache_obj then return end
    M.revision = M.revision + 1
    cache_obj:saveSetting("days", cache.days)
    cache_obj:saveSetting("books", cache.books)
    cache_obj:saveSetting("meta", cache.meta)
    cache_obj:saveSetting("remote", cache.remote)
    cache_obj:flush()
end

-- Forgets everything (sign-out keeps nothing from another account).
function M.reset(keep_local)
    local c = M.cache()
    if not keep_local then
        c.days, c.books, c.meta = {}, {}, {}
    else
        c.meta.uploaded, c.meta.uploaded_full, c.meta.attempted = nil, nil, nil
    end
    c.remote = {}
    M.save()
end

-- ---- SQLite ------------------------------------------------------------------------------

-- Rows of a query as arrays of `ncol` values (numbers converted).
local function query(conn, sql, ncol)
    local res, n = conn:exec(sql)
    local out = {}
    if not res or not n or n == 0 then return out end
    for i = 1, n do
        local r = {}
        for j = 1, ncol do
            local v = res[j] and res[j][i]
            if type(v) == "cdata" then v = tonumber(v) end
            r[j] = v
        end
        out[i] = r
    end
    return out
end
M._query = query

local function openDb()
    if not M.hasDb() then return nil end
    local ok, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not ok then return nil end
    local conn = SQ3.open(M.dbPath())
    if conn then pcall(conn.exec, conn, "PRAGMA busy_timeout=3000; PRAGMA temp_store=MEMORY;") end
    return conn
end

local function clean(s)
    if type(s) ~= "string" then return nil end
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" or s == "N/A" then return nil end
    return s
end

-- Midnight (local) of the day before `t`.
local function dayBefore(t)
    local d = os.date("*t", t - 86400)
    return os.time{ year = d.year, month = d.month, day = d.day, hour = 0 }
end

local DAY = "date(p.start_time, 'unixepoch', 'localtime')"

-- Reads the statistics database into the cache: everything (full) or the
-- days since the last scan. Returns true when the database was read.
function M.refresh(force_full, memory_only, quick)
    local c = M.cache()
    local conn = openDb()
    if not conn then return false end
    local now = os.time()
    local full = force_full or not c.meta.scanned or (not quick and now - (c.meta.full_at or 0) > M.FULL_RESCAN)
    local since = full and 0 or dayBefore(c.meta.scanned)
    -- The subprocess shares the old cache at fork time. Only send the
    -- refreshed keys back unless this scan rebuilt the entire database.
    local delta = memory_only and not full and { days = {}, books = {} }
    local ok, err = pcall(function()
        local days = query(conn, string.format([[
            SELECT b.md5, %s, sum(p.duration), count(DISTINCT p.page), max(p.start_time)
            FROM page_stat_data p JOIN book b ON b.id = p.id_book
            WHERE p.start_time >= %d AND b.md5 IS NOT NULL AND b.md5 != ''
            GROUP BY b.md5, 2;]], DAY, since), 5)
        local hours = query(conn, string.format([[
            SELECT b.md5, %s, CAST(strftime('%%H', p.start_time, 'unixepoch', 'localtime') AS INTEGER), sum(p.duration)
            FROM page_stat_data p JOIN book b ON b.id = p.id_book
            WHERE p.start_time >= %d AND b.md5 IS NOT NULL AND b.md5 != ''
            GROUP BY b.md5, 2, 3;]], DAY, since), 4)
        local scope = full and "" or string.format(
            "WHERE b.id IN (SELECT DISTINCT id_book FROM page_stat_data WHERE start_time >= %d)", since)
        local books_sql = [[
            SELECT b.md5, max(b.title), max(b.authors), %s, max(b.pages),
                   min(p.start_time), max(p.start_time + p.duration),
                   max(CASE WHEN p.total_pages > 0 THEN CAST(p.page AS REAL) / p.total_pages END),
                   min(CASE WHEN p.total_pages > 0 AND p.page >= 0.99 * p.total_pages THEN p.start_time END)
            FROM book b JOIN page_stat_data p ON p.id_book = b.id
            %s
            GROUP BY b.md5 HAVING b.md5 IS NOT NULL AND b.md5 != '';]]
        local okb, books = pcall(query, conn, string.format(books_sql, "max(b.series)", scope), 9)
        if not okb then -- databases from before the series column
            books = query(conn, string.format(books_sql, "NULL", scope), 9)
        end

        if full then c.days, c.books = {}, {} end
        local scanned = full and 0 or c.meta.scanned
        local fresh = delta and delta.days or {}
        for _, r in ipairs(days) do
            local md5, date = r[1]:lower(), r[2]
            local id = date .. "|" .. md5
            local row = { date = date, book = md5, seconds = r[3] or 0, pages = r[4] or 0, hours = {} }
            for i = 1, 24 do row.hours[i] = 0 end
            c.days[id] = row
            fresh[id] = row
            if (r[5] or 0) > scanned then scanned = r[5] end
        end
        for _, r in ipairs(hours) do
            local row = fresh[r[2] .. "|" .. r[1]:lower()]
            local h = tonumber(r[3])
            if row and h and h >= 0 and h <= 23 then row.hours[h + 1] = row.hours[h + 1] + (r[4] or 0) end
        end
        for _, r in ipairs(books) do
            local md5 = r[1]:lower()
            local prev = c.books[md5] or {}
            c.books[md5] = {
                book = md5, title = clean(r[2]), authors = clean(r[3]), series = clean(r[4]),
                pages = r[5] or 0, first_read = r[6] or 0, last_read = r[7] or 0,
                progress = math.min(1, r[8] or 0),
                finished_at = r[9] or 0,
                touched = prev.touched,
                marked_at = prev.marked_at, -- set from KOReader's book status
            }
            if delta then delta.books[md5] = c.books[md5] end
        end
        c.meta.scanned = scanned > 0 and scanned or c.meta.scanned
        if full then c.meta.full_at = now end
    end)
    conn:close()
    if not ok then
        logger.warn("KeepaPage: statistics database not read", err)
        return false
    end
    if not memory_only then M.save() end
    return true, delta
end

-- Records KOReader's "Finished" book status (or clears it).
function M.markFinished(md5, at)
    if not md5 then return end
    local c = M.cache()
    md5 = md5:lower()
    local b = c.books[md5]
    if ((b and b.marked_at or 0) > 0) == (at ~= nil) then return end
    if not b then
        b = { book = md5, pages = 0, progress = 0, finished_at = 0, first_read = 0, last_read = 0 }
        c.books[md5] = b
    end
    b.marked_at = at
    b.touched = os.time()
    M.save()
end

-- This device's rows ({ days = list, books = list }) as sent to the server.
function M.localRows(since_date, since_time)
    local c = M.cache()
    local days, books = {}, {}
    for _, row in pairs(c.days) do
        if not since_date or row.date >= since_date then days[#days + 1] = row end
    end
    table.sort(days, function(a, b) return a.date < b.date or (a.date == b.date and a.book < b.book) end)
    for _, b in pairs(c.books) do
        if not since_time or (b.last_read or 0) >= since_time or (b.touched or 0) >= since_time then
            local f = b.finished_at or 0
            local m = b.marked_at or 0
            if m > 0 and (f <= 0 or m < f) then f = m end
            books[#books + 1] = { book = b.book, title = b.title, authors = b.authors, series = b.series,
                pages = b.pages or 0, progress = (m > 0) and 1 or (b.progress or 0), finished_at = f,
                first_read = b.first_read or 0, last_read = b.last_read or 0 }
        end
    end
    return { days = days, books = books }
end

-- Everything merged: this device + the server's (other devices, web).
-- `live` (optional): { book = md5, pages, progress } of the open document.
function M.merged(live)
    local c = M.cache()
    local mine = M.localRows()
    if live and live.book then
        for _, b in ipairs(mine.books) do
            if b.book == live.book then
                if (live.pages or 0) > 0 then b.pages = live.pages end
                b.progress = math.max(b.progress or 0, live.progress or 0)
            end
        end
    end
    local r = c.remote or {}
    return Data.merge({ mine, { days = r.days or {}, books = r.books or {} } }, r.aliases or {})
end

return M
