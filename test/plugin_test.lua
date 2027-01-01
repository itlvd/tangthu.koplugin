-- Behaviour tests of tangthu.koplugin with KOReader modules and HTTP stubbed.
-- Run with test/run.sh (LuaJIT + lua-cjson).

local plugin_dir = assert(arg[1], "usage: luajit plugin_test.lua <plugin dir>")

-- ---- stubs ----------------------------------------------------------------------

local scheduled, shown, notified, events, requests, dispatcher_actions = {}, {}, {}, {}, {}, {}
local online = true
local responses = {} -- "METHOD path" -> {code, body}
local stored = {}    -- LuaSettings files
local settings_dir = "/settings"

local function stub(name, value) package.preload[name] = function() return value end end

local WidgetContainer = {}
function WidgetContainer:extend(o) o = o or {}; setmetatable(o, { __index = self }); return o end
function WidgetContainer:new(o) o = o or {}; setmetatable(o, { __index = self }); if o.init then o:init() end; return o end
stub("ui/widget/container/widgetcontainer", WidgetContainer)

stub("ui/uimanager", {
    scheduleIn = function(_, _, fn) table.insert(scheduled, fn) end,
    unschedule = function(_, fn)
        for i = #scheduled, 1, -1 do if scheduled[i] == fn then table.remove(scheduled, i) end end
    end,
    show = function(_, w) table.insert(shown, w) end,
    close = function() end,
    setDirty = function() end,
})
local function runScheduled()
    local tasks = scheduled
    scheduled = {}
    for _, fn in ipairs(tasks) do fn() end
end

local function drainScheduled()
    while #scheduled > 0 do runScheduled() end
end

stub("tangthu_net", {
    run = function(work, done)
        table.insert(scheduled, function() done(work()) end)
    end,
})

local Widget = { new = function(_, o) return o end }
stub("ui/widget/confirmbox", Widget)
stub("ui/widget/buttondialog", Widget)
stub("ui/widget/textviewer", Widget)
stub("ui/widget/infomessage", Widget)
stub("ui/widget/multiinputdialog", { new = function(_, o)
    o.onShowKeyboard = function() end
    return o
end })
stub("ui/widget/notification", { notify = function(_, text) table.insert(notified, text) end })
stub("ui/event", { new = function(_, name, arg) return { name = name, arg = arg } end })
stub("datastorage", { getSettingsDir = function() return settings_dir end })
local device_stub = { model = "Kobo_test" }
stub("device", device_stub)
stub("dispatcher", { registerAction = function(_, id, def) dispatcher_actions[id] = def end })
local menu_sorter_stub = {
    mergeAndSort = function(_, _, item_table)
        local tools = {
            { text = "Read timer" },
            { text = "Statistics" },
        }
        for _, key in ipairs{ "tangthu", "tangthu_sync" } do
            if item_table[key] then tools[#tools + 1] = item_table[key] end
        end
        local setting = { { text = "Network" } }
        return {
            { icon = "appbar.settings", setting[1] },
            { icon = "appbar.tools", unpack(tools) },
        }
    end,
}
stub("ui/menusorter", menu_sorter_stub)
stub("logger", { info = function() end, warn = function() end, dbg = function() end })
stub("optmath", {
    roundPercent = function(p) return math.floor(p * 10000 + 0.5) / 10000 end,
    round = function(x) return math.floor(x + 0.5) end,
})
stub("ui/network/manager", {
    isConnected = function() return online end,
    runWhenConnected = function(_, fn) fn() end,
})
stub("ffi/sha2", { md5 = function(s) return "md5(" .. s .. ")" end })
stub("ffi/util", { template = function(fmt, ...)
    local args = { ... }
    return (fmt:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)]) end))
end })
stub("util", {
    trim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end,
    partialMD5 = function() return "digest-from-file" end,
})
stub("socketutil", { set_timeout = function() end, reset_timeout = function() end })
stub("socket", { skip = function(n, ...) return select(n + 1, ...) end })
stub("ltn12", {
    source = { string = function(s)
        local done = false
        return function() if done then return nil end; done = true; return s end
    end },
    sink = { table = function(t) return function(chunk) if chunk then t[#t + 1] = chunk end; return 1 end end },
})
local cjson = require("cjson")
stub("json", { encode = cjson.encode, decode = cjson.decode })
stub("socket.http", { request = function(req)
    assert(req.redirect == false, "do not redirect authenticated requests")
    local body = req.source and req.source() or nil
    local r = { method = req.method, url = req.url, headers = req.headers, body = body and cjson.decode(body) }
    table.insert(requests, r)
    if not online then return nil, "network unreachable" end
    local path = req.url:match("/kosync(.*)$")
    local resp = responses[req.method .. " " .. path] or { 404, { message = "not found" } }
    req.sink(cjson.encode(resp[2]))
    return 1, resp[1], { ["content-type"] = "application/json" }, "HTTP/1.1"
end })

local LuaSettings = {}
function LuaSettings:open(file)
    stored[file] = stored[file] or {}
    local o = { data = stored[file] }
    function o:readSetting(key, default)
        if self.data[key] == nil and default ~= nil then self.data[key] = default end
        return self.data[key]
    end
    function o:saveSetting(key, value) self.data[key] = value end
    function o:flush() end
    return o
end
stub("luasettings", LuaSettings)

G_reader_settings = { readSetting = function(_, key) if key == "device_id" then return "DEVICE-A" end end }

package.path = plugin_dir .. "/?.lua;" .. package.path
local TangThu = dofile(plugin_dir .. "/main.lua")

-- ---- helpers ----------------------------------------------------------------------

local failures = 0
local function check(cond, msg)
    if not cond then
        failures = failures + 1
        print("FAIL: " .. msg)
    end
end

local function newReader(kosync_settings)
    local ui = {
        menu = { registerToMainMenu = function() end },
        doc_settings = {
            readSetting = function(_, key)
                if key == "partial_md5_checksum" then return "0123456789abcdef0123456789abcdef" end
            end,
            saveSetting = function() end,
        },
        document = { file = "/books/a.epub", isXPointerInDocument = function() return true end, info = { has_pages = false } },
        rolling = {
            xp = "/body/DocFragment[2]/body/p[3]/text().0",
            getLastProgress = function(self) return self.xp end,
            getLastPercent = function() return 0.25 end,
        },
        handleEvent = function(self, ev)
            table.insert(events, ev)
            if ev.name == "GotoXPointer" then self.rolling.xp = ev.arg end
        end,
    }
    if kosync_settings then
        local kosync = { settings = kosync_settings }
        kosync.registerEvents = function(k) k.onPageUpdate = function() end end
        kosync.updateProgress = function() error("built-in push must not run") end
        kosync.getProgress = function() error("built-in pull must not run") end
        kosync:registerEvents()
        ui.kosync = kosync
    end
    return TangThu:new{ ui = ui }, ui
end

local function reset()
    scheduled, shown, notified, events, requests = {}, {}, {}, {}, {}
end

-- Small self-closing messages in the middle of the screen.
local function toasts()
    local out = {}
    for _, w in ipairs(shown) do if w.timeout == 2 then out[#out + 1] = w.text end end
    return out
end

-- ---- scenarios ------------------------------------------------------------------------

-- 1. Signed out: the built-in plugin is left alone.
local p, ui = newReader({ username = "ban-doc", userkey = "k", custom_server = "https://sach.example/kosync" })
check(ui.kosync._tangthu == nil and ui.kosync.onPageUpdate ~= nil, "signed out: kosync untouched")

-- 2. Sign in: password normalised before md5, auth headers sent.
responses["GET /users/auth"] = { 200, { authorized = "OK", service = "tangthu" } }
p:signIn("https://sach.example/opds/", " Ban-Doc ", " AB3D-EF7H JK ", true)
drainScheduled()
check(p:signedIn(), "sign in")
local auth = requests[#requests]
check(auth.url == "https://sach.example/kosync/users/auth", "auth url " .. auth.url)
check(auth.headers["x-auth-user"] == "ban-doc", "username lower-cased")
check(auth.headers["x-auth-key"] == "md5(ab3def7hjk)", "key from normalised password: " .. auth.headers["x-auth-key"])
check(p.settings.site == "https://sach.example", "site from the OPDS address")

-- 3. Signed in: same server → built-in sync handed over, in memory only.
check(ui.kosync._tangthu == true and ui.kosync.onPageUpdate == nil, "kosync taken over")
ui.kosync:registerEvents()
check(ui.kosync.onPageUpdate == nil, "kosync cannot re-enable itself")
check(ui.kosync.settings.username == "ban-doc" and ui.kosync.settings.userkey == "k", "kosync settings untouched")
check(getmetatable(ui.kosync) == nil, "only instance fields are replaced")

-- 4. A plain kosync server for a *different* host is never touched.
local _, ui2 = newReader({ username = "x", userkey = "y", custom_server = "https://sync.koreader.rocks" })
check(ui2.kosync._tangthu == nil and ui2.kosync.onPageUpdate ~= nil, "other kosync server left alone")

-- 4a. Built-in sync that ran by itself keeps doing so, until turned off here.
check(p.settings.auto_push == nil and p.settings.auto_pull == nil, "built-in sync was manual: stays manual")
local ps = p.settings -- shared by every instance
local function handover(extra, keep)
    if not keep then ps.auto_push, ps.auto_pull, ps.kosync_auto_kept = nil, nil, nil end
    local s = { username = "ban-doc", userkey = "k", custom_server = "https://sach.example/kosync", auto_sync = true }
    for k, v in pairs(extra or {}) do s[k] = v end
    newReader(s)
end
handover()
check(ps.auto_push == true and ps.auto_pull == true, "automatic sync kept")
ps.auto_push, ps.auto_pull = nil, nil
handover(nil, true)
check(ps.auto_push == nil and ps.auto_pull == nil, "automatic sync switched on only once")
ps.kosync_auto_kept, ps.auto_push = nil, false
handover(nil, true)
check(ps.auto_push == false and ps.auto_pull == nil, "turned off here before: stays off")
handover{ sync_forward = 3, sync_backward = 3 }
check(ps.auto_push == true and ps.auto_pull == nil, "never jumping is kept too")
handover{ custom_server = "https://sync.koreader.rocks" }
check(ps.auto_push == nil, "automatic sync with another server changes nothing")
ps.auto_push, ps.auto_pull, ps.kosync_auto_kept = nil, nil, nil

-- 4b. By default nothing syncs by itself (manual sync, never blocks the UI).
reset()
responses["PUT /syncs/progress"] = { 200, { document = "0123456789abcdef0123456789abcdef", timestamp = 1 } }
p:onReaderReady()
p:onPageUpdate(5)
p:onResume()
p:onNetworkConnected()
runScheduled()
p:onSuspend()
p:onCloseDocument()
drainScheduled()
check(#requests == 0 and #scheduled == 0, "manual by default: no automatic network use")
check(p.settings.auto_sync == nil, "old auto_sync switch retired")

-- 4c. A manual sync uses a single request through the front-end domain.
reset()
p:onResume()
p:onReaderReady()
p.settings.goal_dirty = true
ui.annotation = { annotations = {} }
ui.rolling.xp = "/body/DocFragment[3]/body/p[1]/text().0"
responses["PUT /tangthu/sync"] = { 200, { api = 4, progress = { { timestamp = 1 } },
    pull = {}, annotation_delta = { annotations = {}, removed = {}, conflicts = {} }, stats = { ok = true }, stats_remote = { token = "snapshot", days = { { date = "2025-01-01", book = "a", seconds = 42 } } } } }
p:onTangThuSync()
check(#requests == 0, "manual sync returns before the network request")
local busy_seen = false
for _, w in ipairs(shown) do
    if w.text == "KeepaPage: syncing…" and w.modal == false then busy_seen = true end
end
check(busy_seen, "non-modal busy message shown")
drainScheduled()
local batch = requests[1]
check(#requests == 1 and batch.url == "https://sach.example/kosync/tangthu/sync", "one request through the site")
check(batch.body.progress[1].progress == ui.rolling.xp and batch.body.pull
    and batch.body.annotation_delta and batch.body.stats and batch.body.stats_fetch == "DEVICE-A", "batch includes progress and statistics")
check(not next(p.queue), "acknowledged positions removed from queue")
check(batch.body.stats_token == "", "opt in to conditional download")
reset()
responses["PUT /tangthu/sync"] = { 200, { api = 4, stats_remote = { unchanged = true, token = "snapshot" } } }
p:sync{ stats = true, interactive = true }
drainScheduled()
check(requests[1].body.stats_token == "snapshot", "send cached token")
check(require("tangthu_stats/source").cache().remote.days[1].seconds == 42, "retain unchanged snapshot")
ui.annotation = nil
ui.rolling.xp = "/body/DocFragment[2]/body/p[3]/text().0"
responses["PUT /tangthu/sync"] = nil -- Remaining scenarios also exercise a legacy server.

-- 5. With auto pull on, opening a book pulls; a newer position is applied.
p.settings.auto_pull, p.settings.auto_push = true, true
reset()
responses["GET /syncs/progress/0123456789abcdef0123456789abcdef"] = { 200, {
    progress = "/body/DocFragment[5]/body/p[1]/text().0", percentage = 0.5, device = "KeepaPage Web",
    device_id = "tangthu-web", timestamp = 1800000000, tangthu = { chapter = "Chương 4" } } }
p:onReaderReady()
drainScheduled()
check(events[1] and events[1].name == "GotoXPointer" and events[1].arg == "/body/DocFragment[5]/body/p[1]/text().0", "jumped to web position")
local t = toasts()[1]
check(t and t:find("Chương 4", 1, true) and t:find("KeepaPage Web", 1, true), "toast names chapter and source")
check(p.before_jump == "/body/DocFragment[2]/body/p[3]/text().0", "position before the jump kept for undo")

-- 6. A position older than the last page turn here is ignored.
reset()
p.last_page_turn = 1900000000
p:pull(false)
drainScheduled()
check(#events == 0, "older position ignored")

-- 7. Own position is not re-applied.
reset()
responses["GET /syncs/progress/0123456789abcdef0123456789abcdef"][2].device_id = "DEVICE-A"
p.last_page_turn = 0
p:pull(false)
drainScheduled()
check(#events == 0, "own position ignored")

-- 8. Page turns and suspend send nothing, even with auto enabled.
reset()
ui.rolling.xp = "/body/DocFragment[6]/body/p[2]/text().0"
p:onPageUpdate(12)
p:onPageUpdate(13)
p:onSuspend()
check(#scheduled == 0 and #requests == 0, "no network on page turns or suspend")
p:onResume()
p:onCloseDocument()
check(#requests == 0, "close returns before sending")
drainScheduled()
local put = requests[1]
check(put and put.method == "PUT" and put.body.progress == ui.rolling.xp, "position sent on close")
check(put.body.document == "0123456789abcdef0123456789abcdef" and put.body.device_id == "DEVICE-A"
    and put.body.percentage == 0.25, "push payload")

-- 9. Offline close queues the position, and reconnect in the library sends it.
reset()
online = false
p:onReaderReady()
ui.rolling.xp = "/body/DocFragment[7]/body/p[1]/text().0"
p:onPageUpdate(20)
p:onCloseDocument()
drainScheduled()
check(#requests == 0 and p.queue["0123456789abcdef0123456789abcdef"] ~= nil, "queued while offline")
online = true
local library = TangThu:new{ ui = { menu = { registerToMainMenu = function() end } } }
library:onNetworkConnected()
drainScheduled()
check(requests[1] and requests[1].method == "PUT" and requests[1].body.progress == ui.rolling.xp,
    "library flushes saved position")
check(next(p.queue) == nil, "queue empty")

-- Closing schedules work, but the device can suspend before it runs.
reset()
p:onReaderReady()
ui.rolling.xp = "/body/DocFragment[8]/body/p[1]/text().0"
p:onCloseDocument()
library:onSuspend()
drainScheduled()
check(#requests == 0 and next(p.queue), "suspend defers scheduled close upload")
library:onResume()
drainScheduled()
check(#requests > 0 and not next(p.queue), "resume flushes saved position")

reset()
p:onReaderReady()
local saves, save = 0, p.save
p.save = function() saves = saves + 1 end
p:rememberBook()
p.save = save
check(saves == 0, "unchanged book skips settings write")
ui.rolling.xp = "/body/DocFragment[9]/body/p[1]/text().0"
p:onSuspend()
p:onCloseDocument()
drainScheduled()
check(#requests == 0 and next(p.queue), "closing while asleep still queues progress")
p:onResume()
library:onNetworkConnected()
drainScheduled()
check(not next(p.queue), "queued progress delivered after wake")

-- 9b. Waking offline waits for the next connected event.
reset()
p:onReaderReady()
p:onSuspend()
online = false
p:onResume()
drainScheduled()
check(#requests == 0, "no network use while Wi-Fi is off")
online = true
p:onNetworkConnected()
drainScheduled()
check(requests[#requests] and requests[#requests].method == "GET", "pulled after Wi-Fi returns")

-- 9c. An incoming location after a page turn prompts, and a closed book
-- never receives an in-flight result.
local pull = responses["GET /syncs/progress/0123456789abcdef0123456789abcdef"][2]
pull.device_id = "tangthu-web"
pull.timestamp = os.time() + 10
pull.progress = "/body/DocFragment[10]/body/p[1]/text().0"
reset()
p:onTangThuPull()
p:onPageUpdate(21)
drainScheduled()
local confirm
for _, w in ipairs(shown) do if w.ok_callback then confirm = w end end
check(#events == 0 and confirm, "page turn during pull prompts before jumping")
if confirm then confirm.ok_callback() end
check(events[1] and events[1].name == "GotoXPointer", "confirmed jump")
reset()
p:onTangThuPull()
p:onCloseDocument()
drainScheduled()
check(#events == 0, "closed book ignores the reply")
p:onReaderReady()

-- 10. The built-in menu actions go through the plugin.
reset()
ui.kosync:updateProgress(true, true)
drainScheduled()
check(requests[#requests] and requests[#requests].method == "PUT", "built-in 'push' menu uses KeepaPage")

-- 11. First run with a KeepaPage / legacy Tàng Thư OPDS catalog in KOReader: signed in automatically.
p:signOut()
p.settings.opds_checked = nil
stored["/settings/opds.lua"] = { servers = {
    { title = "Other", url = "https://other.example/opds", username = "other", password = "test" },
    { title = "Tàng Thư", url = "http://plain.example/opds", username = "other", password = "test" },
    { title = "Gutenberg", url = "https://m.gutenberg.org/ebooks.opds/" },
    { title = "Tàng Thư", url = "https://sach.example/opds", username = "ban-doc", password = "ab3def7hjk" },
} }
reset()
local p3 = newReader(nil)
check(not p3:signedIn(), "fresh install starts signed out")
p3:onReaderReady()
drainScheduled()
check(requests[1] and requests[1].url == "https://sach.example/kosync/users/auth", "skip unrelated and plaintext catalogs")
check(p3:signedIn() and p3.settings.username == "ban-doc", "signed in from legacy Tàng Thư OPDS catalog")

-- 11b. OPDS auto-detect supports both keepapage.com and read.io.vn hosts, plus KeepaPage and Tang Thu titles.
for i, tc in ipairs({
    { name = "keepapage.com host", server = { title = "My Books", url = "https://keepapage.com/opds" }, expect_url = "https://keepapage.com/kosync/users/auth" },
    { name = "read.io.vn legacy host", server = { title = "Old Catalog", url = "https://read.io.vn/opds/" }, expect_url = "https://read.io.vn/kosync/users/auth" },
    { name = "KeepaPage custom title", server = { title = "KeepaPage", url = "https://mirror.example/opds" }, expect_url = "https://mirror.example/kosync/users/auth" },
    { name = "Tang Thu legacy title", server = { title = "tang thu", url = "https://legacy.example/opds" }, expect_url = "https://legacy.example/kosync/users/auth" },
}) do
    p3:signOut()
    p3.settings.opds_checked = nil
    -- Only the host and title are under test. Use distinct mock accounts.
    tc.server.username, tc.server.password = "reader-" .. i, tc.name
    stored["/settings/opds.lua"] = { servers = { tc.server } }
    reset()
    local px = newReader(nil)
    px:onReaderReady()
    drainScheduled()
    check(requests[1] and requests[1].url == tc.expect_url, "OPDS auto-detect (" .. tc.name .. ") url")
    check(px:signedIn() and px.settings.username == tc.server.username, "OPDS auto-detect (" .. tc.name .. ") signed in")
    p3 = px
end

-- 12. Signing out stops syncing.
reset()
p3:signOut()
p3:onPageUpdate(3)
check(#scheduled == 0, "no sync once signed out")

-- 13. Highlights: a new one here is sent, one from the website is added.
local D = "0123456789abcdef0123456789abcdef"
local P = "/body/DocFragment[2]/body/p[1]/text()."
stored["/settings/tangthu.lua"] = nil
local hp, hui = newReader(nil)
hp.settings.site, hp.settings.username, hp.settings.userkey = "https://sach.example", "ban-doc", "k"
hp.settings.auto_push = true
-- Probe the old server before exercising full snapshot compatibility.
hp.settings.sync_highlights = false
hp:pull(false)
drainScheduled()
hp.settings.sync_highlights = true
local texts = { [P .. "0"] = "Mở đầu", [P .. "10"] = "chữ" }
local A = { pos0 = P .. "0", pos1 = P .. "6", page = P .. "0", text = "Mở đầu", note = "n1", color = "yellow",
    drawer = "lighten", datetime = "2026-12-05 10:00:00" }
local bookmark_note = { pos0 = 12, page = 12 } -- a page bookmark: not a highlight
hui.annotation = { annotations = { A, bookmark_note } }
function hui.annotation:addItem(item) table.insert(self.annotations, item); return #self.annotations end
function hui.annotation:getItemIndex(item)
    for i, v in ipairs(self.annotations) do if v == item then return i end end
end
hui.bookmark = { removeItemByIndex = function(_, i)
    local item = table.remove(hui.annotation.annotations, i)
    hui:handleEvent({ name = "AnnotationsModified", arg = { item } })
end }
hui.document.isXPointerInDocument = function() return true end
hui.document.getTextFromXPointers = function(_, p0) return texts[p0] end
local function findHL(pos0)
    for _, a in ipairs(hui.annotation.annotations) do if a.pos0 == pos0 then return a end end
end

reset()
responses["PUT /tangthu/annotations"] = { 200, { book = "gio", annotations = {
    { id = "ko-1", pos0 = P .. "0", pos1 = P .. "6", text = "Mở đầu", note = "n1", color = "yellow" },
    { id = "web-1", pos0 = P .. "10", pos1 = P .. "13", text = "chữ", note = "", color = "red", drawer = "lighten",
      created = 1700000000000 },
} } }
hp:sync{ push = true, pull = true }
drainScheduled()
local sent = requests[#requests]
check(sent and sent.method == "PUT" and sent.url == "https://sach.example/kosync/tangthu/annotations", "highlight sync request")
check(sent.body.document == D and #sent.body.annotations == 1, "only highlights sent (no page bookmark)")
local s1 = sent.body.annotations[1]
check(s1.id == nil and s1.changed == true and s1.note == "n1" and s1.pos0 == P .. "0" and s1.text == "Mở đầu", "new highlight payload")
local W = findHL(P .. "10")
check(W and W.color == "red" and W.note == nil and W.text == "chữ" and W.drawer == "lighten", "website highlight added")
check(W and W.datetime == os.date("%Y-%m-%d %H:%M:%S", 1700000000), "creation time from the website")
local base = hp.highlight_base[D]
check(base and base["ko-1"] and base["ko-1"].k == P .. "0|" .. P .. "6" and base["web-1"], "sync state kept per id")

-- 14. Next sync: unchanged ones carry their id; the website deleted ko-1 and
-- edited the note of web-1.
reset()
responses["PUT /tangthu/annotations"] = { 200, { annotations = {
    { id = "web-1", pos0 = P .. "10", pos1 = P .. "13", text = "chữ", note = "mới", color = "red" },
} } }
hp:sync{ push = true, pull = true }
drainScheduled()
sent = requests[#requests]
local ids, changed = {}, false
for _, a in ipairs(sent.body.annotations) do ids[a.id] = true; changed = changed or a.changed end
check(ids["ko-1"] and ids["web-1"] and not changed, "known highlights sent with id, unchanged")
check(#sent.body.synced == 2, "synced ids sent")
check(findHL(P .. "0") == nil, "deleted on the website: removed here")
check(findHL(P .. "10").note == "mới", "note edited on the website applied")
check(hp.highlight_base[D]["ko-1"] == nil and hp.highlight_base[D]["web-1"].n == "mới", "state follows")

-- 15. A highlight edit goes with the next push; closing only sends changes.
reset()
findHL(P .. "10").note = "sửa ở máy"
hui:handleEvent({ name = "AnnotationsModified", arg = { findHL(P .. "10") } })
check(#scheduled == 0 and #requests == 0, "highlight change sends nothing by itself")
reset()
responses["PUT /tangthu/annotations"] = { 200, { annotations = {
    { id = "web-1", pos0 = P .. "10", pos1 = P .. "13", text = "chữ", note = "sửa ở máy", color = "red" },
    { id = "web-2", pos0 = P .. "20", pos1 = P .. "22", text = "xx", color = "yellow" },
} } }
hp:onCloseDocument()
drainScheduled()
sent = nil
for _, r in ipairs(requests) do
    if r.url:find("/tangthu/annotations", 1, true) then sent = r end
end
check(sent and sent.url:find("/tangthu/annotations", 1, true) and sent.body.annotations[1].changed == true, "change sent on close")
check(findHL(P .. "20") == nil, "nothing added while closing")
check(hp.highlight_base[D]["web-1"].n == "sửa ở máy" and hp.highlight_base[D]["web-2"] == nil, "state after close")
reset()
hp:onCloseDocument()
drainScheduled()
local hl_requests = 0
for _, r in ipairs(requests) do if r.url:find("/tangthu/annotations", 1, true) then hl_requests = hl_requests + 1 end end
check(hl_requests == 0, "nothing sent on close without changes")

-- 16. A highlight whose text is not in this file is not added.
reset()
responses["PUT /tangthu/annotations"] = { 200, { annotations = {
    { id = "web-1", pos0 = P .. "10", pos1 = P .. "13", text = "chữ", note = "sửa ở máy", color = "red" },
    { id = "web-3", pos0 = P .. "30", pos1 = P .. "33", text = "khác", color = "blue" },
} } }
texts[P .. "30"] = "không khớp"
hp:sync{ push = true, pull = true }
drainScheduled()
check(findHL(P .. "30") == nil and hp.highlight_base[D]["web-3"] == nil, "mismatching text skipped")

-- 16b. Styles, the device's own place, and long notes.
do
    local long = ("ă"):rep(6000)
    local h = findHL(P .. "10")
    local function sync(list)
        reset()
        responses["PUT /tangthu/annotations"] = { 200, { annotations = list } }
        hp:sync{ push = true, pull = true }
        drainScheduled()
        for _, a in ipairs(requests[#requests].body.annotations) do if a.pos0 == P .. "10" then return a end end
    end
    local function web1(drawer, note, color)
        return { { id = "web-1", pos0 = P .. "10", pos1 = P .. "13", text = "chữ", note = note or "", color = color or "red",
            drawer = drawer } }
    end
    -- State of a version before 1.2.6: the local style is kept, then sent.
    hp.highlight_base[D]["web-1"] = { k = h.pos0 .. "|" .. h.pos1, n = h.note or "", c = h.color }
    h.drawer = "underscore"
    check(not sync(web1("lighten", h.note)).changed and h.drawer == "underscore", "style from before the update kept")
    local a = sync(web1("underscore", h.note))
    check(a.changed == true and a.drawer == "underscore", "and sent next time")
    check(not sync(web1("underscore", h.note)).changed, "style sent once")
    sync(web1("invert", h.note))
    check(h.drawer == "invert", "style changed elsewhere applied")
    h.drawer = "strikeout"
    check(sync(web1("strikeout", h.note)).changed == true and h.drawer == "strikeout", "style change sent")
    -- A server that does not store styles never undoes one.
    h.drawer = "underscore"
    sync(web1("lighten", h.note))
    check(not sync(web1("lighten", h.note)).changed and h.drawer == "underscore", "older server does not undo a style")
    sync(web1("bogus", h.note))
    check(h.drawer == "underscore", "unknown style ignored")
    h.color, h.note = "orange", long
    check(sync(web1("underscore", long, "orange")).changed == true, "color and note sent")
    sync(web1("underscore", long, "orange"))
    check(h.color == "orange" and h.note == long, "color and long note stay")
    -- The server places it elsewhere: still the same highlight.
    local count = #hui.annotation.annotations
    sync{ { id = "web-1", pos0 = P .. "50", pos1 = P .. "53", text = "chữ", note = long, color = "orange", drawer = "underscore" } }
    check(findHL(P .. "10") == h and #hui.annotation.annotations == count, "highlight kept where the device has it")
end

-- 17. Turned off, or a server without highlight sync: nothing is sent.
reset()
hp.settings.sync_highlights = false
hp:pull(false)
drainScheduled()
check(#requests == 1 and requests[1].method == "GET", "highlight sync off")
hp.settings.sync_highlights = nil
responses["PUT /tangthu/annotations"] = { 404, {} }
hp:pull(false)
drainScheduled()
reset()
hp:pull(false)
drainScheduled()
check(#requests == 1 and hp.highlights_unsupported, "older server remembered")

-- 18. Reading statistics: this device's rows go to the website, the other
-- devices' come back; the goal and book aliases are adopted.
local Source = require("tangthu_stats/source")
local function zeros() local h = {} for i = 1, 24 do h[i] = 0 end return h end
stored["/settings/tangthu.lua"] = nil
local sp = newReader(nil)
sp.settings.site, sp.settings.username, sp.settings.userkey = "https://sach.example", "ban-doc", "k"
local cache = Source.cache()
local now = os.time()
local hasDb, refresh = Source.hasDb, Source.refresh
Source.hasDb = function() return true end
Source.refresh = function() return true end
cache.days["2026-12-05|aaaa"] = { date = os.date("%Y-%m-%d", now), book = "aaaa", seconds = 600, pages = 9, hours = zeros() }
cache.days["2020-01-01|aaaa"] = { date = "2020-01-01", book = "aaaa", seconds = 60, pages = 1, hours = zeros() }
cache.books.aaaa = { book = "aaaa", title = "Gió", pages = 300, progress = 0.5, finished_at = 0, first_read = 1,
    last_read = now }
cache.meta.scanned, cache.meta.attempted = now, nil
reset()
responses["PUT /tangthu/stats"] = { 200, { ok = true, goal = { books = 12, updated = 5 }, aliases = { aaaa = "tt:gio" } } }
responses["GET /tangthu/stats?device_id=DEVICE-A"] = { 200, { books = { { book = "tt:gio", title = "Gió", series = cjson.null, pages = 0,
    progress = 0.8, finished_at = 0, first_read = 0, last_read = now } },
    days = { { date = os.date("%Y-%m-%d", now), book = "tt:gio", seconds = 300, pages = 3, hours = zeros() } },
    aliases = { aaaa = "tt:gio" }, devices = {} } }
sp:syncStats(true)
drainScheduled()
local up = requests[1]
check(up and up.method == "PUT" and up.url == "https://sach.example/kosync/tangthu/stats", "stats upload request")
check(up.body.device_id == "DEVICE-A" and up.body.device == "Kobo_test" and #up.body.days == 2, "first upload sends every row")
check(up.body.books[1].book == "aaaa" and up.body.books[1].title == "Gió", "book rows sent")
check(requests[2] and requests[2].method == "GET" and requests[2].url:find("/tangthu/stats?device_id=DEVICE-A", 1, true), "other devices fetched")
check(sp.settings.goal and sp.settings.goal.books == 12, "goal from the server adopted")
local merged = Source.merged()
check(merged.books["tt:gio"] and merged.books["tt:gio"].progress == 0.8 and merged.books["tt:gio"].pages == 300, "rows merged under the alias")
local total = 0
for _, d in ipairs(merged.days) do total = total + d.seconds end
check(total == 960, "own and remote seconds summed: " .. total)
check(merged.books["tt:gio"].series == nil, "a JSON null from the server is dropped")

-- Next time only recent rows are sent, and the fetch waits an hour.
reset()
sp:syncStats(true)
drainScheduled()
check(#requests == 0, "automatic statistics wait an hour")
sp:syncStats(false, true)
drainScheduled()
check(#requests == 1 and #requests[1].body.days == 1 and requests[1].body.days[1].seconds == 600, "only recent rows re-sent")

-- Incremental worker replies must not duplicate older history or overwrite a newer UI edit.
do
    local plan = sp:planStats(true, true)
    Source.refresh = function() return true, { days = { recent = { seconds = 75 } }, books = {} } end
    local _, _, scan = sp:prepareStats(plan)
    check(scan.delta and not scan.local_days and not scan.local_books, "worker returns only incremental rows")
    sp:applyStatsResult(plan, { stats_scan = scan })
    check(cache.days.recent.seconds == 75 and cache.days["2020-01-01|aaaa"].seconds == 60, "delta retains history")
    scan.delta.days.recent = { seconds = 1 }
    sp:applyStatsResult(plan, { stats_scan = scan })
    check(cache.days.recent.seconds == 75, "stale scan ignored")
    cache.days.recent = nil
    Source.refresh = function() return true end
end

-- A goal set here wins over an older server goal and is sent.
reset()
sp.settings.goal, sp.settings.goal_dirty = { books = 30, updated = now }, true
responses["PUT /tangthu/stats"] = { 200, { ok = true, goal = { books = 12, updated = 5 }, aliases = {} } }
sp:syncStats(false, true)
drainScheduled()
check(requests[1].body.goal and requests[1].body.goal.books == 30, "local goal sent")
check(sp.settings.goal.books == 30 and not sp.settings.goal_dirty, "local goal kept")

-- Offline: nothing; an older server without statistics is remembered.
reset()
online = false
sp:syncStats(true)
check(#requests == 0, "no statistics traffic offline")
online = true
responses["PUT /tangthu/stats"] = { 404, {} }
sp.settings.goal_dirty = true
sp:syncStats(true, true)
drainScheduled()
reset()
sp:syncStats(true)
drainScheduled()
Source.hasDb, Source.refresh = hasDb, refresh
check(#requests == 0 and sp.stats_unsupported, "server without statistics remembered")

-- File manager: no document, no sync of positions, statistics still work.
reset()
local fm = TangThu:new{ ui = { menu = { registerToMainMenu = function() end } } }
fm.queue[D] = nil -- left by the scenarios above; the file manager does send those
fm.settings.site, fm.settings.username, fm.settings.userkey = "https://sach.example", "ban-doc", "k"
fm:onSuspend()
fm:onResume()
drainScheduled()
for _, r in ipairs(requests) do
    check(not r.url:find("/syncs/", 1, true) and not r.url:find("/annotations", 1, true), "no book sync in the file manager: " .. r.url)
end
check(type(fm:statsMenu()) == "table" and #fm:menu() > 0, "menus build without a book")

-- 19. Menu ordering, direct sync item, and Dispatcher general scope.
reset()
check(dispatcher_actions.tangthu_sync and dispatcher_actions.tangthu_sync.general == true,
    "tangthu_sync dispatcher action is general")
local menu_items = {}
p:addToMainMenu(menu_items)
check(menu_items.tangthu_sync and menu_items.tangthu_sync.text == "Sync KeepaPage" and menu_items.tangthu_sync.sorting_hint == "tools", "direct sync menu item in tools")
check(menu_items.tangthu and menu_items.tangthu.text == "KeepaPage" and menu_items.tangthu.sorting_hint == "tools" and menu_items.tangthu.separator == true,
    "KeepaPage submenu in tools with separator")
check(menu_items.tangthu_sync_gesture and menu_items.tangthu_sync_gesture.sorting_hint == "taps_and_gestures",
    "quick sync gesture menu item in Settings > Taps and gestures")
local tabs = menu_sorter_stub:mergeAndSort("reader", menu_items, {})
check(tabs[2][1] == menu_items.tangthu_sync and tabs[2][2] == menu_items.tangthu,
    "MenuSorter puts Sync KeepaPage (#1) and KeepaPage (#2) first in Tools")
check(tabs[2][3] and tabs[2][3].text == "Read timer", "built-in tools remain right below KeepaPage")

-- Custom reader_menu_order.lua mentioning tangthu is respected.
settings_dir = "/tmp"
local custom_order_path = "/tmp/tangthu_test_menu_order.lua"
local f = assert(io.open(custom_order_path, "w"))
f:write('return { tools = { "read_timer", "tangthu" } }\n')
f:close()
local custom_tabs = menu_sorter_stub:mergeAndSort("tangthu_test", menu_items, {})
os.remove(custom_order_path)
settings_dir = "/settings"
check(custom_tabs[2][1] and custom_tabs[2][1].text == "Read timer",
    "custom menu_order mentioning tangthu is not overridden")

-- Direct sync button triggers sync when signed in and opens sign-in dialog when signed out.
reset()
local signed_ui_menu = {}
local gp, gui = newReader(nil)
gp.settings.site, gp.settings.username, gp.settings.userkey = "https://sach.example", "ban-doc", "k"
gp:addToMainMenu(signed_ui_menu)
responses["PUT /tangthu/sync"] = { 200, { api = 4, pull = {} } }
signed_ui_menu.tangthu_sync.callback()
drainScheduled()
check(#requests >= 1, "direct sync button triggers sync when signed in")
responses["PUT /tangthu/sync"] = nil

reset()
gp:signOut()
local dialog_shown = false
signed_ui_menu.tangthu_sync.callback()
for _, w in ipairs(shown) do
    if w.title == "Sign in to KeepaPage" then dialog_shown = true end
end
check(dialog_shown, "direct sync button opens sign-in dialog when signed out")
local sub = gp:menu()
check(sub[1] and sub[1].text == "Sync now", "Sync now is first inside KeepaPage submenu")

-- 20. Quick sync gesture settings: both menus stay in sync with KOReader's Gesture manager.
local function newGesturePlugin(is_reader, reader_tbl, fm_tbl)
    local flushed = 0
    local data = { gesture_reader = reader_tbl, gesture_fm = fm_tbl }
    local settings_data = {
        data = data,
        readSetting = function(_, k) return data[k] end,
        saveSetting = function(_, k, v) data[k] = v end,
        flush = function() flushed = flushed + 1 end,
    }
    local active = is_reader and reader_tbl or fm_tbl
    return {
        gestures = active,
        settings_data = settings_data,
        updated = false,
        flushed = function() return flushed end,
    }, data
end

local function findMenuItem(list, text)
    for _, it in ipairs(list) do
        if it.text == text then return it end
    end
end

reset()
local g_plugin, g_data = newGesturePlugin(true, {}, {})
gui.gestures = g_plugin
local updated_menu = 0
local fake_touchmenu = { updateItems = function() updated_menu = updated_menu + 1 end }
local gmenu = gp:syncGestureMenu()
check(findMenuItem(gmenu, "Off").checked_func() == true, "quick sync gesture starts off")
check(signed_ui_menu.tangthu_sync_gesture.text_func() == "KeepaPage sync gesture: Off",
    "Settings > Taps and gestures label shows Off")

-- Bind double_tap_top_right_corner: applies to both reader and file manager tables.
findMenuItem(gmenu, "Double tap top right corner").callback(fake_touchmenu)
check(g_data.gesture_reader.double_tap_top_right_corner
    and g_data.gesture_reader.double_tap_top_right_corner.tangthu_sync == true,
    "reader gesture bound to tangthu_sync")
check(g_data.gesture_fm.double_tap_top_right_corner
    and g_data.gesture_fm.double_tap_top_right_corner.tangthu_sync == true,
    "file manager gesture bound to tangthu_sync")
check(g_plugin.updated == true and g_plugin.flushed() == 1 and updated_menu == 1,
    "gesture manager marked updated, flushed, and menu refreshed")
check(signed_ui_menu.tangthu_sync_gesture.text_func() == "KeepaPage sync gesture: Double tap top right corner",
    "Settings label reflects bound gesture")
check(findMenuItem(gmenu, "Double tap top right corner").checked_func() == true,
    "bound gesture radio is checked")

-- Switching to another gesture clears the previous one and prompts on conflict.
g_data.gesture_reader.hold_top_right_corner = { refresh_content = true }
reset()
findMenuItem(gmenu, "Hold top right corner").callback(fake_touchmenu)
local g_confirm
for _, w in ipairs(shown) do if w.ok_callback then g_confirm = w end end
check(g_confirm ~= nil, "conflicting gesture prompts before replacing")
check(g_data.gesture_reader.hold_top_right_corner.refresh_content == true, "conflict not overwritten before confirm")
g_confirm.ok_callback()
check(g_data.gesture_reader.double_tap_top_right_corner == nil, "previous sync gesture cleared")
check(g_data.gesture_reader.hold_top_right_corner and g_data.gesture_reader.hold_top_right_corner.tangthu_sync == true
    and g_data.gesture_reader.hold_top_right_corner.refresh_content == nil,
    "confirmed gesture replaced with tangthu_sync")

-- Clearing keeps other actions on a multi-action gesture intact.
g_data.gesture_reader.hold_top_right_corner = {
    toggle_bookmark = true,
    tangthu_sync = true,
    settings = { order = { "toggle_bookmark", "tangthu_sync" } },
}
findMenuItem(gmenu, "Off").callback(fake_touchmenu)
check(g_data.gesture_reader.hold_top_right_corner
    and g_data.gesture_reader.hold_top_right_corner.toggle_bookmark == true
    and g_data.gesture_reader.hold_top_right_corner.tangthu_sync == nil
    and #g_data.gesture_reader.hold_top_right_corner.settings.order == 1,
    "clearing removes only tangthu_sync from multi-action gestures")
check(g_data.gesture_fm.hold_top_right_corner == nil, "sole tangthu_sync gesture removed completely")

-- Custom gesture bound via KOReader Gesture Manager shows as Custom.
g_data.gesture_reader.two_finger_tap_top_right_corner = { tangthu_sync = true }
check(signed_ui_menu.tangthu_sync_gesture.text_func() == "KeepaPage sync gesture: Custom",
    "custom Gesture manager binding shown as Custom")
local custom_gmenu = gp:syncGestureMenu()
check(findMenuItem(custom_gmenu, "Custom in Gesture manager") ~= nil,
    "custom gesture indicator item shown in submenu")
g_data.gesture_reader.two_finger_tap_top_right_corner = nil

-- Choosing a gesture in FileManager when gesture_reader is not yet initialized defers safely.
local fm_g, fm_data = newGesturePlugin(false, nil, {})
local fm_p = TangThu:new{ ui = { menu = { registerToMainMenu = function() end }, gestures = fm_g } }
fm_p:setSyncGesture("double_tap_bottom_right_corner", fake_touchmenu)
check(fm_data.gesture_fm.double_tap_bottom_right_corner.tangthu_sync == true, "fm gesture set immediately")
check(fm_data.gesture_reader == nil, "uninitialized gesture_reader not overwritten")
check(fm_p.settings.pending_sync_gesture
    and fm_p.settings.pending_sync_gesture.scope == "gesture_reader"
    and fm_p.settings.pending_sync_gesture.gesture == "double_tap_bottom_right_corner",
    "pending gesture saved for reader scope")
local r_g, r_data = newGesturePlugin(true, { tap_top_right_corner = { toggle_bookmark = true } }, fm_data.gesture_fm)
local r_p, r_ui = newReader(nil)
r_ui.gestures = r_g
r_p:onReaderReady()
check(r_data.gesture_reader.tap_top_right_corner.toggle_bookmark == true, "reader default gestures preserved")
check(r_data.gesture_reader.double_tap_bottom_right_corner
    and r_data.gesture_reader.double_tap_bottom_right_corner.tangthu_sync == true,
    "pending gesture applied once reader opens")
check(r_p.settings.pending_sync_gesture == nil, "pending gesture cleared after applying")

-- Non-touch devices omit gesture menu entries cleanly.
device_stub.isTouchDevice = function() return false end
local nontouch_items = {}
r_p:addToMainMenu(nontouch_items)
check(nontouch_items.tangthu_sync_gesture == nil, "non-touch device omits taps_and_gestures entry")
device_stub.isTouchDevice = nil

-- 21. Reading position (1.2.5): what was read is never lost, never undoes newer
-- reading, and never jumps to a place this file does not have.
local function XP(chapter, p) return "/body/DocFragment[" .. chapter .. "]/body/p[" .. p .. "]/text().0" end
stored["/settings/tangthu.lua"] = nil
local shared_doc = {}
local function openBook(xp)
    local plugin, view = newReader(nil)
    view.doc_settings.readSetting = function(_, key)
        if key == "partial_md5_checksum" then return D end
        return shared_doc[key]
    end
    view.doc_settings.saveSetting = function(_, key, value) shared_doc[key] = value end
    view.rolling.xp = xp
    plugin.settings.sync_highlights = false
    plugin:onReaderReady()
    return plugin, view
end
local function turn(plugin, view, xp) view.rolling.xp = xp; plugin:onPageUpdate(1) end
local function web(xp, timestamp)
    return { progress = xp, percentage = 0.5, device = "KeepaPage Web", device_id = "tangthu-web", timestamp = timestamp,
        age = os.time() - timestamp, tangthu = { chapter = "Chương web" } }
end
local function own(xp) return { progress = xp, percentage = 0.5, device = "Kobo_test", device_id = "DEVICE-A", timestamp = os.time() } end
local function answer(body) body.api = 4; responses["PUT /tangthu/sync"] = { 200, body } end
local function question()
    for _, w in ipairs(shown) do if w.ok_callback then return w end end
end
local function sentPosition() return requests[1] and requests[1].body.progress and requests[1].body.progress[1] end
local clock, real_time = 0, os.time
os.time = function(t) if t then return real_time(t) end return real_time() + clock end

-- Manual sync only: read, close, reopen, Sync sends it with its age.
local rp, rui = openBook(XP(2, 1))
rp.settings.auto_push, rp.settings.auto_pull = nil, nil
for k in pairs(rp.queue) do rp.queue[k] = nil end
-- (signed in like scenario 13)
rp.settings.site, rp.settings.username, rp.settings.userkey = "https://sach.example", "ban-doc", "k"
rp.settings.silent_jump = true
reset()
turn(rp, rui, XP(9, 4))
rp:onCloseDocument()
drainScheduled()
check(#requests == 0 and rp.queue[D] and rp.queue[D].progress == XP(9, 4), "manual sync: closing keeps the position, sends nothing")
clock = clock + 3600
rp, rui = openBook(XP(9, 4))
answer{ progress = { { timestamp = 1 } }, pull = own(XP(9, 4)) }
rp:onTangThuSync()
drainScheduled()
local at = sentPosition()
check(at and at.progress == XP(9, 4) and at.age == 3600 and at.read_at == nil, "position read before closing sent with its age")
check(#events == 0 and rp.queue[D] == nil, "stays on the page, nothing left to send")

-- The same from the library.
turn(rp, rui, XP(9, 6))
rp:onCloseDocument()
drainScheduled()
reset()
answer{ progress = { { timestamp = 1 } } }
local rlib = TangThu:new{ ui = { menu = { registerToMainMenu = function() end } } }
rlib:onTangThuSync()
drainScheduled()
check(sentPosition() and sentPosition().progress == XP(9, 6) and not next(rlib.queue), "library sync sends it")
check(toasts()[1] == "Reading position uploaded to KeepaPage.", "library sync says so")

-- Nothing read: nothing sent, and the newer web position is taken at once.
reset()
rp, rui = openBook(XP(9, 6))
answer{ pull = web(XP(12, 1), os.time() - 60) }
rp:onTangThuSync()
drainScheduled()
check(sentPosition() == nil and rui.rolling.xp == XP(12, 1) and not question(), "nothing read here: jumps without asking")

-- Read here before the web went further: the server keeps the web's, ask.
reset()
turn(rp, rui, XP(12, 2))
clock = clock + 600
answer{ progress = { { timestamp = 1, stale = true } }, pull = web(XP(20, 1), os.time() - 60) }
rp:onTangThuSync()
drainScheduled()
check(sentPosition().age == 600, "age of the older position")
check(#events == 0 and question() and question().text:find("Chương web", 1, true), "both sides read: ask before jumping")
question().ok_callback()
check(rui.rolling.xp == XP(20, 1) and not next(rp.queue), "jump accepted")

-- A page turned here just before Sync is newer, but the web position it
-- replaces is still offered. Staying needs nothing more.
reset()
turn(rp, rui, XP(20, 2))
local replaced = web(XP(30, 1), os.time() - 60)
answer{ progress = { { timestamp = 1, replaced = replaced } }, pull = own(XP(20, 2)) }
rp:onTangThuSync()
drainScheduled()
check(sentPosition().want_replaced == true, "asks the server what it replaces")
check(#events == 0 and question(), "replaced position offered")
reset()
turn(rp, rui, XP(20, 3))
rp:onTangThuSync()
drainScheduled()
check(not question(), "offered once")
reset()
turn(rp, rui, XP(20, 4))
replaced.progress = XP(31, 1)
rp:onTangThuSync()
drainScheduled()
answer{ progress = { { timestamp = 1 } } }
requests = {}
question().ok_callback()
drainScheduled()
check(rui.rolling.xp == XP(31, 1) and sentPosition() and sentPosition().progress == XP(31, 1),
    "jumping to the replaced position makes it current again")

-- Declined: an automatic sync does not jump there later, not even after reopening.
reset()
rp.settings.auto_pull = true
turn(rp, rui, XP(31, 2))
clock = clock + 600
answer{ progress = { { timestamp = 1, stale = true } }, pull = web(XP(40, 1), os.time() - 60) }
rp:onTangThuSync()
drainScheduled()
check(question(), "asked")
rp:onResume()
drainScheduled()
rp:onCloseDocument()
rp, rui = openBook(XP(31, 2))
drainScheduled()
check(#events == 0, "a declined position is not applied by itself")

-- Auto fetch alone still works while a read position waits in the queue.
reset()
turn(rp, rui, XP(31, 5))
rp:onSuspend()
check(rp.queue[D] and #requests == 0, "locking saves the position without network")
clock = clock + 600
answer{ pull = web(XP(41, 1), os.time() - 60) }
rp:onResume()
drainScheduled()
check(sentPosition() == nil and #events == 0 and not question() and rp.queue[D], "automatic fetch defers without blocking or discarding local progress")
reset()
answer{ pull = web(XP(42, 1), os.time() - 1200) }
rp:pull(false)
drainScheduled()
check(#events == 0 and not question(), "web position older than the unsent one ignored")

-- Locked with the book open: sent when the device wakes.
rp.settings.auto_pull, rp.settings.auto_push = nil, true
reset()
turn(rp, rui, XP(32, 1))
rp:onSuspend()
drainScheduled()
check(#requests == 0, "nothing sent while asleep")
clock = clock + 120
answer{ progress = { { timestamp = 1 } } }
rp:onResume()
rp:onNetworkConnected()
drainScheduled()
check(#requests == 1 and sentPosition().progress == XP(32, 1) and sentPosition().age == 120 and not requests[1].body.pull,
    "sent once after waking")
reset()
rp:onSuspend()
rp:onResume()
drainScheduled()
check(#requests == 0, "nothing new: waking makes no request")

-- A redraw is not reading: the time of an unsent position is kept.
turn(rp, rui, XP(32, 2))
rp:onSuspend()
local read_at = rp.queue[D].read_at
clock = clock + 60
rp:onPageUpdate(1)
rp:onSuspend()
check(rp.queue[D].read_at == read_at, "redraw keeps the reading time")
rp:onResume()
drainScheduled()

-- An explicit upload always wins.
reset()
clock = clock + 3600
rp:onTangThuPush()
drainScheduled()
check(sentPosition().age == 0 and sentPosition().want_replaced == nil, "explicit upload counts as read now")

-- A chapter this file does not have.
reset()
rui.document.isXPointerInDocument = function(_, xp) return tonumber(xp:match("DocFragment%[(%d+)")) <= 100 end
answer{ pull = web(XP(110, 1), os.time() - 5) }
rp:onTangThuPull()
drainScheduled()
check(#events == 0 and rui.rolling.xp == XP(32, 2), "does not jump to a missing chapter")
check(toasts()[1] and toasts()[1]:find("not in this file", 1, true), "says why")

-- The server knows that already.
reset()
answer{ pull = { missing = web(nil, os.time() - 4) } }
rp:onTangThuPull()
drainScheduled()
check(#events == 0 and toasts()[1] and toasts()[1]:find("not in this file", 1, true)
    and toasts()[1]:find("Chương web", 1, true), "missing chapter named by the server")

-- Versioned positions: defer, resume, resolve, and recheck remote choices.
do
    reset()
    rp.settings.auto_push, rp.settings.auto_pull, rp.settings.sync_stats = false, false, false
    turn(rp, rui, XP(33, 2))
    local remote = web(XP(34, 1), os.time())
    remote.version = 9
    answer{progress={{conflict=true,version=9}},pull=remote}
    rp:onTangThuSync()
    drainScheduled()
    check(sentPosition().base_version == 0 and rp.choice and rp.queue[D].blocked, "checked position asks before writing")
    rp.choice.buttons[3][1].callback()
    rp:onCloseDocument()
    drainScheduled()
    rp, rui = openBook(XP(33, 2))
    reset()
    answer{pull=remote}
    rp:onTangThuSync()
    drainScheduled()
    check(not sentPosition() and rp.choice and rp.queue[D].blocked, "later survives reopen and is not resubmitted")
    reset()
    answer{progress={{version=10}},pull=own(XP(33,2))}
    rp.choice.buttons[1][1].callback()
    drainScheduled()
    check(sentPosition().base_version == 9 and sentPosition().resolve and not rp.queue[D] and rp.versions[D] == 10,
        "keep local sends an explicit choice against the displayed version")
    reset()
    turn(rp, rui, XP(33, 3))
    remote.version = 11
    answer{progress={{stale=true,version=11}},pull=remote}
    rp:onTangThuSync()
    drainScheduled()
    check(sentPosition().base_version == 10 and rp.choice and rp.queue[D], "manual stale reply retains both choices")
    reset()
    remote.version = 12
    answer{pull=remote}
    rp.choice.buttons[2][1].callback()
    drainScheduled()
    check(rp.choice and rp.queue[D] and rui.rolling.xp == XP(33,3), "new remote version asks again")
    rp.choice.buttons[2][1].callback()
    drainScheduled()
    check(not rp.choice and not rp.queue[D] and rui.rolling.xp == XP(34,1) and rp.versions[D]==12,
        "remote choice jumps once, without publishing the local copy")
    reset()
    rp.settings.idle_upload = true
    turn(rp,rui,XP(35,1))
    turn(rp,rui,XP(35,2))
    check(#scheduled == 1 and #requests == 0, "idle upload coalesces page turns")
    answer{progress={{version=13}}}
    drainScheduled()
    check(#requests==1 and sentPosition().progress==XP(35,2), "one idle request after reading")
    reset()
    turn(rp,rui,XP(35,3))
    rp:onSuspend()
    drainScheduled()
    check(#requests==0 and rp.queue[D], "sleep cancels idle upload and keeps last change")
    rp.settings.idle_upload = false
    rp:onResume()
    rp.queue[D] = nil
end

-- An older server: separate requests, no ages expected back.
reset()
responses["PUT /tangthu/sync"] = nil
local legacy_pull = responses["GET /syncs/progress/" .. D]
responses["GET /syncs/progress/" .. D] = { 200, own(XP(33, 1)) }
turn(rp, rui, XP(33, 1))
rp:onTangThuSync()
drainScheduled()
check(#events == 0 and not next(rp.queue), "older server still gets the position")
responses["GET /syncs/progress/" .. D] = legacy_pull
-- 22. Versioned deltas on a batch server. Keep UI changes and acknowledgments
-- separate so the tests exercise the asynchronous job queue.
do
    local p, view = openBook(XP(50, 1))
    p:signIn("https://sach.example","ban-doc","key",true)
    drainScheduled()
    p.settings.auto_pull, p.settings.auto_push = false, false
    p.settings.sync_highlights, p.settings.sync_stats = true, false
    p.highlight_base[D], p.outbox[D], p.invalid[D], p.queue[D] = nil, nil, nil, nil
    local a = { pos0 = P.."1", pos1 = P.."4", text = "abc", color = "yellow", drawer = "lighten", note = "private" }
    view.annotation = { annotations = { a } }
    function view.annotation:getItemIndex(item)
        for i,x in ipairs(self.annotations) do if item == x then return i end end
    end
    function view.annotation:addItem(item) table.insert(self.annotations,item); return #self.annotations end
    local function reply(rows, removed, conflicts)
        answer{ annotation_delta = { annotations = rows or {}, removed = removed or {}, conflicts = conflicts or {} } }
    end
    local function row(note, v)
        return { id = "x", version = v, pos0 = a.pos0, pos1 = a.pos1, text = a.text, color = a.color,
            drawer = a.drawer, note = note }
    end
    local function req() return requests[1].body.annotation_delta end
    reset()
    reply()
    p:onTangThuPull()
    drainScheduled()
    check(req().pull and not next(req().annotations) and not next(req().delete)
        and not cjson.encode(req()):find("private",1,true), "fetch does not send a private note")
    check(p.outbox[D] and #view.annotation.annotations == 1, "fetch preserves pending edits")
    reset()
    p.settings.auto_push = true
    p:onSuspend()
    check(#requests == 0, "offline outbox does not turn on Wi-Fi")
    reply{row("private",1)}
    p:onResume()
    drainScheduled()
    check(req().annotations[1].note == "private" and not p.outbox[D], "note-only changes on wake")
    reset()
    a.color = "red"
    reply{row("web edit",2)}
    p:onTangThuSync()
    drainScheduled()
    local prev = req().annotations[1].previous
    check(prev.color == "yellow" and not prev.note and a.note == "web edit", "only changed field marked")
    reset()
    local saves, save = 0, p.save
    p.save = function() saves = saves + 1 end
    reply()
    p:onTangThuPull()
    drainScheduled()
    check(req().known.x == 2 and not next(req().annotations) and saves == 0, "unchanged delta skips flush")
    p.save = save
    reset()
    a.note = "mine"
    reply({row("theirs",3)}, {}, {"x"})
    p:onTangThuSync()
    drainScheduled()
    check(a.note == "mine" and p.outbox[D], "conflict retains both copies")
    reset()
    check(p.choice and p.choice.title:find("theirs",1,true), "compare both notes")
    p.choice.buttons[3][1].callback()
    reply({row("theirs",3)})
    p:onTangThuSync()
    drainScheduled()
    check(#req().annotations==0 and p.choice and p.outbox[D], "a deferred note is not posted again")
    local Delta = require("tangthu_delta")
    p.outbox.other = { edits = { k = { note="another book", text="x", pos0="a", pos1="b" } }, deleted={} }
    local plan = Delta.plan(p, D, true, false, {}, {})
    check(plan and plan.document=="other", "a deferred note does not block another book")
    p.outbox.other = nil
    reset()
    reply({row("mine",4)})
    p.choice.buttons[1][1].callback()
    drainScheduled()
    check(req().annotations[1].resolve_version==3 and req().annotations[1].previous.note=="theirs"
        and not p.outbox[D], "explicit local note chosen with version")
    reset()
    a.note="local again"
    reply({row("web edit",5)}, {}, {"x"})
    p:onTangThuSync()
    drainScheduled()
    reset()
    reply({row("web edit",5)})
    p.choice.buttons[2][1].callback()
    drainScheduled()
    check(not p.outbox[D] and a.note=="web edit", "remote choice applies only after checking")
    reset()
    a.note = string.rep("long note ", 20) .. "restore after delete"
    answer{annotation_delta={annotations={}, removed={"x"}, removed_versions={x=6}, conflicts={"x"}}}
    p:onTangThuSync()
    drainScheduled()
    check(p.choice and p.outbox[D] and p.choice.title:find("Deleted",1,true), "edit versus server delete")
    reset()
    reply({row(a.note,7)})
    p.choice.buttons[1][1].callback()
    check(shown[#shown].text:find("restore after delete",1,true), "read full notes before choosing")
    p.choice.buttons[2][1].callback()
    drainScheduled()
    check(req().annotations[1].resolve_version==6 and not p.outbox[D], "restore only the displayed deletion")
    reset()
    view.annotation.annotations = {}
    reply({row("another edit",8)}, {}, {"x"})
    p:onTangThuSync()
    drainScheduled()
    check(p.choice and req().delete.x==7 and p.outbox[D], "local delete versus remote edit")
    reset()
    reply({row("another edit",8)})
    p.choice.buttons[2][1].callback()
    drainScheduled()
    a = view.annotation.annotations[1]
    check(a and a.note=="another edit" and not p.outbox[D], "restore the remote highlight after rechecking")
    reset()
    reply()
    p:onTangThuPull()
    drainScheduled()
    check(not p.outbox[D] and #view.annotation.annotations == 1, "omission is not a tombstone")
    a.text = ""
    reset()
    reply({}, {"x"})
    p:onTangThuSync()
    drainScheduled()
    check(not req() and p.invalid[D] and #view.annotation.annotations == 1, "invalid snapshot blocked")
    a.text = "abc"
    view.annotation.annotations[2] = a
    reset()
    p:onTangThuSync()
    drainScheduled()
    check(not req() and p.invalid[D], "ambiguous ranges blocked")
    view.annotation.annotations[2] = nil
    a.note = "offline"
    online = false
    reset()
    p:onCloseDocument()
    drainScheduled()
    check(#requests == 0 and p.outbox[D], "offline close keeps changes")
    online = true
    local library = TangThu:new{ ui = { menu = { registerToMainMenu = function() end } } }
    reset()
    answer{annotation_delta = {error={status=503}}}
    library:onTangThuSync()
    drainScheduled()
    check(req().annotations[1].note == "offline" and p.outbox[D], "library retry after transient error")
    reset()
    reply{row("offline",3)}
    library:onTangThuSync()
    drainScheduled()
    check(not p.outbox[D], "library upload acknowledged")
    p:onReaderReady()
    reset()
    view.annotation.annotations = {}
    reply({},{"x"})
    p:onTangThuSync()
    drainScheduled()
    check(req().delete.x == 3 and not p.outbox[D], "explicit delete uses the acknowledged version")
    reset()
    local rows = {}
    for i=1,32 do
        rows[i] = { id="r"..i, version=1, pos0=P..(2*i), pos1=P..(2*i+1), text="x", color="red", drawer="lighten" }
    end
    reply(rows)
    p:onTangThuPull()
    runScheduled()
    check(#view.annotation.annotations == 12, "large applies yield to UI")
    drainScheduled()
    check(#view.annotation.annotations == 32, "all slices applied")
    reset()
    p.settings.auto_pull = true
    reply()
    for _=1,10 do p:onNetworkConnected(); drainScheduled() end
    check(#requests == 1, "reconnect storm limited")
    reset()
    answer{pull=own(XP(50,8))}
    p:onTangThuPull()
    drainScheduled()
    check(view.rolling.xp == XP(50,8), "restore same-device position on a different copy")
    reset()
    -- Page and resume coverage
    -- A page of acknowledgements drains a bounded part of the outbox.
    local Delta = require("tangthu_delta")
    local bulk = string.rep("d",32)
    p.outbox[bulk] = { edits={}, deleted={} }
    for i=1,3001 do
        local item = {pos0=XP(i,1),pos1=XP(i,2),text="x",note="n",color="yellow",drawer="lighten"}
        p.outbox[bulk].edits[item.pos0.."|"..item.pos1] = item
    end
    local pages,total = 0,0
    while p.outbox[bulk] and pages<20 do
        local q, snap = Delta.plan(p,bulk,true,false,{}, {})
        local list = cjson.decode(cjson.encode(q.annotations))
        check(#list<=192, "write page bounded")
        for _,r in ipairs(list) do
            total = total + 1
            r.id, r.version = "bulk-"..total, 1
        end
        Delta.apply(p,q,snap,{annotations=list,removed={},conflicts={}},function()return false end,function()end)
        pages = pages + 1
    end
    check(total==3001 and pages==16 and not p.outbox[bulk], "more than 3000 highlights in bounded pages")
    p.highlight_base[bulk] = nil
    reset()
    answer{annotation_delta={annotations={},removed={},conflicts={},next="page-a"}}
    p:onTangThuPull()
    runScheduled()
    reply()
    drainScheduled()
    check(#requests==2 and requests[2].body.annotation_delta.after=="page-a"
        and not requests[2].body.pull, "read cursor continues without repeating progress")
    reset()
    turn(p,view,XP(50,12))
    p.settings.auto_push, p.settings.auto_pull = true,true
    p:onSuspend()
    clock=clock+100
    answer{progress={{timestamp=1,stale=true}},pull=web(XP(50,15),os.time()-10),
        annotation_delta={annotations={},removed={},conflicts={}}}
    p:onResume()
    drainScheduled()
    check(view.rolling.xp==XP(50,15) and not question(), "authoritative stale result does not block reading")
    reset()
    view.document.isXPointerInDocument = function() error("unavailable") end
    answer{pull=web(XP(50,9),os.time())}
    p:onTangThuPull()
    drainScheduled()
    check(#events == 0, "cannot jump after xpointer validation fails")
    reset()
    turn(p,view,XP(51,1))
    p:onSuspend()
    clock = clock - 3600
    p:onResume()
    drainScheduled()
    check(not sentPosition() and p.queue[D], "reversed clock never turns an old position into a fresh upload")
    clock = clock + 3600
    reset()
    for i=1,70 do
        local id=string.format("%032x",i)
        p.queue[id] = {document=id,progress="1",read_at=os.time()}
    end
    answer{progress={{error={status=429}}}}
    p:onTangThuPush()
    drainScheduled()
    check(#requests[1].body.progress == 50 and sentPosition().document == D and p.queue[D], "bounded queue prioritizes open book and keeps failures")
    local user,site = p.settings.username,p.settings.site
    p:signOut()
    check(not next(p.queue), "other accounts cannot see waiting positions")
    p.settings.username,p.settings.site,p.settings.userkey = user,site,"key"
    p:restoreAccount()
    check(p.queue[D], "same account recovers offline queue")
end
os.time = real_time
-- Exercise the real incremental scanner with KOReader's column-oriented SQLite shape.
do
    local conn = { close = function() end }
    function conn:exec(sql)
        if sql:find("count(DISTINCT", 1, true) then
            return { { "AAAA" }, { "2026-12-05" }, { 42 }, { 2 }, { now } }, 1
        elseif sql:find("strftime", 1, true) then
            return { { "AAAA" }, { "2026-12-05" }, { 7 }, { 42 } }, 1
        elseif sql:find("max(b.title)", 1, true) then
            return { { "AAAA" }, { "Book" }, { "Writer" }, {}, { 50 }, { 1 }, { now }, { 0.5 }, {} }, 1
        end
    end
    stub("lua-ljsqlite3/init", { open = function() return conn end })
    Source.hasDb = function() return true end
    cache.meta.scanned, cache.meta.full_at = now, now
    cache.days.old = { date = "2020-01-01", book = "old", seconds = 10 }
    local ok, delta = Source.refresh(false, true)
    local wire = cjson.decode(cjson.encode(delta))
    check(ok and not wire.days.old and wire.days["2026-12-05|aaaa"].hours[8] == 42
        and wire.books.aaaa.title == "Book", "incremental IPC includes recent hours and books only")
    local full, replacement = Source.refresh(true, true)
    check(full and not replacement and not cache.days.old, "full rescan replaces deleted history")
    cache.remote.token = "previous-account"
    Source.reset(true)
    check(not cache.remote.token, "account reset clears snapshot token")
    Source.hasDb = hasDb
end

-- Exercise cancellation with the real poller and a stub child process.
do
    reset()
    local orig, posix = package.loaded.ffi, package.loaded["ffi/posix"]
    local killed, closed, done = 0, 0, 0
    package.loaded.ffi = { new = function() return {} end, C = { close = function() closed = closed + 1 end } }
    package.loaded["ffi/posix"] = {}
    local u = require("ffi/util")
    u.runInSubProcess = function() return 42,17 end
    u.isSubProcessDone = function() return killed > 0 end
    u.getNonBlockingReadSize = function() return 0 end
    u.terminateSubProcess = function() killed = killed + 1 end
    u.writeToFD = function() end
    local worker = dofile(plugin_dir.."/tangthu_net.lua")
    worker.run(function() end,function(result) if result == nil then done = done + 1 end end)
    runScheduled()
    worker.cancel()
    worker.cancel()
    drainScheduled()
    check(killed == 1 and closed == 1 and done == 1, "sleep cancels once and releases the worker")
    package.loaded.ffi, package.loaded["ffi/posix"] = orig,posix
end

if failures > 0 then
    print(failures .. " failure(s)")
    os.exit(1)
end
print("plugin tests: all passed")
