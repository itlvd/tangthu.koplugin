-- Durable annotation outbox. Only the explicit delete map can remove data.
local M = {}
local function key(a) return a.pos0 .. "|" .. a.pos1 end

local function same(a, b)
    return a and b and (a.note or "") == (b.note or "") and (a.color or "") == (b.color or "")
        and a.drawer == b.drawer and a.text == b.text
end

local function matches(a, b)
    return a and b and (a.note or "") == b.n and (a.color or "") == b.c
        and (not b.d or a.drawer == b.d)
end

local function index(list)
    local live = {}
    for _, a in ipairs(list) do
        local k = key(a)
        if live[k] or a.pos0 == "" or a.pos1 == "" or type(a.text) ~= "string"
            or not a.text:find("%S") then return end
        live[k] = a
    end
    return live
end

-- Persist only edits, not a second copy of the whole document. A missing
-- annotation module is different from an empty book.
function M.capture(p, doc)
    if not doc or not p:highlightsOn() then return end
    local list = p:highlights()
    if not list then return end
    p.annotations_dirty = false
    local live, ids = index(list), {}
    local base, old = p.highlight_base[doc] or {}, p.outbox[doc]
    for id, b in pairs(base) do
        if ids[b.k] then live = nil; break end
        ids[b.k] = id
    end
    if not live then
        if not p.invalid[doc] then p.invalid[doc] = true; p:save() end
        return
    end
    local dirty = p.invalid[doc]
    p.invalid[doc] = nil
    local edits, deleted = {}, {}
    for k, a in pairs(live) do
        local id = ids[k]
        local b = base[id]
        if not matches(a, b) then
            local prev
            if b then
                prev = {}
                if b.n ~= (a.note or "") then prev.note = b.n end
                if b.c ~= (a.color or "") then prev.color = b.c end
                if b.d and b.d ~= a.drawer then prev.drawer = b.d end
            end
            local sent = old and old.edits[k]
            if not same(a, sent) or sent.id ~= id or sent.version ~= (b and b.v) then
                sent = { id = id, pos0 = a.pos0, pos1 = a.pos1, text = a.text, note = a.note or "",
                    color = a.color or "", drawer = a.drawer, datetime = a.datetime, previous = prev,
                    version = b and b.v }
                dirty = true
            end
            edits[k] = sent
        elseif b and b.blocked then
            b.blocked, dirty = nil, true
        end
    end
    for id, b in pairs(base) do
        if not live[b.k] then
            deleted[id] = b.v or 0
            if not old or old.deleted[id] ~= deleted[id] then dirty = true end
        end
    end
    if old then
        for k in pairs(old.edits) do if not edits[k] then dirty = true end end
        for id in pairs(old.deleted) do if not deleted[id] then dirty = true end end
    end
    if dirty then
        p.outbox[doc] = (next(edits) or next(deleted)) and { edits = edits, deleted = deleted } or nil
        p:save()
    end
    return live
end

-- A book waiting only for a decision must not starve other books.
local function sendable(p, doc)
    local pending = p.outbox[doc]
    if not pending then return false end
    local base = p.highlight_base[doc] or {}
    for _, a in pairs(pending.edits) do
        if not (base[a.id] and base[a.id].blocked) then return true end
    end
    for id in pairs(pending.deleted) do
        if not (base[id] and base[id].blocked) then return true end
    end
    return false
end

-- Queue one bounded page per job so neither the pipe nor the UI holds a
-- complete, multi-megabyte response. Acknowledged entries leave the outbox.
function M.plan(p, doc, push, pull, live, skipped)
    if not p:highlightsOn() or p.highlights_unsupported then return end
    if not live or p.invalid[doc] or skipped[doc] then doc, pull = nil, false end
    if push and not pull and not sendable(p, doc) then
        doc = nil
        for d in pairs(p.outbox) do
            if not p.invalid[d] and not skipped[d] and sendable(p, d) then doc = d; break end
        end
    end
    if not doc then return end
    local pending = push and p.outbox[doc]
    if not pending and not pull then return end
    local req = { document = doc, annotations = {}, delete = {}, pull = pull or false }
    local snap = { doc = doc, sent = {} }
    local size, count = 0, 0
    local base = p.highlight_base[doc] or {}
    if pending then
        for k, a in pairs(pending.edits) do
            local bytes = #a.note + #a.text + #a.pos0 + #a.pos1 + #(a.previous and a.previous.note or "") + 512
            if a.id and base[a.id] and base[a.id].blocked then
                -- Only a read can resolve a pending choice.
            elseif bytes > 512000 or #a.note > 65536 then
                snap.invalid = true
            elseif count >= 192 or size + bytes > 400000 and count > 0 then
                snap.more = true
            else
                req.annotations[#req.annotations + 1], snap.sent[k] = a, a
                size, count = size + bytes, count + 1
            end
        end
        for id, v in pairs(pending.deleted) do
            if count >= 192 then snap.more = true; break end
            if not (base[id] and base[id].blocked) then
                req.delete[id], count = v, count + 1
            end
        end
    end
    if count == 0 and not req.pull and not snap.invalid then return end
    if snap.more then req.pull = false end
    if req.pull then
        req.known = {}
        for id, b in pairs(base) do req.known[id] = b.blocked and 0 or b.v or 0 end
    end
    return req, snap
end

local drawers = { lighten = true, underscore = true, strikeout = true, invert = true }

-- This runs in small UI slices under the same serialization lock as sync.
function M.apply(p, req, snap, body, current, yieldUI)
    if type(body.annotations) ~= "table" or type(body.removed) ~= "table"
            or type(body.conflicts) ~= "table" then return false, "Incomplete highlight response." end
    local doc = snap.doc
    local base, pending = p.highlight_base[doc] or {}, p.outbox[doc]
    local dirty, redraw, conflicts = false, false, {}
    if #body.annotations == 0 and #body.removed == 0 and #body.conflicts == 0 then
        if next(snap.sent) or next(req.delete) or snap.invalid then
            return false, "Unacknowledged edits kept on this device."
        end
        return false
    end
    if not p.highlight_base[doc] then p.highlight_base[doc] = base end
    local live = current() and index(p:highlights() or {}) or nil
    local warning = snap.invalid and "A note is too large. It remains on this device." or nil
    for _, id in ipairs(body.conflicts) do
        conflicts[id] = true
        if base[id] then base[id].blocked, dirty = true, true end
        warning = "Conflicting highlights kept on both devices. Review your edits before syncing again."
    end
    local n = 0
    local function step()
        n = n + 1
        if n % 12 == 0 then
            -- Disregard our own synchronous AnnotationsModified events.
            p.annotations_dirty = false
            yieldUI()
            if not current() then live = nil end
            if live and p.annotations_dirty then
                live = index(p:highlights() or {})
                p.annotations_dirty = false
            end
        end
    end
    for _, id in ipairs(body.removed) do
        local b = base[id]
        if b and not conflicts[id] then
            if pending and pending.deleted[id] and (pending.deleted[id] == req.delete[id]
                    or (req.pull and live and not live[b.k])) then
                pending.deleted[id], base[id], dirty = nil, nil, true
            elseif req.pull and live and matches(live[b.k], b) and not (pending and pending.edits[b.k]) then
                p:removeHighlight(live[b.k])
                base[id], dirty, redraw = nil, true, true
            end
        end
        step()
    end
    for _, r in ipairs(body.annotations) do
        if type(r.id) == "string" and type(r.pos0) == "string" and type(r.pos1) == "string"
            and type(r.version) == "number" and not conflicts[r.id] then
            local b = base[r.id]
            local k = b and b.k or key(r)
            local a, sent = live and live[k], snap.sent[k]
            local changed = pending and (pending.edits[k] or pending.deleted[r.id])
            -- A resolution may already have succeeded before a lost reply.
            if b and b.blocked and a and same(a, r) and pending and same(a, pending.edits[k]) then
                sent = pending.edits[k]
            end
            local ack = sent and (not sent.id or sent.id == r.id)
            local applied
            if req.pull and live then
                if a and ((ack and same(a, sent)) or (not changed and matches(a, b))) then
                    redraw = p:updateHighlight(a, r, drawers[r.drawer] and r.drawer) or redraw
                    applied = a
                elseif not a and not b and not changed and not ack then
                    if p:addHighlight(r) then
                        applied, redraw = r, true
                        live[k] = r
                    else
                        warning = "Some highlights do not match this file."
                    end
                end
            end
            if ack and pending and pending.edits[k] == sent then
                pending.edits[k], dirty = nil, true
            end
            if applied or ack then
                local item = applied or sent
                local exact = (item.note or "") == (r.note or "") and (item.color or "") == (r.color or "")
                    and item.drawer == r.drawer
                base[r.id] = { k = k, n = item.note or "", c = item.color or "", d = item.drawer,
                    s = r.drawer, v = exact and r.version or 0 }
                -- A newer edit was checkpointed while this request was in flight.
                -- Rebase it on the values sent, retaining only edited fields.
                local later = pending and pending.edits[k]
                if ack and later and later ~= sent then
                    local prev = {}
                    for _, field in ipairs{"note", "color", "drawer"} do
                        if later[field] ~= sent[field] then prev[field] = sent[field] end
                    end
                    later.id, later.version, later.previous = r.id, base[r.id].v, prev
                end
                dirty = true
            end
        end
        step()
    end
    if pending and pending == p.outbox[doc] and not next(pending.edits) and not next(pending.deleted) then
        p.outbox[doc] = nil
    end
    if dirty then
        p.highlight_base[doc] = next(base) and base or nil
        p:save()
    end
    if pending and p.outbox[doc] and not snap.more then warning = warning or "Some edits are still waiting to sync." end
    return redraw, warning
end

return M
