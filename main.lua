--[[--
KeepaPage: reading position sync between KOReader, the KeepaPage web reader
and other devices.

It speaks the same protocol as KOReader's built-in "Progress sync" (kosync)
against <site>/kosync, with the KeepaPage username and OPDS password, and
adds what the built-in plugin lacks for KeepaPage:

  * no setup when the KeepaPage OPDS catalog is already in KOReader (the
    account is taken from it);
  * manual sync by default; optional background fetch on open or Wi-Fi
    return, and optional background upload on book close;
  * whenever it uses the network or changes something, a small message in
    the middle of the screen says so;
  * jumps tell where the position comes from (chapter, web or device) and
    can be undone;
  * highlights and notes sync both ways with the website (KOReader 2024.04
    or newer, reflowable books downloaded from KeepaPage);
  * reading statistics (tangthu_stats/): overview, year and months, reading
    calendar and streaks, habits, records, achievements and the open book,
    from KOReader's own statistics database merged with the reader's other
    devices and the website; they can be the sleep screen (with the book
    cover), and are sent to the website (koreader/STATS.md).

While this plugin is signed in, the built-in Progress sync is switched off
*in memory only* when it points at the same KeepaPage server (or is not set
up), so both never fight over the position. Its settings are never touched:
removing this plugin brings it back exactly as it was. When it synced by
itself, this plugin does too (auto-fetch and auto-upload are switched on).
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
local Net = require("tangthu_net")
local Delta = require("tangthu_delta")
local Choice = require("tangthu_choice")

-- The reader and file manager share settings and a single sync worker.
local shared, pending, running = { session = {} }, {}, false

-- Network timeouts (block, total) in the worker.
local TIMEOUTS = { 3, 6 }
-- A highlight sync carries every highlight of the book.
local HIGHLIGHT_TIMEOUTS = { 5, 15 }
local BATCH_TIMEOUTS = { 10, 45 }

local function info(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

-- A short message in the middle of the screen that closes by itself: every
-- change the plugin makes (jump, highlights, statistics) is shown this way.
local function toast(text)
    UIManager:show(InfoMessage:new{ text = text, timeout = 2, show_icon = false, modal = false, dismissable = false })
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

local SYNC_ACTION = "tangthu_sync"
local SYNC_GESTURES = {
    { "double_tap_top_right_corner", "Double tap top right corner" },
    { "double_tap_top_left_corner", "Double tap top left corner" },
    { "double_tap_bottom_right_corner", "Double tap bottom right corner" },
    { "double_tap_bottom_left_corner", "Double tap bottom left corner" },
    { "hold_top_right_corner", "Hold top right corner" },
    { "hold_top_left_corner", "Hold top left corner" },
    { "hold_bottom_right_corner", "Hold bottom right corner" },
    { "hold_bottom_left_corner", "Hold bottom left corner" },
}

local function syncGestureLabel(id)
    for _, it in ipairs(SYNC_GESTURES) do
        if it[1] == id then return it[2] end
    end
    return nil
end

local function hasOtherGestureActions(entry)
    if type(entry) ~= "table" then return false end
    for k, v in pairs(entry) do
        if k ~= SYNC_ACTION and k ~= "settings" and v then return true end
    end
    return false
end

local function clearSyncActionFromTable(tbl)
    if type(tbl) ~= "table" then return end
    for ges, entry in pairs(tbl) do
        if type(entry) == "table" and entry[SYNC_ACTION] then
            if hasOtherGestureActions(entry) then
                entry[SYNC_ACTION] = nil
                if type(entry.settings) == "table" and type(entry.settings.order) == "table" then
                    for i = #entry.settings.order, 1, -1 do
                        if entry.settings.order[i] == SYNC_ACTION then
                            table.remove(entry.settings.order, i)
                        end
                    end
                end
            else
                tbl[ges] = nil
            end
        end
    end
end

local function customMenuOrderMentionsTangThu(ui_type)
    if type(ui_type) ~= "string" then return false end
    local path = DataStorage:getSettingsDir() .. "/" .. ui_type .. "_menu_order.lua"
    local f = io.open(path, "r")
    if not f then return false end
    local content = f:read("*a")
    f:close()
    if type(content) ~= "string" then return false end
    return content:match('["\']tangthu["\']') ~= nil or content:match('["\']tangthu_sync["\']') ~= nil
end

local function pinTangThuInTabs(tabs)
    if type(tabs) ~= "table" then return tabs end
    for _, tab in pairs(tabs) do
        if type(tab) == "table" then
            local pinned = {}
            for i = #tab, 1, -1 do
                local item = tab[i]
                if type(item) == "table" and item._tangthu_pin then
                    pinned[#pinned + 1] = item
                    table.remove(tab, i)
                end
            end
            if #pinned > 0 then
                table.sort(pinned, function(a, b) return a._tangthu_pin < b._tangthu_pin end)
                for i = #pinned, 1, -1 do
                    table.insert(tab, 1, pinned[i])
                end
            end
        end
    end
    return tabs
end

local function patchMenuSorter()
    local ok, MenuSorter = pcall(require, "ui/menusorter")
    if not ok or type(MenuSorter) ~= "table" or type(MenuSorter.mergeAndSort) ~= "function"
            or MenuSorter._tangthu_patched then
        return
    end
    MenuSorter._tangthu_patched = true
    local orig = MenuSorter.mergeAndSort
    MenuSorter.mergeAndSort = function(ms, ui_type, item_table, order, ...)
        local tabs = orig(ms, ui_type, item_table, order, ...)
        if not customMenuOrderMentionsTangThu(ui_type) then
            pinTangThuInTabs(tabs)
        end
        return tabs
    end
end

-- OPDS passwords ignore case, spaces and dashes; the key is md5 of the
-- password as shown on the website.
local function keyOf(password)
    local normalized = (password or ""):lower():gsub("[%s%-]", "")
    return md5(normalized)
end

function TangThu:init()
    if not shared.settings then
        shared.settings_obj = LuaSettings:open(self.settings_file)
        shared.settings = shared.settings_obj:readSetting("settings", { silent_jump = true })
        shared.queue = shared.settings_obj:readSetting("queue", {})
        shared.versions = shared.settings_obj:readSetting("versions", {})
        shared.highlights = shared.settings_obj:readSetting("highlights", {})
        shared.settings.auto_sync = nil
        shared.outbox = shared.settings_obj:readSetting("outbox", {})
        shared.invalid = shared.settings_obj:readSetting("invalid", {})
        shared.accounts = shared.settings_obj:readSetting("accounts", {})
    end
    self.settings_obj, self.settings = shared.settings_obj, shared.settings
    self.versions = shared.versions
    self.queue, self.highlight_base = shared.queue, shared.highlights
    self.outbox, self.invalid = shared.outbox, shared.invalid
    self.device_id = G_reader_settings:readSetting("device_id")
    if not self.device_id then
        self.device_id = self.settings.device_id or md5(tostring(os.time()) .. tostring(math.random()))
        self.settings.device_id = self.device_id
        self:save()
    end
    self.last_page_turn = 0
    self.page_revision = 0
    self.open_task = function() self:syncAll() end
    self:statsInit()
    patchMenuSorter()
    self.ui.menu:registerToMainMenu(self)
    self:onDispatcherRegisterActions()
    -- The built-in plugin may already exist (plugins load in no fixed order).
    self:takeOverKOSync()
    self:applyPendingSyncGesture()
    if not self.ui.document and self:active() and (next(self.queue) or next(self.outbox)) then
        UIManager:scheduleIn(1, self.open_task)
    end
end

function TangThu:save()
    if self.saving_checkpoint then self.checkpoint_dirty = true; return end
    self.settings_obj:saveSetting("settings", self.settings)
    self.settings_obj:saveSetting("queue", self.queue)
    self.settings_obj:saveSetting("versions", self.versions)
    self.settings_obj:saveSetting("highlights", self.highlight_base)
    self.settings_obj:saveSetting("outbox", self.outbox)
    self.settings_obj:saveSetting("invalid", self.invalid)
    self.settings_obj:saveSetting("accounts", shared.accounts)
    self.settings_obj:flush()
end

function TangThu:signedIn()
    return self.settings.site ~= nil and self.settings.username ~= nil and self.settings.userkey ~= nil
end

-- Sends by itself on book close, and what is waiting after waking or when -- Wi-Fi returns.
function TangThu:active()
    return self:signedIn() and self.settings.auto_push == true
end

-- Fetches by itself when a book opens, the device wakes up or Wi-Fi returns.
function TangThu:autoPull()
    return self:signedIn() and self.settings.auto_pull == true
end

function TangThu:toast(text) toast(text) end

-- Serialize jobs across reader and file-manager instances so a close
-- followed by an open cannot race position or highlight writes.
local function nextJob()
    if running or #pending == 0 then return end
    running = true
    local job = table.remove(pending, 1)
    local function finish()
        running = false
        nextJob()
    end
    local ok, err = pcall(job, finish)
    if not ok then
        logger.warn("KeepaPage: could not start sync", err)
        finish()
    end
end

local function submit(job)
    pending[#pending + 1] = job
    nextJob()
end

function TangThu:background(work, done, finished, quiet)
    local msg = InfoMessage:new{
        text = "KeepaPage: syncing…", show_icon = false,
        modal = false, dismissable = false,
    }
    if not quiet then UIManager:show(msg) end
    Net.run(work, function(result)
        if not quiet then UIManager:close(msg) end
        local thread = coroutine.create(function() done(result) end)
        local function resume()
            local ok, err = coroutine.resume(thread)
            if not ok then logger.warn("KeepaPage: sync result failed", err) end
            if ok and coroutine.status(thread) == "suspended" then
                UIManager:scheduleIn(0.01, resume)
            else
                finished()
            end
        end
        resume()
    end)
end

-- ---- built-in Progress sync ---------------------------------------------------------

-- Whether the built-in plugin syncs with this same KeepaPage server (or is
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
    -- Whoever synced by itself with KeepaPage keeps that. Only once: turning
    -- it off in this plugin's menu is final.
    local s, own = kosync.settings, self.settings
    if s.auto_sync and s.username and s.userkey and not own.kosync_auto_kept
        and own.auto_push == nil and own.auto_pull == nil then
        own.kosync_auto_kept = true
        own.auto_push = true
        -- 3 = the built-in plugin was told never to jump.
        if s.sync_forward ~= 3 or s.sync_backward ~= 3 then own.auto_pull = true end
        self:save()
    end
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
    logger.info("KeepaPage: built-in Progress sync is handled by the KeepaPage plugin")
end

-- ---- HTTP -------------------------------------------------------------------------

-- Calls the kosync API. Returns the status code and the decoded body, or
-- nil and an error message when the network failed.
function TangThu:rawRequest(method, path, body, site, username, userkey, timeouts)
    site = site or self.settings.site
    local headers = {
        ["accept"] = "application/vnd.koreader.v1+json",
        ["x-auth-user"] = username or self.settings.username,
        ["x-auth-key"] = userkey or self.settings.userkey,
    }
    local source
    if body then
        local data = JSON.encode(body)
        if path == "/tangthu/sync" and #data > 16 * 1024 * 1024 then
            return 413, { message = "Sync batch too large." }
        end
        headers["content-type"] = "application/json"
        headers["content-length"] = tostring(#data)
        source = ltn12.source.string(data)
    end
    local sink = {}
    timeouts = timeouts or TIMEOUTS
    socketutil:set_timeout(timeouts[1], timeouts[2])
    local code, resp_headers, status = socket.skip(1, http.request{
        redirect = false,
        url = site .. "/kosync" .. path,
        method = method,
        headers = headers,
        source = source,
        sink = ltn12.sink.table(sink),
    })
    socketutil:reset_timeout()
    if resp_headers == nil then
        logger.warn("KeepaPage: network error", status or code)
        return nil, "Could not connect to KeepaPage."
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

-- KOReader answers page 1 for a place this file does not have (a chapter
-- added after it was downloaded), so ask before jumping.
function TangThu:hasPosition(progress)
    local doc = self.ui.document
    if doc.info.has_pages then
        local page = tonumber(progress)
        if not page or page < 1 then return false end
        return not doc.getPageCount or page <= doc:getPageCount()
    end
    if not doc.isXPointerInDocument then return false end
    local ok, found = pcall(doc.isXPointerInDocument, doc, progress)
    return ok and found == true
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

function TangThu:signIn(site, username, password, quiet, done)
    done = done or function() end
    site = siteOf(site)
    username = username and util.trim(username):lower()
    if not site or not username or username == "" or not password or password == "" then
        if not quiet then info("Please enter the KeepaPage URL, username, and OPDS password.") end
        done(false)
        return
    end
    local userkey = keyOf(password)
    submit(function(finished)
        if shared.sleeping then finished(); done(false); return end
        local session = shared.session
        self:background(function()
            local code, body = self:rawRequest("GET", "/users/auth", nil, site, username, userkey)
            return { code = code, body = body }
        end, function(result)
            if session ~= shared.session then done(false); return end
            local code, body = result and result.code, result and result.body
            if code == 200 and body.service == "tangthu" then
                if self:signedIn() and (self.settings.site ~= site or self.settings.username ~= username) then
                    self:clearSyncData()
                end
                shared.session, shared.legacy = {}, nil
                self.settings.site, self.settings.username, self.settings.userkey = site, username, userkey
                self:restoreAccount()
                self:save()
                self:takeOverKOSync()
                if not quiet then info(T("Connected to KeepaPage: %1 @ %2.", username, hostOf(site))) end
                done(true)
                return
            end
            if not quiet then
                if code == 200 then
                    info("This address is not a KeepaPage server.")
                elseif code then
                    info(body.message or T("KeepaPage returned error %1.", code))
                else
                    info(body or "Could not run background sync.")
                end
            end
            done(false)
        end, finished)
    end)
end

-- Signs in with the KeepaPage catalog saved in KOReader's OPDS plugin.
function TangThu:signInFromOPDS(quiet, done)
    local ok, opds = pcall(LuaSettings.open, LuaSettings, DataStorage:getSettingsDir() .. "/opds.lua")
    local servers = ok and opds:readSetting("servers") or {}
    local i = 0
    local function tryNext()
        for n = i + 1, #servers do
            i = n
            local server = servers[n]
            local host = type(server.url) == "string" and server.url:match("^https://([%w%.%-:]+)/opds/*$")
            local h = host and host:lower()
            local title = type(server.title) == "string" and server.title:lower()
            local known_host = h == "keepapage.com" or h == "read.io.vn"
            local named = title == "keepapage" or server.title == "Tàng Thư" or title == "tang thu"
            if host and (known_host or named) and server.username and server.password then
                self:signIn(server.url, server.username, server.password, true, function(signed)
                    if signed then
                        if not quiet then
                            info(T("Signed in with OPDS account %1 @ %2.", self.settings.username, hostOf(self.settings.site)))
                        end
                        if done then done(true) end
                    elseif not self.closed then
                        tryNext()
                    end
                end)
                return
            end
        end
        if not quiet then info("No working KeepaPage OPDS catalog found in KOReader.") end
        if done then done(false) end
    end
    tryNext()
end

function TangThu:signInDialog(touchmenu)
    local dialog
    dialog = MultiInputDialog:new{
        title = "Sign in to KeepaPage",
        fields = {
            { text = self.settings.site or "https://keepapage.com", hint = "KeepaPage URL (https://keepapage.com)" },
            { text = self.settings.username or "", hint = "Username" },
            { text = "", hint = "OPDS password (in Account Settings)", text_type = "password" },
        },
        buttons = {{
            { text = "Cancel", id = "close", callback = function() UIManager:close(dialog) end },
            {
                text = "Sign in",
                is_enter_default = true,
                callback = function()
                    local f = dialog:getFields()
                    UIManager:close(dialog)
                    NetworkMgr:runWhenConnected(function()
                        self:signIn(f[1], f[2], f[3], false, function()
                            if touchmenu and not self.closed then touchmenu:updateItems() end
                        end)
                    end)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

local function account(p)
    return p.settings.site .. "/" .. p.settings.username
end

function TangThu:restoreAccount()
    local id = account(self)
    local saved = shared.accounts[id]
    if shared.settings.previous_account and shared.settings.previous_account ~= id then
        -- Do not silently upload a previous reader's local book notes.
        self.settings.sync_highlights = false
    end
    if not saved then return end
    for _, name in ipairs{"queue", "highlight_base", "outbox", "invalid", "versions"} do
        for doc, data in pairs(saved[name] or {}) do self[name][doc] = data end
    end
    shared.accounts[id] = nil
end

function TangThu:clearSyncData()
    Choice.close(self)
    if self:signedIn() then
        self:rememberPosition()
        Delta.capture(self, self.document_digest)
        local id, saved = account(self), {}
        shared.accounts[id], shared.settings.previous_account = saved, id
        for _, name in ipairs{"queue", "highlight_base", "outbox", "invalid", "versions"} do
            saved[name] = {}
            for doc, data in pairs(self[name]) do
                saved[name][doc], self[name][doc] = data, nil
            end
        end
    end
    StatsSource.reset(true)
    shared.legacy, shared.limited_at = nil, nil
    self.highlights_unsupported, self.stats_unsupported = nil, nil
    self.settings.goal, self.settings.goal_dirty = nil, nil
end

function TangThu:signOut()
    shared.session = {}
    if Net.cancel then Net.cancel() end
    self:clearSyncData()
    self.settings.site, self.settings.username, self.settings.userkey = nil, nil, nil
    self:save()
    info("Signed out. Pending changes stay on this device for this account. Built-in Progress sync will resume the next time you open a book.")
end

-- ---- progress --------------------------------------------------------------------

function TangThu:positionItem(doc)
    local progress, percentage = self:position()
    if not progress or progress == "" then return end
    return { document = doc, progress = progress, percentage = percentage,
        device = self:deviceName(), device_id = self.device_id }
end

-- Keeps what was read here since the last upload in the queue, with the
-- time it was read, whether or not anything syncs by itself. An upload the
-- user asks for by name (force) counts as read now. A pending choice still needs review.
function TangThu:rememberPosition(force)
    if not self:signedIn() or not self.ui.document or not self.document_digest then return end
    local item = self:positionItem(self.document_digest)
    if not item then return end
    local queued = self.queue[item.document]
    if force then
        item.read_at = os.time()
    elseif queued then
        if queued.progress == item.progress then return end
    elseif item.progress == self.last_pushed then
        return
    end
    item.read_at = item.read_at or (self.last_page_turn > 0 and self.last_page_turn) or os.time()
    item.base_version = queued and queued.base_version or self.versions[item.document] or 0
    if queued and queued.blocked then item.blocked = true end
    self.queue[item.document] = item
    self:save()
end

-- The server orders positions by how long ago they were read: unlike a
-- time, that is right even when the clock of the device is not. Positions
-- queued by versions before 1.2.5 have no time.
local function wirePosition(item, want_replaced)
    return { document = item.document, progress = item.progress, percentage = item.percentage,
        device = item.device, device_id = item.device_id,
        age = item.read_at and math.max(0, os.time() - item.read_at) or nil,
        base_version = item.base_version or 0, resolve = item.resolve,
        want_replaced = want_replaced or nil }
end

-- The last position of the web or another device this book was shown.
function TangThu:markSeen(key)
    self.seen_position = key
    if self.ui.doc_settings then self.ui.doc_settings:saveSetting("tangthu_seen_position", key) end
end

local function describe(body)
    local where = body.tangthu and body.tangthu.chapter
    if not where or where == "" then
        where = T("%1%", Math.round((body.percentage or 0) * 100))
    end
    return T("%1 (from %2)", where, body.device or "?")
end

local function notInFile(body)
    return T("Position not in this file: %1. Download the book again to get its latest chapters.", describe(body))
end

-- replaced: body is no longer the saved position, this device just replaced
-- it with what was read here. Offer it once in case it was the wanted one.
function TangThu:applyPosition(body, job, replaced)
    local missing = type(body.missing) == "table" and body.missing
    if missing then
        -- The newest position is in a chapter this file does not have.
        local key = "missing@" .. tostring(missing.timestamp)
        if job.interactive or self.seen_position ~= key then
            self:markSeen(key)
            return notInFile(missing)
        end
    end
    if not body.progress then
        if job.interactive then return "No saved position for this book yet." end
        return
    end
    local function acceptVersion()
        if body.version and self.versions[job.digest] ~= body.version then
            self.versions[job.digest] = body.version
            self:save()
        end
    end
    if body.device_id == self.device_id and body.progress == job.uploaded then return end
    local unsent = job.queued
    if not job.interactive and job.stale then unsent = nil end
    local key = tostring(body.progress) .. "@" .. tostring(body.timestamp)
    local seen = self.seen_position == key
    if body.progress == self:position() then
        if body.version and unsent and self.queue[job.digest] == unsent and unsent.progress == body.progress then
            self.queue[job.digest], self.last_pushed = nil, body.progress
            self:save()
        end
        acceptVersion()
        self:markSeen(key)
        return
    end
    if unsent and body.version and job.interactive and not job.positions and self.queue[job.digest] == unsent
            and not unsent.blocked then
        unsent.blocked = true
        self:save()
    end
    if unsent and unsent.blocked and body.version then
        if not self:hasPosition(body.progress) then return notInFile(body) end
        if not job.interactive then return "Two reading positions. Use Sync to choose." end
        if job.accept_position ~= body.version or job.accept_item ~= unsent then
            Choice.position(self, job, body, function()
                return self:isCurrent(job) and shared.session == job.session
            end)
            return "Position pending your choice."
        end
        if self.page_revision ~= job.page_revision or self.queue[job.digest] ~= unsent then return end
        unsent, seen = nil, false
    end
    if replaced and seen then return end
    if not job.interactive then
        -- A position already offered is not brought up again by itself.
        if seen then return end
        local read_at = body.age and os.time() - body.age or body.timestamp or 0
        if not job.stale and read_at <= (unsent and unsent.read_at or job.last_page_turn) then return end
    end
    self:markSeen(key)
    if not self:hasPosition(body.progress) then
        return notInFile(body)
    end
    local function jump()
        if not self:isCurrent(job) or shared.session ~= job.session then return end
        if self.queue[job.digest] and self.queue[job.digest] ~= job.queued then return end
        self:goTo(body.progress)
        acceptVersion()
        if self.queue[job.digest] then
            self.queue[job.digest] = nil
            self:save()
        end
        if replaced then
            -- The server holds the page left behind: send this one.
            self.last_page_turn = os.time()
            self:sync{ push = true }
        else
            self.last_pushed = self:position()
        end
        return true
    end
    local moved = self.page_revision ~= job.page_revision or self:position() ~= job.position
    if not job.interactive and (moved or unsent or not self.settings.silent_jump) then
        return "A newer position is available. Use Fetch to review."
    end
    if not moved and not unsent and not seen and (job.interactive or self.settings.silent_jump) then
        jump()
        return "Synced: " .. describe(body)
    else
        UIManager:show(ConfirmBox:new{
            text = (unsent and "You also read this book elsewhere. Jump there?\n"
                or "A newer reading position is available. Jump there?\n") .. describe(body),
            ok_text = "Jump",
            cancel_text = "Stay here",
            ok_callback = function()
                if jump() then toast("Synced: " .. describe(body)) end
            end,
        })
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
-- The highlight styles of KOReader.
local drawers = { lighten = true, underscore = true, strikeout = true, invert = true }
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
            logger.warn("KeepaPage: highlight text differs in this file, skipped", r.id)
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
        drawer = drawers[r.drawer] and r.drawer or "lighten", color = noteOf(r.color) or "yellow",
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

-- Applies a note, color or style (drawer) changed on the website or another
-- device.
function TangThu:updateHighlight(a, r, drawer)
    local note, color = noteOf(r.note), noteOf(r.color) or a.color
    drawer = drawer or a.drawer
    if a.note == note and a.color == color and a.drawer == drawer then return false end
    local had_note = a.note ~= nil
    a.note, a.color, a.drawer = note, color, drawer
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
function TangThu:collectHighlights(apply, doc, list)
    if not self:highlightsOn() or self.highlights_unsupported then return end
    list = list or self:highlights()
    if not list then return end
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
        -- b.d is missing in what versions before 1.2.6 stored.
        local changed = b == nil or b.n ~= (a.note or "") or b.c ~= (a.color or "")
            or (b.d ~= nil and b.d ~= a.drawer)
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
    return { document = doc, annotations = sent, synced = synced },
        { base = base, id_of = id_of, sent_changed = sent_changed, by_key = by_key }
end

function TangThu:applyHighlights(body, sent, snapshot, apply)
    if type(body.annotations) ~= "table" then return end
    local base, id_of, sent_changed = snapshot.base, snapshot.id_of, snapshot.sent_changed
    local by_key = snapshot.by_key
    -- The document may have been edited while the request was in flight.
    -- Defer all incoming edits when the local snapshot changed.
    if apply then
        local current = {}
        for _, a in ipairs(self:highlights() or {}) do current[highlightKey(a)] = a end
        for _, a in ipairs(sent.annotations) do
            local live = current[highlightKey(a)]
            if not live or (live.note or "") ~= a.note or (live.color or "") ~= a.color
                or live.drawer ~= a.drawer then apply = false; break end
        end
        if apply then
            for key in pairs(current) do
                if not by_key[key] then apply = false; break end
            end
            if apply then by_key = current end
        end
    end
    -- A closed book's annotation objects may have changed too. Record
    -- exactly the values acknowledged by the server.
    if not apply then
        by_key = {}
        for _, a in ipairs(sent.annotations) do by_key[highlightKey(a)] = a end
    end
    local new_base, answered, redraw = {}, {}, false
    for _, r in ipairs(body.annotations) do
        if type(r) == "table" and type(r.id) == "string" and type(r.pos0) == "string" and type(r.pos1) == "string" then
            local key = highlightKey(r)
            local b = base[r.id]
            -- The same highlight, wherever the server places it: the book may
            -- have been republished since this file was downloaded.
            if b and by_key[b.k] then key = b.k end
            answered[key] = true
            local a = by_key[key]
            local drawer = drawers[r.drawer] and r.drawer or nil
            if a and apply then
                -- Another style is taken only when it changed on the server.
                -- One changed here before styles were synced (no b.d) is
                -- sent next time.
                local legacy = b and b.d == nil and not sent_changed[key]
                local theirs = b and b.d and not sent_changed[key] and drawer ~= b.s and drawer or nil
                redraw = self:updateHighlight(a, r, theirs) or redraw
                new_base[r.id] = { k = key, n = a.note or "", c = a.color or "",
                    d = legacy and drawer or a.drawer, s = drawer }
            elseif a then
                -- Not applied: what was sent is on the server now, but a
                -- website change to an unchanged one stays pending.
                local id = id_of[key]
                if id == r.id and not sent_changed[key] then
                    new_base[r.id] = base[id]
                else
                    new_base[r.id] = { k = key, n = a.note or "", c = a.color or "", d = a.drawer, s = drawer }
                end
            elseif apply and self:addHighlight(r) then
                new_base[r.id] = { k = key, n = r.note or "", c = noteOf(r.color) or "yellow",
                    d = drawer or "lighten", s = drawer }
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
    self.highlight_base[sent.document] = next(new_base) and new_base or nil
    self:save()
    if redraw then
        UIManager:setDirty(self.view and self.view.dialog or self.ui, "ui")
    end
    if redraw then
        return true
    end
end

-- ---- background sync --------------------------------------------------------------

-- NetworkMgr:isOnline() can resolve a hostname synchronously. Use the
-- connection check here and let the HTTP worker handle DNS and timeouts.
function TangThu:connected()
    return NetworkMgr:isConnected()
end

function TangThu:isCurrent(job)
    return not self.closed and not self.suspended and self.ui.document == job.document
        and self.document_digest == job.digest and self.document_session == job.document_session
end

-- Legacy servers keep working during a rolling deployment. Both wire
-- formats return the same result structure to the UI.
function TangThu:exchange(payload, legacy)
    local function responseMessage(body)
        if type(body) == "table" then return body.message end
        return body
    end
    if not legacy then
        local code, body = self:rawRequest("PUT", "/tangthu/sync", payload, nil, nil, nil, BATCH_TIMEOUTS)
        if code == 413 and payload.stats then
            -- Retry the smaller parts without making every sync encode stats twice.
            payload.stats = nil
            local result = self:exchange(payload, false)
            result.stats = { error = { status = 413, message = "Statistics too large to sync." } }
            return result
        end
        if code ~= 404 or body.code ~= nil then
            if code == 200 and type(body.api) == "number" and body.api >= 4 then return body end
            return { error = { status = code, message = responseMessage(body) } }
        end
    end

    local function part(method, path, data, timeouts)
        local code, body = self:rawRequest(method, path, data, nil, nil, nil, timeouts)
        if code == 200 then return body end
        return { error = { status = code, code = type(body) == "table" and body.code,
            message = responseMessage(body) } }
    end
    local result = { legacy = true, progress = {} }
    for i, item in ipairs(payload.progress or {}) do
        result.progress[i] = part("PUT", "/syncs/progress", item)
        if result.progress[i].error and not result.progress[i].error.status then break end
    end
    if payload.pull then result.pull = part("GET", "/syncs/progress/" .. payload.pull) end
    if payload.annotations then
        result.annotations = part("PUT", "/tangthu/annotations", payload.annotations, HIGHLIGHT_TIMEOUTS)
    end
    if payload.stats then result.stats = part("PUT", "/tangthu/stats", payload.stats, BATCH_TIMEOUTS) end
    if payload.stats_fetch then
        result.stats_remote = part("GET", "/tangthu/stats?device_id=" .. payload.stats_fetch, nil, BATCH_TIMEOUTS)
    end
    return result
end

function TangThu:handleSync(job, payload, highlights, result)
    if job.session ~= shared.session then return end
    local current = self:isCurrent(job)
    local interactive = job.interactive and current
    if not result or result.error then
        self.last_fetch = nil
        if interactive then
            toast(result and result.error.message or "Could not sync with KeepaPage. Please try again.")
        end
        return
    end
    if result.legacy then shared.legacy = true end
    local failure, notices, sent_position, stale_position = nil, {}, false, false
    local replaced
    for i, answer in ipairs(result.progress or {}) do
        local item = job.positions and job.positions[i]
        local err = answer.error
        if item and answer.document and item.document ~= answer.document then
            err = { message = "Unexpected document in position reply." }
        end
        local pendingChoice = answer.conflict or (answer.stale and answer.version and interactive
            and job.pull and item and item.document == job.digest)
        if item and pendingChoice and not err then
            if self.queue[item.document] == item then item.blocked = true; self:save() end
            if not (current and job.pull and item.document == job.digest) then
                notices[#notices + 1] = "Position pending. Open the book and use Sync to choose."
            end
        elseif item and not err then
            if answer.replaced and current and item.document == job.digest then replaced = answer.replaced end
            if answer.stale then stale_position = true else sent_position = true end
        end
        if item and not err and not answer.conflict and answer.version and not answer.stale then
            self.versions[item.document] = answer.version
        end
        if item and self.queue[item.document] == item and not pendingChoice then
            if not err then
                self.queue[item.document] = nil
            end
            if not err and current and item.document == job.digest then
                job.stale, job.uploaded = answer.stale, item.progress
                self.last_pushed = item.progress
            end
        end
        failure = failure or err
    end
    if sent_position and not (job.pull and job.digest) then
        notices[#notices + 1] = "Reading position uploaded to KeepaPage."
    elseif stale_position and interactive and not (job.pull and job.digest) then
        notices[#notices + 1] = "KeepaPage already has a newer reading position."
    end
    if sent_position or stale_position then self:save() end
    if interactive and payload.progress and next(self.queue) then
        notices[#notices + 1] = "Some positions are still queued."
    end
    if job.clock_warning then notices[#notices + 1] = "Check the device clock or use Upload to confirm the current position." end
    if job.digest and self.invalid[job.digest] then notices[#notices + 1] = "Invalid or duplicate highlight. Changes kept locally." end
    if current and job.pull and not job.accept_note and (replaced or result.pull and not result.pull.error) then
        notices[#notices + 1] = self:applyPosition(replaced or result.pull, job, replaced ~= nil)
    end
    if payload.annotation_delta and self:highlightsOn() then
        local req, body = payload.annotation_delta, result.annotation_delta
        job.received = body and not body.error
        job.skipped[req.document] = true
        if not body then
            notices[#notices + 1] = "Server update needed for safe highlight sync. Edits kept locally."
        elseif body.error then
            failure = failure or body.error
            notices[#notices + 1] = "Highlights pending. " .. (body.error.message or "Retry later.")
        else
            local function valid()
                return req.document == job.digest and self:isCurrent(job) and self:highlightsOn()
            end
            local redraw, warning = Delta.apply(self, req, highlights, body, valid, function()
                coroutine.yield()
                if shared.session ~= job.session then error("account changed") end
            end)
            if redraw and valid() then
                UIManager:setDirty(self.view and self.view.dialog or self.ui, "ui")
                notices[#notices + 1] = "Highlights updated from web."
            end
            if interactive and req.pull and valid() then
                local resolution = Choice.annotation(self, job, body, function()
                    return valid() and shared.session == job.session
                end, Delta.capture)
                if resolution then warning = resolution end
            end
            if warning then notices[#notices + 1] = warning end
            job.after = req.pull and type(body.next) == "string" and body.next ~= "" and body.next or nil
            job.more = job.after or (not warning and highlights.more)
            if job.more then job.skipped[req.document] = nil end
        end
    end
    if result.annotations and payload.annotations then
        if result.legacy and result.annotations.error and result.annotations.error.status == 404
                and not result.annotations.error.code then
            self.highlights_unsupported = true
        elseif not result.annotations.error then
            if self:applyHighlights(result.annotations, payload.annotations, highlights,
                    current and job.pull and self:highlightsOn()) then
                notices[#notices + 1] = "Highlights updated from web."
            elseif not job.pull then
                notices[#notices + 1] = "Highlights and notes uploaded to KeepaPage."
            end
            if current then Delta.capture(self, job.digest) end
        end
    end
    if job.stats_plan and self:statsSyncOn() and self:applyStatsResult(job.stats_plan, result) then
        notices[#notices + 1] = "Reading statistics updated."
        if current and job.stats_updated then job.stats_updated() end
    end
    failure = failure or (result.pull and result.pull.error)
        or (result.annotations and result.annotations.error)
        or (result.stats and result.stats.error) or (result.stats_remote and result.stats_remote.error)
    if failure and failure.status == 429 then shared.limited_at = os.time() end
    if interactive and failure then
        notices[#notices + 1] = failure.message or "Could not sync all data."
    elseif interactive and #notices == 0 then
        notices[1] = "Synced with KeepaPage."
    end
    if #notices > 0 and not self.choice and not job.more and not self.suspended and not shared.sleeping then
        toast(table.concat(notices, "\n"))
    end
end

function TangThu:sync(options)
    if not self:signedIn() or self.closed or (self.suspended and not options.closing) then return end
    local document = self.ui.document
    if document and not self.document_digest then self.document_digest = self:digest() end
    local digest = document and self.document_digest
    local position = digest and self:position()
    local job = {
        document = document, digest = digest, document_session = self.document_session,
        position = position, page_revision = self.page_revision, last_page_turn = self.last_page_turn,
        session = shared.session, interactive = options.interactive, pull = options.pull,
        stats_updated = options.stats_updated, skipped = {},
        accept_position = options.accept_position, accept_item = options.accept_item, accept_note = options.accept_note,
    }
    if position then self:rememberPosition(options.push and options.force_push) end
    if shared.sleeping or self.suspended then return end
    local closed_annotations
    if options.closing and shared.legacy then
        -- KOReader releases the document as soon as this event returns.
        local list = self:highlights()
        closed_annotations = list and {}
        for _, a in ipairs(list or {}) do
            closed_annotations[#closed_annotations + 1] = {
                pos0 = a.pos0, pos1 = a.pos1, text = a.text, note = a.note,
                color = a.color, drawer = a.drawer, datetime = a.datetime,
            }
        end
    end
    -- KOReader flushes its statistics when it closes the book. The scheduled
    -- worker starts after all close handlers, so do not flush twice here.
    if options.pull and not options.interactive then
        if self.auto_pull_pending and not options.push then return end
        self.auto_pull_pending = true
    end
    local function start(finished)
        local function finish()
            if options.pull and not options.interactive then self.auto_pull_pending = nil end
            finished()
        end
        local current = self:isCurrent(job)
        local since_limit = shared.limited_at and os.time() - shared.limited_at
        if not options.interactive and since_limit and since_limit >= 0 and since_limit < 60 then
            finish()
            return
        end
        if shared.sleeping or self.suspended or job.session ~= shared.session or (not current and not options.closing)
                or (not options.interactive and not self:connected()) then
            finish()
            return
        end
        local payload = {}
        if options.push then
            local positions = {}
            job.positions = {}
            local function add(item)
                if not item or item.blocked then return end
                if not item.read_at or item.read_at > os.time() or item.clock_invalid then
                    if not item.clock_invalid then item.clock_invalid = true; self:save() end
                    job.clock_warning = true
                    return
                end
                job.positions[#job.positions + 1] = item
                positions[#positions + 1] = wirePosition(item,
                    options.interactive and options.pull and item.document == digest)
            end
            add(self.queue[digest])
            local rest = {}
            for doc, item in pairs(self.queue) do if doc ~= digest then rest[#rest + 1] = item end end
            table.sort(rest, function(a, b) return (a.read_at or 0) < (b.read_at or 0) end)
            for _, item in ipairs(rest) do
                if #positions >= 50 then break end
                add(item)
            end
            if #positions > 0 then payload.progress = positions end
        end
        if options.pull then
            payload.pull = digest
            job.queued = digest and self.queue[digest]
        end
        local highlights
        local function plan(first)
            if not (options.push or options.pull) then return end
            local live
            if digest and self:isCurrent(job) then live = Delta.capture(self, digest) end
            if shared.legacy then
                if first and digest and not self.invalid[digest] and (live or closed_annotations) then
                    if options.push then
                        payload.annotations, highlights = self:collectHighlights(options.pull, digest, closed_annotations)
                    elseif not self.outbox[digest] then
                        local _, snap = self:collectHighlights(true, digest)
                        if snap then
                            payload.annotations = { document = digest, annotations = {}, synced = {} }
                            highlights = snap
                        end
                    end
                end
            else
                local pull = options.pull and (first or job.more) and true or false
                payload.annotation_delta, highlights = Delta.plan(self, digest, options.push and not job.after,
                    pull, live, job.skipped)
                if payload.annotation_delta then payload.annotation_delta.after = job.after end
            end
        end
        plan(true)
        if options.stats then
            job.stats_plan = self:planStats(options.interactive, options.fetch_stats ~= false)
            if job.stats_plan and options.interactive then self:flushReadingSession() end
            if job.stats_plan and not options.interactive and self:autoPull() and not self:active() then
                job.stats_plan.read_only = true
            end
        end
        if not next(payload) and not job.stats_plan then
            if options.interactive and not self.suspended then
                if job.clock_warning then toast("Check the device clock or use Upload to confirm the position.")
                elseif next(self.invalid) then toast("Invalid or duplicate highlight. Changes kept locally.")
                elseif next(self.queue) or next(self.outbox) then toast("Changes pending. Open the book and use Sync to review.")
                else toast("Synced with KeepaPage.") end
            end
            finish()
            return
        end
        local pages = 0
        local function send()
            pages = pages + 1
            job.more, job.received = false, false
            self:background(function()
                local scan
                if job.stats_plan then
                    payload.stats, payload.stats_fetch, scan = self:prepareStats(job.stats_plan)
                    payload.stats_token = job.stats_plan.token
                end
                local result = next(payload) and self:exchange(payload, shared.legacy) or {}
                result.stats_scan = scan
                return result
            end, function(result)
                self:handleSync(job, payload, highlights, result)
            end, function()
                if not job.received or pages >= 48 or shared.sleeping or job.session ~= shared.session
                    or not (job.more or next(job.skipped) and options.push and next(self.outbox))
                    or not self:connected() then finish(); return end
                job.stats_plan, job.positions = nil, {}
                payload = {}
                plan(false)
                if payload.annotation_delta then send() else finish() end
            end, pages > 1 or not options.interactive)
        end
        send()
    end
    if options.closing then
        UIManager:scheduleIn(0.1, function() submit(start) end)
    else
        submit(start)
    end
end

function TangThu:manualSync(options)
    if not self:signedIn() then
        info("Please sign in to KeepaPage first (KeepaPage menu).")
        return true
    end
    local document, session = self.ui.document, shared.session
    options.interactive = true
    NetworkMgr:runWhenConnected(function()
        if self.ui and self.ui.document == document and shared.session == session then self:sync(options) end
    end)
    return true
end

function TangThu:push(interactive)
    if interactive then return self:onTangThuPush() end
    self:sync{ push = true }
end

function TangThu:pull(interactive)
    if interactive then return self:onTangThuPull() end
    self:sync{ pull = true }
end

function TangThu:syncAll()
    if self.closed or shared.sleeping or self.suspended then return end
    if self.ui.document then
        if self:active() and self.annotations_dirty then Delta.capture(self, self.document_digest) end
        local push, pull = self:active() and (next(self.queue) ~= nil or next(self.outbox) ~= nil), self:autoPull()
        if pull and self.last_fetch and os.time() >= self.last_fetch and os.time() - self.last_fetch < 60 then pull = false end
        if (push or pull) and self:connected() then
            if pull then self.last_fetch = os.time() end
            self:sync{ push = push, pull = pull }
        end
    elseif self:active() and self:connected() then
        self:sync{ push = true, stats = true }
    end
end

-- ---- KOReader events --------------------------------------------------------------

function TangThu:onReaderReady()
    self.last_fetch = nil
    self:takeOverKOSync()
    self:applyPendingSyncGesture()
    self:rememberBook()
    self.document_digest = self:digest()
    self.document_session = {}
    local last_turn = self.ui.doc_settings and self.ui.doc_settings:readSetting("tangthu_last_page_turn")
    self.last_page_turn = tonumber(last_turn) or 0
    -- What was read before and not sent is in the queue.
    self.last_pushed = self:position()
    self.before_jump = nil
    self.seen_position = self.ui.doc_settings and self.ui.doc_settings:readSetting("tangthu_seen_position")
    if self:autoPull() or (self:active() and (next(self.queue) or next(self.outbox))) then UIManager:scheduleIn(1, self.open_task) end
    if not self:signedIn() and not self.settings.opds_checked and self:connected() then
        self.settings.opds_checked = true
        self:save()
        self:signInFromOPDS(true, function(signed)
            if signed and not self.closed then
                toast(T("KeepaPage: signed in (%1).", self.settings.username))
                self:syncAll()
            end
        end)
    end
end

function TangThu:stopIdleUpload()
    if self.idle_task then UIManager:unschedule(self.idle_task); self.idle_task = nil end
end

-- Opt-in debounce. Never start Wi-Fi or hold the page turn for a request.
function TangThu:scheduleIdleUpload()
    self:stopIdleUpload()
    if not self.settings.idle_upload or not self:signedIn() or not self.document_session then return end
    local session, book = shared.session, self.document_session
    self.idle_task = function()
        self.idle_task = nil
        if shared.session ~= session or self.document_session ~= book or self.suspended
                or self.closed or not self.settings.idle_upload then return end
        self:checkpoint(false)
        if self:connected() and (next(self.queue) or next(self.outbox)) then self:sync{ push = true } end
    end
    UIManager:scheduleIn(10, self.idle_task)
end

function TangThu:onPageUpdate(page)
    if page == nil or not self.document_session then return end
    self.page_revision = self.page_revision + 1
    self:scheduleIdleUpload()
    self.last_page_turn = os.time()
    if self.ui.doc_settings then self.ui.doc_settings:saveSetting("tangthu_last_page_turn", self.last_page_turn) end
end

function TangThu:onPosUpdate(pos)
    self:onPageUpdate(pos)
end

-- Coalesce book metadata, position and annotation writes on close/sleep.
function TangThu:checkpoint(closing)
    self.saving_checkpoint = true
    local ok, err = pcall(function()
        if closing then self:rememberBook() end
        self:rememberPosition()
        Delta.capture(self, self.document_digest or self:digest())
    end)
    self.saving_checkpoint = nil
    if self.checkpoint_dirty then self.checkpoint_dirty = nil; self:save() end
    if not ok then logger.warn("KeepaPage: could not checkpoint", err) end
end

function TangThu:onAnnotationsModified()
    self.annotations_dirty = true
    self:scheduleIdleUpload()
end

function TangThu:onCloseDocument()
    Choice.close(self)
    self:stopIdleUpload()
    UIManager:unschedule(self.open_task)
    self:checkpoint(true)
    if self:active() then
        self:sync{ push = true, stats = true, closing = true }
    end
    self.document_session = nil
    self.document_digest = nil
    UIManager:scheduleIn(1, function()
        if not shared.sleeping and not self.ui.document then self:announceAchievements() end
    end)
end

function TangThu:onSuspend()
    Choice.close(self)
    self:stopIdleUpload()
    -- Only saved here, never sent: the radio goes off with the screen.
    self:checkpoint(false)
    shared.sleeping = true
    self.suspended = true
    if Net.cancel then Net.cancel() end
    UIManager:unschedule(self.open_task)
end

function TangThu:onResume()
    shared.sleeping = false
    self.suspended = false
    if self:autoPull() or self:active() then
        UIManager:unschedule(self.open_task)
        UIManager:scheduleIn(2, self.open_task)
    end
end

function TangThu:onNetworkConnected()
    if self:autoPull() or self:active() then
        UIManager:unschedule(self.open_task)
        UIManager:scheduleIn(1, self.open_task)
    end
end

function TangThu:onCloseWidget()
    Choice.close(self)
    self:stopIdleUpload()
    self.closed = true
    UIManager:unschedule(self.open_task)
end

function TangThu:onDispatcherRegisterActions()
    Dispatcher:registerAction("tangthu_sync", { category = "none", event = "TangThuSync", title = "KeepaPage: sync now", general = true })
    Dispatcher:registerAction("tangthu_push", { category = "none", event = "TangThuPush", title = "KeepaPage: upload position and highlights", reader = true })
    Dispatcher:registerAction("tangthu_pull", { category = "none", event = "TangThuPull", title = "KeepaPage: fetch latest position and highlights", reader = true })
    self:registerStatsActions(Dispatcher)
end

function TangThu:onTangThuSync()
    return self:manualSync{ push = true, pull = true, stats = true }
end

function TangThu:onTangThuPush()
    return self:manualSync{ push = true, force_push = true }
end

function TangThu:onTangThuPull()
    return self:manualSync{ pull = true }
end

-- ---- quick sync gesture ------------------------------------------------------------

function TangThu:isTouchDevice()
    return not Device.isTouchDevice or Device:isTouchDevice()
end

function TangThu:gestureScopes()
    if self.ui and self.ui.document then
        return "gesture_reader", "gesture_fm"
    end
    return "gesture_fm", "gesture_reader"
end

function TangThu:gesturePlugin()
    local g = self.ui and self.ui.gestures
    if not g or type(g.gestures) ~= "table" then return nil end
    local settings_data = g.settings_data or g.gestures_settings
    if not settings_data or not settings_data.readSetting then return nil end
    return g, settings_data
end

function TangThu:currentSyncGesture()
    local g, settings_data = self:gesturePlugin()
    local cur_tbl, other_tbl
    if g then
        local _, other_scope = self:gestureScopes()
        cur_tbl = g.gestures
        other_tbl = settings_data:readSetting(other_scope)
    else
        local ok, gs = pcall(LuaSettings.open, LuaSettings, DataStorage:getSettingsDir() .. "/gestures.lua")
        if ok and gs then
            local cur_scope, other_scope = self:gestureScopes()
            cur_tbl = gs:readSetting(cur_scope)
            other_tbl = gs:readSetting(other_scope)
        end
    end
    local function findIn(tbl)
        if type(tbl) ~= "table" then return nil end
        for _, it in ipairs(SYNC_GESTURES) do
            local entry = tbl[it[1]]
            if type(entry) == "table" and entry[SYNC_ACTION] then return it[1] end
        end
        for ges, entry in pairs(tbl) do
            if type(entry) == "table" and entry[SYNC_ACTION] then return ges end
        end
    end
    return findIn(cur_tbl) or findIn(other_tbl)
end

function TangThu:syncGestureMenuTitle(prefix)
    local cur = self:currentSyncGesture()
    if not cur then return prefix .. ": Off" end
    return prefix .. ": " .. (syncGestureLabel(cur) or "Custom")
end

function TangThu:writeSyncGesture(gesture_id, touchmenu)
    local g, settings_data = self:gesturePlugin()
    if not g then
        info("Please enable the Gestures plugin (Settings › Taps and gestures) to use quick sync gestures.")
        return false
    end
    local cur_scope, other_scope = self:gestureScopes()
    local cur_tbl = g.gestures
    local other_tbl = settings_data:readSetting(other_scope)
    clearSyncActionFromTable(cur_tbl)
    if type(other_tbl) == "table" then
        clearSyncActionFromTable(other_tbl)
    end
    if gesture_id then
        cur_tbl[gesture_id] = { [SYNC_ACTION] = true }
        if type(other_tbl) == "table" then
            other_tbl[gesture_id] = { [SYNC_ACTION] = true }
            self.settings.pending_sync_gesture = nil
        else
            -- Other view has not saved defaults yet; apply once it opens so we
            -- never overwrite KOReader's built-in gesture defaults.
            self.settings.pending_sync_gesture = { scope = other_scope, gesture = gesture_id }
        end
    else
        self.settings.pending_sync_gesture = nil
    end
    self:save()
    settings_data:saveSetting(cur_scope, cur_tbl)
    if type(other_tbl) == "table" then
        settings_data:saveSetting(other_scope, other_tbl)
    end
    g.updated = true
    if settings_data.flush then settings_data:flush() end
    if touchmenu and not self.closed then touchmenu:updateItems() end
    if gesture_id then
        toast("Sync gesture set: " .. (syncGestureLabel(gesture_id) or gesture_id) .. ".")
    else
        toast("Quick sync gesture turned off.")
    end
    return true
end

function TangThu:setSyncGesture(gesture_id, touchmenu)
    local g, settings_data = self:gesturePlugin()
    if not g then
        info("Please enable the Gestures plugin (Settings › Taps and gestures) to use quick sync gestures.")
        return
    end
    if not gesture_id then
        self:writeSyncGesture(nil, touchmenu)
        return
    end
    local _, other_scope = self:gestureScopes()
    local other_tbl = settings_data:readSetting(other_scope)
    local conflict = hasOtherGestureActions(g.gestures[gesture_id])
        or (type(other_tbl) == "table" and hasOtherGestureActions(other_tbl[gesture_id]))
    if conflict then
        local label = syncGestureLabel(gesture_id) or gesture_id
        UIManager:show(ConfirmBox:new{
            text = T("The \"%1\" gesture is already assigned to another action.\nReplace it with KeepaPage sync?", label),
            ok_text = "Replace",
            ok_callback = function() self:writeSyncGesture(gesture_id, touchmenu) end,
        })
        return
    end
    self:writeSyncGesture(gesture_id, touchmenu)
end

function TangThu:applyPendingSyncGesture()
    local pending_ges = self.settings and self.settings.pending_sync_gesture
    if type(pending_ges) ~= "table" or not pending_ges.scope or not pending_ges.gesture then return end
    local cur_scope = self:gestureScopes()
    if pending_ges.scope ~= cur_scope then return end
    local g, settings_data = self:gesturePlugin()
    if not g then return end
    local gesture_id = pending_ges.gesture
    self.settings.pending_sync_gesture = nil
    self:save()
    if not hasOtherGestureActions(g.gestures[gesture_id]) then
        clearSyncActionFromTable(g.gestures)
        g.gestures[gesture_id] = { [SYNC_ACTION] = true }
        settings_data:saveSetting(cur_scope, g.gestures)
        g.updated = true
        if settings_data.flush then settings_data:flush() end
    end
end

function TangThu:syncGestureMenu()
    local items = {
        {
            text = "Off",
            radio = true,
            keep_menu_open = true,
            checked_func = function() return self:currentSyncGesture() == nil end,
            callback = function(touchmenu) self:setSyncGesture(nil, touchmenu) end,
            separator = true,
        },
    }
    for i, it in ipairs(SYNC_GESTURES) do
        local id, label = it[1], it[2]
        items[#items + 1] = {
            text = label,
            radio = true,
            keep_menu_open = true,
            checked_func = function() return self:currentSyncGesture() == id end,
            callback = function(touchmenu) self:setSyncGesture(id, touchmenu) end,
            separator = i == 4 or i == #SYNC_GESTURES,
        }
    end
    local cur = self:currentSyncGesture()
    if cur and not syncGestureLabel(cur) then
        items[#items + 1] = {
            text = "Custom in Gesture manager",
            radio = true,
            checked_func = function()
                local g = self:currentSyncGesture()
                return g ~= nil and not syncGestureLabel(g)
            end,
            enabled_func = function() return false end,
            separator = true,
        }
    end
    items[#items + 1] = {
        text = "Tip: assign any other gesture in Gesture manager (KeepaPage: sync now)",
        enabled_func = function() return false end,
    }
    return items
end

-- ---- menu ------------------------------------------------------------------------

function TangThu:addToMainMenu(menu_items)
    menu_items.tangthu_sync = {
        text = "Sync KeepaPage",
        sorting_hint = "tools",
        _tangthu_pin = 1,
        callback = function()
            if not self:signedIn() then
                self:signInDialog()
                return
            end
            self:onTangThuSync()
        end,
    }
    menu_items.tangthu = {
        text = "KeepaPage",
        sorting_hint = "tools",
        _tangthu_pin = 2,
        separator = true,
        sub_item_table_func = function() return self:menu() end,
    }
    if self:isTouchDevice() then
        menu_items.tangthu_sync_gesture = {
            text_func = function() return self:syncGestureMenuTitle("KeepaPage sync gesture") end,
            sorting_hint = "taps_and_gestures",
            sub_item_table_func = function() return self:syncGestureMenu() end,
        }
    end
end

function TangThu:menu()
    local signed = function() return self:signedIn() end
    local reading = function() return self:signedIn() and self.ui.document ~= nil end
    local items = {
        {
            text = "Sync now",
            enabled_func = signed,
            callback = function() self:onTangThuSync() end,
        },
        {
            text = "Fetch latest position and highlights",
            enabled_func = reading,
            callback = function() self:onTangThuPull() end,
        },
        {
            text = "Upload this device's position and highlights",
            enabled_func = reading,
            callback = function() self:onTangThuPush() end,
        },
        {
            text = "Go back to position before sync",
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
            text = "Reading statistics",
            sub_item_table_func = function() return self:statsMenu() end,
            separator = true,
        },
    }
    if self:isTouchDevice() then
        items[#items + 1] = {
            text_func = function() return self:syncGestureMenuTitle("Quick sync gesture") end,
            sub_item_table_func = function() return self:syncGestureMenu() end,
            separator = true,
        }
    end
    for _, item in ipairs{
        {
            text = "Auto-fetch on book open, wake, or Wi-Fi",
            help_text = "Off (default): syncs only when you select \"Sync now\". When enabled, fetches data in the background once Wi-Fi is connected.",
            checked_func = function() return self.settings.auto_pull == true end,
            callback = function()
                self.settings.auto_pull = not self.settings.auto_pull
                self:save()
            end,
        },
        {
            text = "Auto-upload on book close and wake",
            help_text = "Off (default): uploads only when you select \"Sync now\". When enabled, uploads position and highlights in the background when closing a book. A position read before the device slept is sent after it wakes.",
            checked_func = function() return self.settings.auto_push == true end,
            callback = function()
                self.settings.auto_push = not self.settings.auto_push
                self:save()
            end,
        },
        {
            text = "Upload after 10 seconds of inactivity",
            help_text = "Send position and highlight changes in the background only when already connected.",
            checked_func = function() return self.settings.idle_upload == true end,
            callback = function()
                self.settings.idle_upload = not self.settings.idle_upload
                self:scheduleIdleUpload()
                self:save()
            end,
        },
        {
            text = "Sync highlights and notes",
            checked_func = function() return self.settings.sync_highlights ~= false end,
            callback = function()
                self.settings.sync_highlights = self.settings.sync_highlights == false
                self:save()
            end,
        },
        {
            text = "Jump to newer position automatically",
            checked_func = function() return self.settings.silent_jump end,
            callback = function()
                self.settings.silent_jump = not self.settings.silent_jump
                self:save()
            end,
        },
        {
            text_func = function()
                if not self.ui.kosync then return "Built-in Progress sync: unavailable" end
                if self.ui.kosync._tangthu then return "Built-in Progress sync: handled by KeepaPage" end
                if self:replacesKOSync() then return "Built-in Progress sync: will be handled by KeepaPage when a book opens" end
                return "Built-in Progress sync: using another server, kept active"
            end,
            enabled_func = function() return false end,
            separator = true,
        },
        {
            text_func = function()
                if self:signedIn() then
                    return T("Account: %1 @ %2", self.settings.username, hostOf(self.settings.site))
                end
                return "Sign in to KeepaPage…"
            end,
            keep_menu_open = true,
            callback = function(touchmenu) self:signInDialog(touchmenu) end,
        },
        {
            text = "Use account from OPDS catalog",
            keep_menu_open = true,
            callback = function(touchmenu)
                NetworkMgr:runWhenConnected(function()
                    self:signInFromOPDS(false, function()
                        if not self.closed then touchmenu:updateItems() end
                    end)
                end)
            end,
        },
        {
            text = "Sign out",
            enabled_func = signed,
            keep_menu_open = true,
            callback = function(touchmenu)
                UIManager:show(ConfirmBox:new{
                    text = "Sign out of KeepaPage on this device?",
                    ok_text = "Sign out",
                    ok_callback = function()
                        self:signOut()
                        touchmenu:updateItems()
                    end,
                })
            end,
        },
    } do
        items[#items + 1] = item
    end
    return items
end

return TangThu
