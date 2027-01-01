--[[--
Reading statistics inside the KeepaPage plugin: the popups, the menu, the
upload to the website and the sleep screen. Mixed into the plugin class by
main.lua (TangThu methods), so it shares the account and the HTTP client.

Sleep screen: "tangthu" is a sleep screen type of its own. Core's
Screensaver resolves unknown types to nothing, so Screensaver.show is wrapped
once: for our type it builds the statistics widget and hands it to core
through the "readingprogress" path (the one the Statistics plugin uses), so
core still does everything else (message, lock gesture, closing, delays).
]]

local DataStorage = require("datastorage")
local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local Data = require("tangthu_stats/data")
local Source = require("tangthu_stats/source")

local SLEEP_TYPE = "tangthu"
-- Other devices' rows are fetched at most this often (they change slowly).
local FETCH_EVERY = 3600
-- A full upload (rows deleted on this device disappear on the website too).
local FULL_UPLOAD_EVERY = 30 * 86400

local M = {}

local function info(text, timeout)
    UIManager:show(require("ui/widget/infomessage"):new{ text = text, timeout = timeout })
end

local function views() return require("tangthu_stats/views") end
local function achievements() return require("tangthu_stats/achievements") end

-- ---- sleep screen hook ------------------------------------------------------------------------

local function patchScreensaver()
    local ok, Screensaver = pcall(require, "ui/screensaver")
    if not ok or type(Screensaver) ~= "table" or Screensaver._tangthu_patched then return end
    Screensaver._tangthu_patched = true
    local orig_show = Screensaver.show
    Screensaver.show = function(ss, ...)
        if ss.screensaver_type ~= SLEEP_TYPE then return orig_show(ss, ...) end
        local plugin = ss.ui and ss.ui.tangthu
        local widget
        if plugin and plugin.statsSleepWidget then
            local okw, w = pcall(plugin.statsSleepWidget, plugin)
            if okw then widget = w else logger.warn("KeepaPage: sleep screen not drawn", w) end
        end
        if not widget then
            ss.screensaver_type = "disable"
            return orig_show(ss, ...)
        end
        local real = rawget(ss.ui, "statistics")
        ss.screensaver_type = "readingprogress"
        ss.ui.statistics = { onShowReaderProgress = function() return widget end }
        local okc, err = pcall(orig_show, ss, ...)
        ss.ui.statistics = real
        if not okc then error(err) end
    end
end
M.patchScreensaver = patchScreensaver

-- ---- methods mixed into the plugin ------------------------------------------------------------

local P = {}

function P:statsInit()
    patchScreensaver()
    self.settings.sleep_content = self.settings.sleep_content or "overview"
    self.settings.sleep_background = self.settings.sleep_background or "white"
end

function P:statsSyncOn()
    return self:signedIn() and self.settings.sync_stats ~= false and not self.stats_unsupported
end

function P:hasDocument()
    return self.ui and self.ui.document ~= nil
end

-- Writes the running reading session to KOReader's statistics database.
function P:flushReadingSession()
    local st = self.ui and self.ui.statistics
    if self:hasDocument() and st and st.insertDB then pcall(st.insertDB, st) end
end

-- The open document as the statistics see it (or nil).
function P:liveBook()
    if not self:hasDocument() then return nil end
    local key = self:digest()
    if not key then return nil end
    local ok, progress, percent = pcall(self.position, self)
    local pages = self.ui.document.getPageCount and self.ui.document:getPageCount() or 0
    local props = self.ui.doc_props or {}
    local live = { book = key:lower(), pages = pages, progress = ok and percent or 0 }
    local chapter_left
    if self.ui.toc and self.ui.toc.getChapterPagesLeft then
        local okc, left = pcall(self.ui.toc.getChapterPagesLeft, self.ui.toc,
            self.ui.getCurrentPage and self.ui:getCurrentPage() or nil, true)
        if okc and tonumber(left) then chapter_left = tonumber(left) end
    end
    return { key = live.book, live = live, title = props.display_title or props.title, authors = props.authors,
        chapter_left = chapter_left, file = self.ui.document.file }
end

-- Remembers the open book: the file manager's sleep screen shows it later.
function P:rememberBook()
    local b = self:liveBook()
    if not b then return end
    local previous = self.settings.last_book or {}
    local current = { key = b.key, title = b.title, authors = b.authors, file = b.file,
        pages = b.live.pages, progress = b.live.progress }
    -- KOReader's book status "Finished" counts as finished.
    local summary = self.ui.doc_settings and self.ui.doc_settings:readSetting("summary")
    local done = type(summary) == "table" and summary.status == "complete"
    Source.markFinished(b.key, done and os.time() or nil)
    if previous.key == current.key and previous.title == current.title and previous.authors == current.authors
            and previous.file == current.file and previous.pages == current.pages
            and previous.progress == current.progress then return end
    self.settings.last_book = current
    self:save()
end

-- Everything the views need. quick = no full rescan (sleep screen).
function P:statsContext(quick, cached)
    if not cached then self:flushReadingSession() end
    local c = Source.cache()
    if not cached then
        Source.refresh(false, false, quick)
    end
    local book = self:liveBook()
    if not book and self.settings.last_book then
        local lb = self.settings.last_book
        book = { key = lb.key, title = lb.title, authors = lb.authors, file = lb.file,
            live = { pages = lb.pages, progress = lb.progress } }
    end
    local remote = c.remote or {}
    if book and remote.aliases and remote.aliases[book.key] then book.key = remote.aliases[book.key] end
    local merged = Source.merged(book and book.live and book.live.book and book.live or nil)
    local goal = self.settings.goal and self.settings.goal.books or 0
    local model = Data.build(merged, { today = os.date("%Y-%m-%d"), goal = goal })
    if book and not model.books[book.key] and not model.book_days[book.key] then
        model.books[book.key] = { book = book.key, title = book.title, authors = book.authors }
    end
    local items, summary = achievements().evaluate(model, goal)
    self.settings.seen_achievements = self.settings.seen_achievements or {}
    local ctx = {
        model = model, achievements = items, summary = summary, book = book,
        seen_achievements = self.settings.seen_achievements,
    }
    ctx.set_goal = function(window) self:goalDialog(window) end
    ctx.reload = function(window)
        Source.refresh(true)
        local fresh = self:statsContext()
        for k, v in pairs(fresh) do ctx[k] = v end
        window:refresh()
        self:toast("Reading statistics reloaded.")
    end
    ctx.on_achievements_seen = function(unlocked)
        for _, it in ipairs(unlocked) do self.settings.seen_achievements[it.def.id] = true end
        self:save()
    end
    return ctx
end

function P:statsAvailable(interactive)
    if Source.hasDb() then return true end
    if interactive then
        info("No reading statistics yet.\nPlease enable KOReader's built-in Reading statistics (Tools › Reading statistics › Enable), read a few pages, then try again.")
    end
    return false
end

function P:showStats(tab)
    if not self:statsAvailable(true) and not next(Source.cache().remote.days or {}) then return end
    local ok, ctx = pcall(self.statsContext, self)
    if not ok then
        logger.warn("KeepaPage: statistics failed", ctx)
        info("Could not read statistics data.")
        return
    end
    if tab == "achievements" then
        if self:autoPull() or self:active() then self:syncStats(true) end
        views().showAchievements(ctx)
        return
    end
    if tab == "book" and not ctx.book then tab = "overview" end
    local window = views().StatsWindow:new{ ctx = ctx, tab = tab or "overview" }
    UIManager:show(window)
    if self:autoPull() or self:active() then
        self:sync{ stats = true, stats_updated = function()
            if UIManager:isWidgetShown(window) then
                window.ctx = self:statsContext(false, true)
                window:refresh()
            end
        end }
    end
end

function P:goalDialog(window)
    local SpinWidget = require("ui/widget/spinwidget")
    local current = self.settings.goal and self.settings.goal.books or 0
    UIManager:show(SpinWidget:new{
        title_text = "Yearly Reading Goal",
        info_text = "Number of books to finish this year (0 = no goal). Shared with the KeepaPage website.",
        value = current > 0 and current or 12, value_min = 0, value_max = 1000, value_step = 1, value_hold_step = 10,
        unit = "books", ok_text = "Save", cancel_text = "Cancel",
        callback = function(spin)
            self.settings.goal = { books = spin.value, updated = os.time() }
            self.settings.goal_dirty = true
            self:save()
            if window and window.ctx then
                window.ctx.model.goal = spin.value
                local items, summary = achievements().evaluate(window.ctx.model, spin.value)
                window.ctx.achievements, window.ctx.summary = items, summary
                window:refresh()
            elseif window and window.refresh then
                window.refresh()
            end
            if not self:hasDocument() and self:active() then self:syncStats(false) end
        end,
    })
end

-- Notifies achievements unlocked since the last check.
function P:announceAchievements()
    if not Source.hasDb() then return end
    -- Never start a full SQLite scan in a close handler. The stats worker
    -- or opening the statistics view refreshes this cache.
    local cache = Source.cache()
    if not cache.meta.scanned then return end
    local ok, ctx = pcall(self.statsContext, self, true, true)
    if not ok then return end
    local known = self.settings.known_achievements
    local fresh = {}
    local now_known = {}
    for _, it in ipairs(ctx.achievements) do
        if it.unlocked then
            now_known[it.def.id] = true
            if known and not known[it.def.id] then fresh[#fresh + 1] = it.def.name end
        end
    end
    if not known or #fresh > 0 then
        self.settings.known_achievements = now_known
        self:save()
    end
    if #fresh > 0 then
        self:toast((#fresh > 1 and "New achievements: " or "New achievement: ") .. table.concat(fresh, ", "))
    end
end

-- ---- upload / download -------------------------------------------------------------------------

-- What the server sent, with only the expected types (KOReader's JSON decodes
-- null to a function value, which must never reach a widget or the cache).
local function str(v) return type(v) == "string" and v or nil end
local function num(v) return type(v) == "number" and v or 0 end

local function cleanRemote(resp, now)
    local out = { days = {}, books = {}, aliases = {}, devices = {}, fetched_at = now, token = str(resp.token) }
    for _, d in ipairs(type(resp.days) == "table" and resp.days or {}) do
        if type(d) == "table" and str(d.date) and str(d.book) then
            local hours
            if type(d.hours) == "table" and #d.hours == 24 then
                hours = {}
                for i = 1, 24 do hours[i] = num(d.hours[i]) end
            end
            out.days[#out.days + 1] = { date = d.date, book = d.book, seconds = num(d.seconds), pages = num(d.pages),
                hours = hours }
        end
    end
    for _, b in ipairs(type(resp.books) == "table" and resp.books or {}) do
        if type(b) == "table" and str(b.book) then
            out.books[#out.books + 1] = { book = b.book, title = str(b.title), authors = str(b.authors),
                series = str(b.series), pages = num(b.pages), progress = num(b.progress),
                finished_at = num(b.finished_at), first_read = num(b.first_read), last_read = num(b.last_read) }
        end
    end
    out.aliases = M.cleanAliases(resp.aliases)
    for _, d in ipairs(type(resp.devices) == "table" and resp.devices or {}) do
        if type(d) == "table" and str(d.id) then
            out.devices[#out.devices + 1] = { id = d.id, name = str(d.name), last_sync = num(d.last_sync) }
        end
    end
    return out
end

function M.cleanAliases(a)
    local out = {}
    if type(a) == "table" then
        for k, v in pairs(a) do
            if type(k) == "string" and type(v) == "string" then out[k] = v end
        end
    end
    return out
end

function P:syncStats(fetch, interactive)
    if interactive then
        if not self:statsSyncOn() then
            info("Please sign in to KeepaPage and enable statistics sync.")
            return
        end
        return self:manualSync{ stats = true, fetch_stats = fetch }
    end
    self:sync{ stats = true, fetch_stats = fetch }
end

-- Automatic statistics work is attempted at most hourly. Explicit sync may
-- run at any time. Record the attempt before forking to cover slow failures.
function P:planStats(interactive, fetch)
    if not self:statsSyncOn() then return end
    local c, now = Source.cache(), os.time()
    if not interactive and now - (c.meta.attempted or c.remote.fetched_at or 0) < FETCH_EVERY then return end
    -- Throttle immediately in memory. Persist the timestamp with the result
    -- instead of rewriting the entire history before starting the worker.
    c.meta.attempted = now
    return { now = now, fetch = fetch, goal = self.settings.goal, goal_dirty = self.settings.goal_dirty,
        revision = Source.revision, token = fetch and (str(c.remote.token) or "") or nil }
end

-- Only the worker reads SQLite and builds the potentially large upload.
function P:prepareStats(plan)
    if plan.read_only then return nil, plan.fetch and self.device_id or nil end
    local has_db = Source.hasDb()
    local refreshed, delta
    if has_db then refreshed, delta = Source.refresh(false, true) end
    local c = Source.cache()
    local meta = c.meta
    local full = not meta.uploaded_full or plan.now - meta.uploaded_full > FULL_UPLOAD_EVERY
    local rows
    if full then
        rows = Source.localRows()
    else
        local since = meta.uploaded or 0
        rows = Source.localRows(Data.localDate(since - 86400), since - 2 * 86400)
    end
    local body
    if #rows.days > 0 or #rows.books > 0 or plan.goal_dirty or (full and refreshed) then
        body = { device_id = self.device_id, device = self:deviceName(), full = full and refreshed or false,
            books = rows.books, days = rows.days }
        if plan.goal and plan.goal.updated then body.goal = plan.goal end
    end
    local scan = { uploaded = meta.scanned or plan.now, full = full and refreshed or false }
    if refreshed then
        scan.scanned, scan.full_at = meta.scanned, meta.full_at
        if delta then
            scan.delta = delta
        else
            scan.local_days, scan.local_books = c.days, c.books
        end
    end
    return body, plan.fetch and self.device_id or nil, scan
end

function P:applyStatsResult(plan, result)
    local c = Source.cache()
    local changed = false
    local scan = result.stats_scan
    local old_goal, old_dirty = self.settings.goal, self.settings.goal_dirty
    if scan and (scan.local_days or scan.delta) and Source.revision == plan.revision then
        if scan.delta then
            for id, row in pairs(scan.delta.days) do c.days[id] = row end
            for id, row in pairs(scan.delta.books) do c.books[id] = row end
        else
            c.days, c.books = scan.local_days, scan.local_books
        end
        c.meta.scanned, c.meta.full_at = scan.scanned, scan.full_at
        changed = true
    end
    local resp = result.stats
    if resp and resp.error and result.legacy and resp.error.status == 404 and not resp.error.code then
        self.stats_unsupported = true
    elseif scan and resp and not resp.error then
        c.meta.uploaded = scan.uploaded
        if scan.full then c.meta.uploaded_full = plan.now end
        if self.settings.goal == plan.goal then self.settings.goal_dirty = nil end
        c.remote.aliases = c.remote.aliases or {}
        for k, v in pairs(M.cleanAliases(resp.aliases)) do c.remote.aliases[k] = v end
        self:adoptGoal(resp.goal)
        changed = true
    end
    local remote = result.stats_remote
    if remote and not remote.error and remote.unchanged == true and plan.token
            and remote.token == plan.token and c.remote.token == plan.token then
        c.remote.fetched_at = plan.now
    elseif remote and not remote.error and type(remote.days) == "table" then
        c.remote = cleanRemote(remote, plan.now)
        self:adoptGoal(remote.goal)
        changed = true
    elseif remote and remote.error and result.legacy and remote.error.status == 404 and not remote.error.code then
        self.stats_unsupported = true
    end
    if changed then
        Source.save()
        if old_goal ~= self.settings.goal or old_dirty ~= self.settings.goal_dirty then self:save() end
        return true
    end
end

function P:adoptGoal(g)
    if type(g) ~= "table" or type(g.books) ~= "number" then return end
    local mine = self.settings.goal
    if self.settings.goal_dirty and mine and (mine.updated or 0) >= (tonumber(g.updated) or 0) then return end
    if mine and mine.books == g.books and mine.updated == g.updated then return end
    if not mine or (tonumber(g.updated) or 0) >= (mine.updated or 0) then
        self.settings.goal = { books = tonumber(g.books), updated = tonumber(g.updated) or 0 }
    end
end

-- ---- sleep screen -------------------------------------------------------------------------------

function P:sleepOn()
    return G_reader_settings:readSetting("screensaver_type") == SLEEP_TYPE
end

function P:setSleep(on)
    if on then
        local cur = G_reader_settings:readSetting("screensaver_type")
        if cur ~= SLEEP_TYPE then self.settings.prev_screensaver = cur end
        G_reader_settings:saveSetting("screensaver_type", SLEEP_TYPE)
    else
        G_reader_settings:saveSetting("screensaver_type", self.settings.prev_screensaver or "cover")
    end
    self:save()
end

function P:coverImage(book)
    local bookinfo = self.ui and self.ui.bookinfo
    if not bookinfo or not bookinfo.getCoverImage then return nil end
    local file = book and book.file or G_reader_settings:readSetting("lastfile")
    local doc = self:hasDocument() and self.ui.document or nil
    if not doc and (not file or not require("libs/libkoreader-lfs").attributes(file, "mode")) then return nil end
    local ok, image = pcall(bookinfo.getCoverImage, bookinfo, doc, file)
    return ok and image or nil
end

-- The widget drawn as the sleep screen (called by the Screensaver hook).
function P:statsSleepWidget()
    local ctx = self:statsContext(true, true)
    local bg = self.settings.sleep_background
    local cover = bg == "cover" and self:coverImage(ctx.book) or nil
    return views().sleepWidget(ctx, self.settings.sleep_content or "overview", cover and "cover" or "white", cover)
end

function P:previewSleep()
    local ok, w = pcall(self.statsSleepWidget, self)
    if not ok then
        logger.warn("KeepaPage: sleep preview failed", w)
        info("Could not render sleep screen.")
        return
    end
    local InputContainer = require("ui/widget/container/inputcontainer")
    local GestureRange = require("ui/gesturerange")
    local Geom = require("ui/geometry")
    local Screen = Device.screen
    local dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    local preview = InputContainer:new{ dimen = dimen, covers_fullscreen = true, w }
    if Device:isTouchDevice() then
        preview.ges_events.Tap = { GestureRange:new{ ges = "tap", range = dimen } }
    end
    if Device:hasKeys() then preview.key_events.Close = { { Device.input.group.Any } } end
    preview.onTap = function() UIManager:close(preview, "full") return true end
    preview.onClose = preview.onTap
    UIManager:show(preview, "full")
end

-- ---- menu -----------------------------------------------------------------------------------------

local SLEEP_CONTENTS = {
    { "overview", "Overview" }, { "book", "Current book" }, { "calendar", "Calendar" },
    { "habits", "Habits" }, { "records", "Records" }, { "random", "Random each time" },
}
local SLEEP_BACKGROUNDS = {
    { "white", "White background (follows night mode)" }, { "cover", "Book cover + stats card" },
}

function P:statsMenu()
    local function radio(list, key)
        local items = {}
        for _, it in ipairs(list) do
            items[#items + 1] = {
                text = it[2], radio = true,
                checked_func = function() return self.settings[key] == it[1] end,
                callback = function() self.settings[key] = it[1]; self:save() end,
            }
        end
        return items
    end
    return {
        { text = "Overview", callback = function() self:showStats("overview") end },
        { text = "Year and months", callback = function() self:showStats("year") end },
        { text = "Calendar and streaks", callback = function() self:showStats("calendar") end },
        { text = "Reading habits", callback = function() self:showStats("habits") end },
        { text = "Records", callback = function() self:showStats("records") end },
        { text = "Achievements", callback = function() self:showStats("achievements") end },
        {
            text_func = function()
                return self:hasDocument() and "Current book" or "Last read book"
            end,
            enabled_func = function() return self:hasDocument() or self.settings.last_book ~= nil end,
            callback = function() self:showStats("book") end,
            separator = true,
        },
        {
            text_func = function()
                local g = self.settings.goal and self.settings.goal.books or 0
                return g > 0 and ("Yearly goal: " .. g .. (g == 1 and " book" or " books")) or "Yearly goal: not set"
            end,
            keep_menu_open = true,
            callback = function(touchmenu)
                self:goalDialog({ refresh = function() if touchmenu then touchmenu:updateItems() end end })
            end,
        },
        {
            text = "Sleep screen",
            sub_item_table = {
                {
                    text = "Use reading statistics as sleep screen",
                    checked_func = function() return self:sleepOn() end,
                    callback = function() self:setSleep(not self:sleepOn()) end,
                    separator = true,
                },
                { text = "Content", sub_item_table = radio(SLEEP_CONTENTS, "sleep_content") },
                { text = "Background", sub_item_table = radio(SLEEP_BACKGROUNDS, "sleep_background"), separator = true },
                { text = "Preview", callback = function() self:previewSleep() end },
            },
        },
        {
            text = "Sync statistics with KeepaPage web",
            checked_func = function() return self.settings.sync_stats ~= false end,
            callback = function()
                self.settings.sync_stats = self.settings.sync_stats == false
                self:save()
            end,
        },
        {
            text = "Sync statistics now",
            enabled_func = function() return self:signedIn() end,
            callback = function() self:syncStats(true, true) end,
        },
        {
            text = "Rescan all statistics",
            callback = function()
                self:flushReadingSession()
                if Source.refresh(true) then
                    Source.cache().meta.uploaded_full = nil -- next upload sends everything
                    Source.save()
                    self:toast("Reading statistics rescanned.")
                else
                    self:statsAvailable(true)
                end
            end,
        },
    }
end

function P:registerStatsActions(Dispatcher)
    Dispatcher:registerAction("tangthu_stats", { category = "none", event = "TangThuStats",
        title = "KeepaPage: reading statistics", general = true })
    Dispatcher:registerAction("tangthu_stats_book", { category = "none", event = "TangThuStatsBook",
        title = "KeepaPage: current book statistics", reader = true })
    Dispatcher:registerAction("tangthu_achievements", { category = "none", event = "TangThuAchievements",
        title = "KeepaPage: reading achievements", general = true })
end

function P:onTangThuStats() self:showStats("overview") return true end
function P:onTangThuStatsBook() self:showStats("book") return true end
function P:onTangThuAchievements() self:showStats("achievements") return true end

function M.mixin(class)
    for k, v in pairs(P) do class[k] = v end
end

M.SLEEP_TYPE = SLEEP_TYPE
M.settings_dir = DataStorage:getSettingsDir()

return M
