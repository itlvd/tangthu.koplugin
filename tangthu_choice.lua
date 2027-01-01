-- Conflicts stay in the account's outbox. A dialog is only a view of one
-- version; callbacks must not apply it to a different document or session.
local UIManager = require("ui/uimanager")
local M = {}

local function short(text)
    text = tostring(text or ""):gsub("%s+", " ")
    if #text <= 120 then return text end
    return text:sub(1, 120):gsub("[\192-\255][\128-\191]*$", "") .. "…"
end

local function choose(p, title, valid, localChoice, remoteChoice, details)
    if p.choice then return end
    local dialog
    local function finish(fn)
        return function()
            if p.choice ~= dialog then return end
            p.choice = nil
            UIManager:close(dialog)
            if fn and valid() then fn() end
        end
    end
    local buttons = {
        { { text = "Keep this device", callback = finish(localChoice) } },
        { { text = "Use other device", callback = finish(remoteChoice) } },
        { { text = "Decide later", callback = finish() } },
    }
    if details then
        table.insert(buttons, 1, { { text = "Read full notes", callback = function()
            if valid() then
                UIManager:show(require("ui/widget/textviewer"):new{ title = "Compare notes", text = details })
            end
        end } })
    end
    dialog = require("ui/widget/buttondialog"):new{
        title = title,
        buttons = buttons,
        dismiss_callback = function() if p.choice == dialog then p.choice = nil end end,
    }
    p.choice = dialog
    UIManager:show(dialog)
end

function M.close(p)
    if p.choice then UIManager:close(p.choice); p.choice = nil end
end

local function place(a, time)
    local label = a.tangthu and a.tangthu.chapter
    if not label or label == "" then
        label = tonumber(a.progress) and ("Page " .. a.progress)
            or string.format("%.1f%%", (a.percentage or 0) * 100)
    end
    return short(a.device) .. " · " .. short(label)
        .. (time and (" · " .. os.date("%Y-%m-%d %H:%M:%S", time)) or "")
end

function M.position(p, job, body, valid)
    local item = job.queued
    local function current()
        return valid() and p.queue[job.digest] == item and p:position() == item.progress
            and p.page_revision == job.page_revision
    end
    if not current() then return end
    choose(p, "Which position should all devices use?\n" .. place(item, item.read_at)
        .. "\n" .. place(body, body.age and os.time() - body.age or body.timestamp), current,
        function()
            item.base_version, item.resolve, item.blocked = body.version, true, nil
            item.read_at = os.time()
            p:save()
            p:sync{ push = true, pull = true, interactive = true }
        end,
        function()
            -- Re-read before discarding an offline position. If another writer
            -- intervened, the next reply will ask about the new version.
            p:sync{ pull = true, interactive = true, accept_position = body.version, accept_item = item }
        end)
end

local function describe(a)
    if not a then return "Deleted" end
    return short(a.color) .. " · " .. short(a.drawer) .. " · "
        .. ((a.note or "") == "" and "No note" or short(a.note))
end

-- Resolve one item at a time. Remote changes to untouched fields are retained.
function M.annotation(p, job, body, valid, capture)
    local doc = job.digest
    local pending, base = p.outbox[doc], p.highlight_base[doc]
    if not pending or not base or not valid() then return end
    local remote = {}
    for _, r in ipairs(body.annotations) do remote[r.id] = r end
    for id, b in pairs(base) do
        local mine, deleted = pending.edits[b.k], pending.deleted[id]
        local row = remote[id]
        local version = row and row.version or (body.removed_versions and body.removed_versions[id])
        if b.blocked and (mine or deleted) and (mine or row) and (not job.accept_note or job.accept_note.id == id)
                and type(version) == "number" and version > 0 then
            local function current()
                if not valid() then return false end
                local live = capture(p, doc)
                local now = p.outbox[doc]
                return live and now and now.edits[b.k] == mine and now.deleted[id] == deleted
                    and p.highlight_base[doc] == base and base[id] == b
            end
            local accept = job.accept_note
            if accept and accept.id == id and accept.version == version and accept.mine == mine
                    and accept.deleted == deleted and current() then
                local live = capture(p, doc)[b.k]
                if row then
                    if live then p:updateHighlight(live, row, row.drawer)
                    elseif not p:addHighlight(row) then return end
                    base[id] = { k = live and b.k or (row.pos0 .. "|" .. row.pos1),
                        n = row.note or "", c = row.color or "", d = row.drawer, v = version }
                else
                    if live then p:removeHighlight(live) end
                    base[id] = nil
                end
                capture(p, doc)
                p:save()
                UIManager:setDirty(p.view and p.view.dialog or p.ui, "ui")
                return "Highlight updated."
            end
            if not current() then return end
            local details
            if #(mine and mine.note or "") > 120 or #(row and row.note or "") > 120 then
                details = "This device\n" .. (mine and (mine.note or "") or "Deleted")
                    .. "\n\nOther device\n" .. (row and (row.note or "") or "Deleted")
            end
            choose(p, "Which highlight should all devices use?\n" .. short((mine or row).text)
                .. "\nThis device: " .. describe(mine) .. "\nOther device: " .. describe(row), current,
                function()
                    b.blocked = nil
                    if mine then
                        mine.resolve_version = version
                        if row then
                            for field in pairs(mine.previous or {}) do mine.previous[field] = row[field] or "" end
                        end
                    else
                        b.v, p.outbox[doc].deleted[id] = version, version
                    end
                    p:save()
                    p:sync{ push = true, pull = true, interactive = true }
                end,
                function()
                    p:sync{ pull = true, interactive = true, accept_note = { id = id, version = version, mine = mine, deleted = deleted } }
                end, details)
            return
        end
    end
end

return M
