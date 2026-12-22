-- Run HTTP in KOReader's subprocess and drain its pipe in bounded chunks.
-- A large reply can fill the pipe before the child exits.
local JSON = require("json")
local UIManager = require("ui/uimanager")
local U = require("ffi/util")

local M = {}
local cancel

-- The reader and library use a single serialized worker. Stop its radio
-- work on suspend. Let the scheduled poll reap it and release the queue.
function M.cancel()
    if cancel then cancel() end
end

function M.run(work, done)
    if not (U.runInSubProcess and U.writeToFD and U.isSubProcessDone
            and U.getNonBlockingReadSize and U.terminateSubProcess) then
        done(nil)
        return
    end
    local ffi = require("ffi")
    require("ffi/posix")
    local C = ffi.C
    local size = 65536
    local buffer = ffi.new("char[?]", size)
    local started, pid, fd = pcall(U.runInSubProcess, function(_, child_fd)
        local ok, result = pcall(work)
        if ok then
            local encoded, data = pcall(JSON.encode, result)
            if encoded then U.writeToFD(child_fd, data, true) end
        end
    end, true)
    if not started or not pid then
        done(nil)
        return
    end
    local chunks, deadline = {}, os.time() + 60
    local exited, cancelled, idle = false, false, 0.25
    cancel = function()
        if cancelled then return end
        exited = exited or U.isSubProcessDone(pid)
        if not exited then U.terminateSubProcess(pid) end
        cancelled = true
    end
    local function reap()
        if not U.isSubProcessDone(pid) then UIManager:scheduleIn(1, reap) end
    end
    local function poll()
        exited = exited or U.isSubProcessDone(pid)
        local available = U.getNonBlockingReadSize(fd)
        if cancelled or not available or os.time() >= deadline then
            cancel = nil
            if not exited and not cancelled then U.terminateSubProcess(pid) end
            C.close(fd)
            if not exited then reap() end
            done(nil)
            return
        end
        if available > 0 then
            local count = tonumber(C.read(fd, buffer, math.min(available, size)))
            if count > 0 then chunks[#chunks + 1] = ffi.string(buffer, count) end
            UIManager:scheduleIn(0.01, poll)
        elseif exited then
            cancel = nil
            C.close(fd)
            local ok, result = pcall(JSON.decode, table.concat(chunks))
            done(ok and type(result) == "table" and result or nil)
        else
            idle = math.min(1, idle * 1.5)
            UIManager:scheduleIn(idle, poll)
        end
    end
    UIManager:scheduleIn(0.25, poll)
end

return M
