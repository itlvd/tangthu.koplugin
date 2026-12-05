--[[--
Tàng Thư: reading position sync between KOReader, the Tàng Thư web reader
and other devices.

It speaks the same protocol as KOReader's built-in "Progress sync" (kosync)
against <site>/kosync, with the Tàng Thư username and OPDS password, and
adds what the built-in plugin lacks for Tàng Thư:

  * no setup when the Tàng Thư OPDS catalog is already in KOReader (the
    account is taken from it);
  * automatic sync that spares the battery: while reading it only sends
    (position and changed highlights, after a pause in page turns); the
    latest position and highlights are fetched when a book is opened, the
    device wakes up or Wi-Fi comes back. Queued while offline; Wi-Fi is
    never turned on by the plugin itself;
  * jumps tell where the position comes from (chapter, web or device) and
    can be undone;
  * highlights and notes sync both ways with the website (KOReader 2024.04
    or newer, reflowable books downloaded from Tàng Thư);
  * reading statistics (tangthu_stats/): overview, year and months, reading
    calendar and streaks, habits, records, achievements and the open book,
    from KOReader's own statistics database merged with the reader's other
    devices and the website; they can be the sleep screen (with the book
    cover), and are sent to the website (koreader/STATS.md).

While this plugin is signed in, the built-in Progress sync is switched off
*in memory only* when it points at the same Tàng Thư server (or is not set
up), so both never fight over the position. Its settings are never touched:
removing this plugin brings it back exactly as it was.
]]

local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local JSON = require("json")
local LuaSettings = require("luasettings")
local Math = require("optmath")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local http = require("socket.http")
local logger = require("logger")
local ltn12 = require("ltn12")
local md5 = require("ffi/sha2").md5
local socket = require("socket")
local socketutil = require("socketutil")
local util = require("util")
local T = require("ffi/util").template

local TangThu = WidgetContainer:extend{
    name = "tangthu",
    -- Also in the file manager: statistics and the sleep screen. Everything
    -- about the open book checks self.ui.document.
    is_doc_only = false,
    settings_file = DataStorage:getSettingsDir() .. "/tangthu.lua",
}

require("tangthu_stats/plugin").mixin(TangThu)
local StatsSource = require("tangthu_stats/source")

-- Push after this many seconds without a page turn.
local PUSH_IDLE_DELAY = 20
-- Network timeouts (block, total), like the built-in plugin: never hang the UI.
local TIMEOUTS = { 3, 6 }
-- A highlight sync carries every highlight of the book.
local HIGHLIGHT_TIMEOUTS = { 5, 15 }

local function info(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

local function hostOf(url)
    return url and url:lower():match("^https?://([^/]+)")
end

-- The site address, from whatever the reader typed or copied (site, its
-- /opds catalog or its /kosync sync address).
local function siteOf(url)
    if not url then return nil end
    url = util.trim(url):gsub("/+$", "")
    url = url:gsub("/opds.*$", ""):gsub("/kosync.*$", "")
    if not url:match("^https?://[^/]+") then return nil end
    return url
end

-- OPDS passwords ignore case, spaces and dashes; the key is md5 of the
-- password as shown on the website.
local function keyOf(password)
    local normalized = (password or ""):lower():gsub("[%s%-]", "")
    return md5(normalized)
end

function TangThu:init()
    self.settings_obj = LuaSettings:open(self.settings_file)
    self.settings = self.settings_obj:readSetting("settings", {
        auto_sync = true,
        silent_jump = true,
    })
    self.queue = self.settings_obj:readSetting("queue", {})
    -- Per document: highlights as of the last sync, id -> { k = pos0|pos1,
    -- n = note, c = color }.
    self.highlight_base = self.settings_obj:readSetting("highlights", {})
    self.device_id = G_reader_settings:readSetting("device_id")
    if not self.device_id then
        self.device_id = self.settings.device_id or md5(tostring(os.time()) .. tostring(math.random()))
        self.settings.device_id = self.device_id
        self:save()
    end
    self.last_page_turn = 0
    self.push_task = function() self:pushChanges() end
    self.open_task = function() self:syncAll() end
    self:statsInit()
    self.ui.menu:registerToMainMenu(self)
    self:onDispatcherRegisterActions()
    -- The built-in plugin may already exist (plugins load in no fixed order).
    self:takeOverKOSync()
end

function TangThu:save()
    self.settings_obj:saveSetting("settings", self.settings)
    self.settings_obj:saveSetting("queue", self.queue)
    self.settings_obj:saveSetting("highlights", self.highlight_base)
    self.settings_obj:flush()
end

function TangThu:signedIn()
    return self.settings.site ~= nil and self.settings.username ~= nil and self.settings.userkey ~= nil
end

function TangThu:active()
    return self:signedIn() and self.settings.auto_sync
end

-- ---- built-in Progress sync ---------------------------------------------------------

-- Whether the built-in plugin syncs with this same Tàng Thư server (or is
-- not set up at all): then this plugin replaces it.
function TangThu:replacesKOSync()
    local kosync = self.ui.kosync
    if not kosync or not kosync.settings or not self:signedIn() then return false end
    local s = kosync.settings
    if not s.username or not s.userkey then return true end
    return hostOf(s.custom_server) == hostOf(self.settings.site)
end

function TangThu:takeOverKOSync()
    local kosync = self.ui.kosync
    if not self.ui.document or not kosync or kosync._tangthu or not self:replacesKOSync() then return end
    kosync._tangthu = true
    -- Instance fields only: the plugin's class and its saved settings stay
    -- untouched, so nothing remains once this plugin is removed.
    for _, handler in ipairs{ "onCloseDocument", "onPageUpdate", "onResume", "onSuspend",
                              "onNetworkConnected", "onNetworkDisconnecting" } do
        kosync[handler] = nil
    end
    kosync.registerEvents = function() end
    kosync.drainQueue = function(_, done) if done then done() end end
    -- Its menu and gestures still work, through this plugin.
    kosync.updateProgress = function(_, _, interactive)
        if interactive then self:push(true) end
    end
    kosync.getProgress = function(_, _, interactive)
        if interactive then self:pull(true) end
    end
    logger.info("Tàng Thư: built-in Progress sync is handled by the Tàng Thư plugin")
end

-- ---- HTTP -------------------------------------------------------------------------

-- Calls the kosync API. Returns the status code and the decoded body, or
-- nil and an error message when the network failed.
function TangThu:request(method, path, body, site, username, userkey, timeouts)
    site = site or self.settings.site
    local headers = {
        ["accept"] = "application/vnd.koreader.v1+json",
        ["x-auth-user"] = username or self.settings.username,
        ["x-auth-key"] = userkey or self.settings.userkey,
    }
    local source
    if body then
        local data = JSON.encode(body)
        headers["content-type"] = "application/json"
        headers["content-length"] = tostring(#data)
        source = ltn12.source.string(data)
    end
    local sink = {}
    timeouts = timeouts or TIMEOUTS
    socketutil:set_timeout(timeouts[1], timeouts[2])
    local code, resp_headers, status = socket.skip(1, http.request{
        url = site .. "/kosync" .. path,
        method = method,
        headers = headers,
        source = source,
        sink = ltn12.sink.table(sink),
    })
    socketutil:reset_timeout()
    if resp_headers == nil then
        logger.warn("Tàng Thư: network error", status or code)
        return nil, "Không kết nối được với Tàng Thư."
    end
    local ok, decoded = pcall(JSON.decode, table.concat(sink))
    if not ok or type(decoded) ~= "table" then decoded = {} end
    return code, decoded
end

-- ---- document -------------------------------------------------------------------

function TangThu:digest()
    if not self.ui.document then return nil end
    local doc = self.ui.doc_settings and self.ui.doc_settings:readSetting("partial_md5_checksum")
    if not doc and self.ui.document and self.ui.document.file then
        doc = util.partialMD5(self.ui.document.file)
    end
    return doc
end

function TangThu:position()
    if self.ui.document.info.has_pages then
        return tostring(self.ui.paging:getLastProgress()), Math.roundPercent(self.ui.paging:getLastPercent())
    end
    return self.ui.rolling:getLastProgress(), Math.roundPercent(self.ui.rolling:getLastPercent())
end

function TangThu:deviceName()
    local kosync = self.ui.kosync
    return kosync and kosync.settings and kosync.settings.kosync_hostname or Device.model
end

function TangThu:goTo(progress)
    local before = self:position()
    if self.ui.link and self.ui.link.addCurrentLocationToStack then
        pcall(self.ui.link.addCurrentLocationToStack, self.ui.link)
    end
    self.before_jump = before
    if self.ui.document.info.has_pages then
        self.ui:handleEvent(Event:new("GotoPage", tonumber(progress)))
    else
        self.ui:handleEvent(Event:new("GotoXPointer", progress))
    end
end

-- ---- sign-in ----------------------------------------------------------------------

function TangThu:signIn(site, username, password, quiet)
    site = siteOf(site)
    username = username and util.trim(username):lower()
    if not site or not username or username == "" or not password or password == "" then
        if not quiet then info("Hãy nhập địa chỉ Tàng Thư, tên đăng nhập và mật khẩu OPDS.") end
        return false
    end
    local userkey = keyOf(password)
    local code, body = self:request("GET", "/users/auth", nil, site, username, userkey)
    if code == 200 and body.service == "tangthu" then
        self.settings.site, self.settings.username, self.settings.userkey = site, username, userkey
        self:save()
        self:takeOverKOSync()
        if not quiet then
            info(T("Đã kết nối Tàng Thư: %1 @ %2.\nVị trí đọc sẽ tự đồng bộ với web và các máy khác.", username, hostOf(site)))
        end
        return true
    end
    if not quiet then
        if code == 200 then
            info("Địa chỉ này không phải máy chủ Tàng Thư.")
        elseif code then
            info(body.message or T("Tàng Thư trả lỗi %1.", code))
        else
            info(body)
        end
    end
    return false
end

-- Signs in with the Tàng Thư catalog saved in KOReader's OPDS plugin.
function TangThu:signInFromOPDS(quiet)
    local ok, opds = pcall(LuaSettings.open, LuaSettings, DataStorage:getSettingsDir() .. "/opds.lua")
    local servers = ok and opds:readSetting("servers") or {}
    for _, server in ipairs(servers) do
        if server.url and server.url:match("/opds") and server.username and server.password then
            if self:signIn(server.url, server.username, server.password, true) then
                if not quiet then
                    info(T("Đã dùng tài khoản OPDS %1 @ %2.", self.settings.username, hostOf(self.settings.site)))
                end
                return true
            end
        end
    end
    if not quiet then
        info("Không tìm thấy danh mục OPDS Tàng Thư nào (có tên đăng nhập và mật khẩu) trong KOReader.")
    end
    return false
end

function TangThu:signInDialog(touchmenu)
    local dialog
    dialog = MultiInputDialog:new{
        title = "Đăng nhập Tàng Thư",
        fields = {
            { text = self.settings.site or "https://", hint = "Địa chỉ Tàng Thư (https://...)" },
            { text = self.settings.username or "", hint = "Tên đăng nhập" },
            { text = "", hint = "Mật khẩu OPDS (trong Cài đặt cá nhân)", text_type = "password" },
        },
        buttons = {{
            { text = "Huỷ", id = "close", callback = function() UIManager:close(dialog) end },
            {
                text = "Đăng nhập",
                is_enter_default = true,
                callback = function()
                    local f = dialog:getFields()
                    UIManager:close(dialog)
                    NetworkMgr:runWhenOnline(function()
                        self:signIn(f[1], f[2], f[3])
                        if touchmenu then touchmenu:updateItems() end
                    end)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function TangThu:signOut()
    self.settings.site, self.settings.username, self.settings.userkey = nil, nil, nil
    self.queue = {}
    self.highlight_base = {}
    StatsSource.reset(true)
    self.stats_unsupported = nil
    self:save()
    info("Đã đăng xuất. Progress sync có sẵn sẽ hoạt động lại từ lần mở sách sau.")
end

-- ---- push / pull -----------------------------------------------------------------

function TangThu:enqueue(item)
    self.queue[item.document] = item
    self:save()
end

function TangThu:flushQueue()
    if next(self.queue) == nil then return end
    local changed = false
    for doc, item in pairs(self.queue) do
        local code = self:request("PUT", "/syncs/progress", item)
        if code == nil then break end -- still offline
        -- sent, or refused for good (bad data, signed out): drop it
        if code == 200 or code == 400 or code == 401 or code == 404 then
            self.queue[doc] = nil
            changed = true
        end
    end
    if changed then self:save() end
end

function TangThu:push(interactive)
    if not self:signedIn() then
        if interactive then info("Hãy đăng nhập Tàng Thư trước (menu Tàng Thư).") end
        return
    end
    local doc = self:digest()
    if not doc then return end
    local progress, percentage = self:position()
    if not interactive and progress == self.last_pushed then return end
    local item = {
        document = doc,
        progress = progress,
        percentage = percentage,
        device = self:deviceName(),
        device_id = self.device_id,
    }
    local function send()
        local code, body = self:request("PUT", "/syncs/progress", item)
        if code == 200 then
            self.last_pushed = progress
            if self.queue[doc] then
                self.queue[doc] = nil
                self:save()
            end
            if interactive then Notification:notify("Đã gửi vị trí đọc lên Tàng Thư.") end
            return
        end
        if code ~= 401 then self:enqueue(item) end
        if interactive then
            info(code and (body.message or T("Tàng Thư trả lỗi %1.", code)) or "Chưa gửi được (không có mạng). Vị trí sẽ được gửi khi có mạng.")
        end
    end
    if interactive then
        NetworkMgr:runWhenOnline(send)
    elseif NetworkMgr:isOnline() then
        send()
    else
        self:enqueue(item)
    end
end

local function describe(body)
    local where = body.tangthu and body.tangthu.chapter
    if not where or where == "" then
        where = T("%1%", Math.round((body.percentage or 0) * 100))
    end
    return T("%1 (từ %2)", where, body.device or "?")
end

function TangThu:pull(interactive)
    if not self:signedIn() then
        if interactive then info("Hãy đăng nhập Tàng Thư trước (menu Tàng Thư).") end
        return
    end
    local doc = self:digest()
    if not doc then return end
    local function fetch()
        self:flushQueue()
        local code, body = self:request("GET", "/syncs/progress/" .. doc)
        if code ~= 200 then
            if interactive then info(code and (body.message or T("Tàng Thư trả lỗi %1.", code)) or body) end
            return
        end
        if not body.progress then
            if interactive then info("Chưa có vị trí nào được lưu cho sách này.") end
            return
        end
        if body.device_id == self.device_id then
            if interactive then info("Vị trí mới nhất là của chính máy này.") end
            return
        end
        local current = self:position()
        if body.progress == current then
            if interactive then info("Đã ở đúng vị trí mới nhất.") end
            return
        end
        -- Automatic pulls only move forward in time: a position saved
        -- before the last page turned here is older than this device's.
        if not interactive and (body.timestamp or 0) <= self.last_page_turn then return end
        if interactive or self.settings.silent_jump then
            self:goTo(body.progress)
            Notification:notify("Đã đồng bộ: " .. describe(body))
        else
            UIManager:show(ConfirmBox:new{
                text = "Nhảy tới vị trí đọc mới nhất?\n" .. describe(body),
                ok_text = "Nhảy tới",
                ok_callback = function() self:goTo(body.progress) end,
            })
        end
    end
    if interactive then
        NetworkMgr:runWhenOnline(fetch)
    elseif NetworkMgr:isOnline() then
        fetch()
    end
end

-- ---- highlights and notes ----------------------------------------------------------

function TangThu:highlightsOn()
    return self:signedIn() and self.settings.sync_highlights ~= false
end

-- The highlights of the open book, or nil when they cannot sync (PDF and
-- other page documents, KOReader before annotations in 2024.04).
function TangThu:highlights()
    if not self.ui.document then return nil end
    local annotation = self.ui.annotation
    if self.ui.document.info.has_pages or not annotation or type(annotation.annotations) ~= "table" then
        return nil
    end
    local list = {}
    for _, a in ipairs(annotation.annotations) do
        if a.drawer and type(a.pos0) == "string" and type(a.pos1) == "string" then
            table.insert(list, a)
        end
    end
    return list
end

local function highlightKey(a) return a.pos0 .. "|" .. a.pos1 end
local function noteOf(v) return v ~= nil and v ~= "" and v or nil end
local function squash(s) return (tostring(s or ""):gsub("%s+", "")) end

-- Adds a highlight made on the website. It is skipped when the file does
-- not hold that text there (a different edition of the book).
function TangThu:addHighlight(r)
    local doc = self.ui.document
    if doc.isXPointerInDocument and not (doc:isXPointerInDocument(r.pos0) and doc:isXPointerInDocument(r.pos1)) then
        return false
    end
    if doc.getTextFromXPointers then
        local ok, text = pcall(doc.getTextFromXPointers, doc, r.pos0, r.pos1)
        if ok and type(text) == "string" and squash(text) ~= squash(r.text) then
            logger.warn("Tàng Thư: highlight text differs in this file, skipped", r.id)
            return false
        end
    end
    local note = noteOf(r.note)
    local datetime = noteOf(r.datetime)
    if not datetime and tonumber(r.created) and r.created > 0 then
        datetime = os.date("%Y-%m-%d %H:%M:%S", math.floor(r.created / 1000))
    end
    local item = {
        page = r.pos0, pos0 = r.pos0, pos1 = r.pos1, text = r.text, note = note, datetime = datetime,
        drawer = noteOf(r.drawer) or "lighten", color = noteOf(r.color) or "yellow",
    }
    if self.ui.toc and self.ui.toc.getTocTitleByPage then
        local ok, chapter = pcall(self.ui.toc.getTocTitleByPage, self.ui.toc, r.pos0)
        if ok then item.chapter = chapter end
    end
    if doc.getEPubCFIRangeFromXPointers then
        local ok, cfi = pcall(doc.getEPubCFIRangeFromXPointers, doc, r.pos0, r.pos1)
        if ok then item.epubcfi = cfi end
    end
    local index = self.ui.annotation:addItem(item)
    self.ui:handleEvent(Event:new("AnnotationsModified", { item, index_modified = index,
        nb_highlights_added = note and 0 or 1, nb_notes_added = note and 1 or 0 }))
    return true
end

-- Applies a note or color changed on the website.
function TangThu:updateHighlight(a, r)
    local note, color = noteOf(r.note), noteOf(r.color) or a.color
    if a.note == note and a.color == color then return false end
    local had_note = a.note ~= nil
    a.note, a.color = note, color
    local ev = { a, index_modified = self.ui.annotation:getItemIndex(a) }
    if had_note ~= (note ~= nil) then
        ev.nb_highlights_added, ev.nb_notes_added = note and -1 or 1, note and 1 or -1
    end
    self.ui:handleEvent(Event:new("AnnotationsModified", ev))
    return true
end

function TangThu:removeHighlight(a)
    local index = self.ui.annotation:getItemIndex(a)
    if not index then return end
    if self.ui.bookmark and self.ui.bookmark.removeItemByIndex then
        self.ui.bookmark:removeItemByIndex(index)
    else
        table.remove(self.ui.annotation.annotations, index)
    end
end

-- Syncs the highlights of the open book with the website. The server merges
-- them and answers the book's highlights; apply = false (book closing) only
-- sends what changed here and leaves the book as it is.
function TangThu:syncHighlights(apply, interactive)
    if not self:highlightsOn() or self.highlights_unsupported then return end
    local list = self:highlights()
    local doc = list and self:digest()
    if not doc then return end
    local base = self.highlight_base[doc] or {}
    local id_of, synced, sent, changes = {}, {}, {}, false
    for id, b in pairs(base) do
        id_of[b.k] = id
        table.insert(synced, id)
    end
    local by_key, sent_changed = {}, {}
    for _, a in ipairs(list) do
        local key = highlightKey(a)
        by_key[key] = a
        local id = id_of[key]
        local b = id and base[id]
        local changed = b == nil or b.n ~= (a.note or "") or b.c ~= (a.color or "")
        changes = changes or changed
        sent_changed[key] = changed
        table.insert(sent, { id = id, pos0 = a.pos0, pos1 = a.pos1, text = a.text or "", note = a.note or "",
            color = a.color or "", drawer = a.drawer, datetime = a.datetime, changed = changed or nil })
    end
    if not apply then
        for _, b in pairs(base) do
            if not by_key[b.k] then changes = true end -- deleted here
        end
        if not changes then return end
    end
    local code, body = self:request("PUT", "/tangthu/annotations", { document = doc, annotations = sent, synced = synced },
        nil, nil, nil, HIGHLIGHT_TIMEOUTS)
    if code == 404 and body.code == nil then
        self.highlights_unsupported = true -- a server without highlight sync
        return
    end
    if code ~= 200 or type(body.annotations) ~= "table" then
        if interactive and code ~= 404 then
            info(code and (body.message or T("Tàng Thư trả lỗi %1.", code)) or body)
        end
        return
    end
    local new_base, answered, redraw = {}, {}, false
    for _, r in ipairs(body.annotations) do
        if type(r) == "table" and type(r.id) == "string" and type(r.pos0) == "string" and type(r.pos1) == "string" then
            local key = highlightKey(r)
            answered[key] = true
            local a = by_key[key]
            if a and apply then
                redraw = self:updateHighlight(a, r) or redraw
                new_base[r.id] = { k = key, n = a.note or "", c = a.color or "" }
            elseif a then
                -- Not applied: what was sent is on the server now, but a
                -- website change to an unchanged one stays pending.
                local id = id_of[key]
                if id == r.id and not sent_changed[key] then
                    new_base[r.id] = base[id]
                else
                    new_base[r.id] = { k = key, n = a.note or "", c = a.color or "" }
                end
            elseif apply and self:addHighlight(r) then
                new_base[r.id] = { k = key, n = r.note or "", c = noteOf(r.color) or "yellow" }
                redraw = true
            end
        end
    end
    for id, b in pairs(base) do
        if not answered[b.k] and by_key[b.k] then
            if apply then
                self:removeHighlight(by_key[b.k]) -- deleted on the website
                redraw = true
            else
                new_base[id] = b
            end
        end
    end
    self.highlight_base[doc] = next(new_base) and new_base or nil
    self:save()
    if redraw then
        UIManager:setDirty(self.view and self.view.dialog or self.ui, "ui")
    end
    if interactive then
        Notification:notify(T("Đã đồng bộ %1 highlight với Tàng Thư.", #body.annotations))
    end
end

-- ---- when to sync (battery) ----------------------------------------------------------
-- Network use wakes the Wi-Fi radio, the main drain on an e-reader. So
-- while reading the plugin only sends (pushChanges: after a pause in page
-- turns, on close and on sleep); it fetches (syncAll) only when a book is
-- opened, the device wakes up or Wi-Fi comes back. Nothing happens while
-- Wi-Fi is off (positions are queued). The menu has manual push/pull.

-- Full sync: queued and current position out, latest position and
-- highlights in.
function TangThu:syncAll()
    if not NetworkMgr:isOnline() then return end
    if self:active() then
        self:push(false)
        self:pull(false)
    end
    self:syncHighlights(true)
    self:syncStats(true)
end

-- Sends what changed on this device; never fetches anything.
function TangThu:pushChanges()
    if self:active() then self:push(false) end
    if self:highlightsOn() and NetworkMgr:isOnline() then self:syncHighlights(false) end
end

-- ---- events ----------------------------------------------------------------------

function TangThu:onReaderReady()
    self:takeOverKOSync()
    self:rememberBook()
    self.last_page_turn = 0
    self.last_pushed = self:position()
    if not self:signedIn() and not self.settings.opds_checked and NetworkMgr:isOnline() then
        -- First run: sign in with the Tàng Thư OPDS catalog when there is one.
        self.settings.opds_checked = true
        self:save()
        UIManager:scheduleIn(2, function()
            if self:signInFromOPDS(true) then
                Notification:notify(T("Tàng Thư: đồng bộ vị trí đọc đã bật (%1).", self.settings.username))
                self:syncAll()
            end
        end)
        return
    end
    UIManager:scheduleIn(1, self.open_task)
end

function TangThu:onPageUpdate(page)
    if page == nil or not self:active() then return end
    self.last_page_turn = os.time()
    UIManager:unschedule(self.push_task)
    UIManager:scheduleIn(PUSH_IDLE_DELAY, self.push_task)
end

function TangThu:cancelTasks()
    UIManager:unschedule(self.push_task)
    UIManager:unschedule(self.open_task)
end

function TangThu:onCloseDocument()
    self:cancelTasks()
    self:pushChanges()
    self:rememberBook()
    self:announceAchievements()
    -- What was just read goes to the website (only when Wi-Fi is on).
    self:syncStats(false)
end

function TangThu:onSuspend()
    self:cancelTasks()
    self:pushChanges()
end

function TangThu:onResume()
    UIManager:scheduleIn(3, self.open_task)
end

function TangThu:onNetworkConnected()
    if not self:signedIn() then return end
    UIManager:unschedule(self.open_task)
    UIManager:scheduleIn(1, self.open_task)
end

function TangThu:onCloseWidget()
    self:cancelTasks()
end

function TangThu:onDispatcherRegisterActions()
    Dispatcher:registerAction("tangthu_sync", { category = "none", event = "TangThuSync", title = "Tàng Thư: đồng bộ vị trí đọc", reader = true })
    Dispatcher:registerAction("tangthu_push", { category = "none", event = "TangThuPush", title = "Tàng Thư: gửi vị trí và highlight của máy này", reader = true })
    Dispatcher:registerAction("tangthu_pull", { category = "none", event = "TangThuPull", title = "Tàng Thư: lấy vị trí và highlight mới nhất", reader = true })
    self:registerStatsActions(Dispatcher)
end

function TangThu:onTangThuSync()
    self:push(false)
    self:pull(true)
    NetworkMgr:runWhenOnline(function() self:syncHighlights(true, true) end)
    return true
end

function TangThu:onTangThuPush()
    self:push(true)
    NetworkMgr:runWhenOnline(function() self:syncHighlights(false, true) end)
    return true
end

function TangThu:onTangThuPull()
    self:pull(true)
    NetworkMgr:runWhenOnline(function() self:syncHighlights(true, true) end)
    return true
end

-- ---- menu ------------------------------------------------------------------------

function TangThu:addToMainMenu(menu_items)
    menu_items.tangthu = {
        text = "Tàng Thư",
        sorting_hint = "tools",
        sub_item_table_func = function() return self:menu() end,
    }
end

function TangThu:menu()
    local signed = function() return self:signedIn() end
    local reading = function() return self:signedIn() and self.ui.document ~= nil end
    return {
        {
            text = "Thống kê đọc",
            sub_item_table_func = function() return self:statsMenu() end,
            separator = true,
        },
        {
            text_func = function()
                if self:signedIn() then
                    return T("Tài khoản: %1 @ %2", self.settings.username, hostOf(self.settings.site))
                end
                return "Đăng nhập Tàng Thư…"
            end,
            keep_menu_open = true,
            callback = function(touchmenu) self:signInDialog(touchmenu) end,
        },
        {
            text = "Dùng tài khoản từ danh mục OPDS",
            keep_menu_open = true,
            callback = function(touchmenu)
                NetworkMgr:runWhenOnline(function()
                    self:signInFromOPDS(false)
                    touchmenu:updateItems()
                end)
            end,
            separator = true,
        },
        {
            text = "Đồng bộ ngay",
            enabled_func = reading,
            callback = function() self:onTangThuSync() end,
        },
        {
            text = "Lấy vị trí và highlight mới nhất",
            enabled_func = reading,
            callback = function() self:onTangThuPull() end,
        },
        {
            text = "Gửi vị trí và highlight của máy này",
            enabled_func = reading,
            callback = function() self:onTangThuPush() end,
        },
        {
            text = "Quay lại chỗ trước khi đồng bộ",
            enabled_func = function() return self.before_jump ~= nil and self.ui.document ~= nil end,
            callback = function()
                local back = self.before_jump
                self.before_jump = nil
                if self.ui.document.info.has_pages then
                    self.ui:handleEvent(Event:new("GotoPage", tonumber(back)))
                else
                    self.ui:handleEvent(Event:new("GotoXPointer", back))
                end
            end,
            separator = true,
        },
        {
            text = "Tự động đồng bộ",
            checked_func = function() return self.settings.auto_sync end,
            callback = function()
                self.settings.auto_sync = not self.settings.auto_sync
                self:save()
            end,
        },
        {
            text = "Đồng bộ highlight và ghi chú",
            checked_func = function() return self.settings.sync_highlights ~= false end,
            callback = function()
                self.settings.sync_highlights = self.settings.sync_highlights == false
                self:save()
            end,
        },
        {
            text = "Tự nhảy tới vị trí mới (không hỏi)",
            checked_func = function() return self.settings.silent_jump end,
            callback = function()
                self.settings.silent_jump = not self.settings.silent_jump
                self:save()
            end,
        },
        {
            text_func = function()
                if not self.ui.kosync then return "Progress sync có sẵn: không có" end
                if self.ui.kosync._tangthu then return "Progress sync có sẵn: đang do Tàng Thư đảm nhận" end
                if self:replacesKOSync() then return "Progress sync có sẵn: sẽ do Tàng Thư đảm nhận khi mở sách" end
                return "Progress sync có sẵn: dùng máy chủ khác, giữ nguyên"
            end,
            enabled_func = function() return false end,
            separator = true,
        },
        {
            text = "Đăng xuất",
            enabled_func = signed,
            keep_menu_open = true,
            callback = function(touchmenu)
                UIManager:show(ConfirmBox:new{
                    text = "Đăng xuất Tàng Thư trên máy này?",
                    ok_text = "Đăng xuất",
                    ok_callback = function()
                        self:signOut()
                        touchmenu:updateItems()
                    end,
                })
            end,
        },
    }
end

return TangThu
