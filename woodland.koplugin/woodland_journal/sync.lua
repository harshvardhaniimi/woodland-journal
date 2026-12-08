-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Joins KOReader's reader to the Are.na queue: saves the highlights of an
-- open feed article into the queue, and sends the queue from a background
-- worker when the Kobo is already online. It never turns Wi-Fi on.
local Arena = require("woodland_journal/arena")
local Feeds = require("woodland_journal/feeds")
local logger = require("logger")
local M = {}

local running = false
M.last_error = nil

function M.busy() return running end
-- Refresh sends notes itself: while it does, no background send starts.
function M.setBusy(value) running = value == true end

-- Saves the highlights of the article open in this reader. True when the
-- queue changed.
function M.capture(ui)
    local file = ui and ui.document and ui.document.file
    local Readings = require("woodland_journal/readings")
    local reading = Readings.isArticle(file)
    local feed_id, key = Feeds.isArticle(file)
    local annotations = (reading or feed_id) and ui.annotation and ui.annotation.annotations
    if type(annotations) ~= "table" then return false end
    local saved, feed_name
    if reading then
        -- A reading from Are.na: its notes become comments on its block.
        saved = Readings.find(Readings.index(), reading) or {}
        feed_id, key, feed_name = "readings", reading, saved.site or "Readings"
    else
        saved = Feeds.find(Feeds.index(), feed_id, key) or {}
        feed_name = feed_id
        for _, feed in ipairs(Feeds.list()) do
            if feed.id == feed_id then feed_name = feed.name end
        end
    end
    local title = saved.title
    if not title then
        local ok, props = pcall(function() return ui.doc_props end)
        title = ok and type(props) == "table" and (props.display_title or props.title) or "Untitled"
    end
    local queue = Arena.queue()
    if not Arena.capture(queue, { id=feed_id .. "/" .. key, title=title, url=saved.url, feed=feed_name,
            block=reading }, annotations) then
        return false
    end
    if not Arena.saveQueue(queue) then logger.warn("woodland: could not save the Are.na queue") end
    return true
end

-- Turns the worker's lines into the result Arena.apply takes.
function M.collect(output, json)
    local result = { done={}, failed={}, sent=0 }
    for line in tostring(output):gmatch("[^\n]+") do
        local ok, data = pcall(json.decode, line)
        if ok and type(data) == "table" then
            if type(data.key) == "string" and type(data.outcome) == "table" then
                if data.outcome.failed then result.failed[data.key] = data.outcome
                else result.done[data.key] = data.outcome; result.sent = result.sent + 1 end
            elseif data.error ~= nil or data.sent ~= nil then
                result.error = type(data.error) == "string" and data.error or nil
            end
        end
    end
    return result
end

local function online()
    local ok, connected = pcall(function() return require("ui/network/manager"):isConnected() end)
    return ok and connected == true
end

-- Sends waiting notes from a worker process, if Are.na is set up, something
-- is waiting and the Kobo is online. on_done(result, still_waiting) runs
-- afterwards. Returns true when a worker was started.
function M.pushInBackground(on_done)
    if running then return false end
    local config = Arena.config()
    if not config or not online() then return false end
    local items = Arena.waiting()
    if #items == 0 then return false end
    local UIManager = require("ui/uimanager")
    local ffiutil = require("ffi/util")
    local json = require("dkjson")
    -- One line per note as it is sent, then a last line with the outcome, so
    -- that what was sent is known even if the worker has to be stopped.
    local pid, read_fd = ffiutil.runInSubProcess(function(_pid, write_fd)
        local ok, result = pcall(Arena.push, config, items, function(key, outcome)
            ffiutil.writeToFD(write_fd, json.encode({ key=key, outcome=outcome }) .. "\n", false)
        end)
        ffiutil.writeToFD(write_fd, json.encode({ sent=ok and result.sent or 0,
            error=ok and result.error or tostring(result) }) .. "\n", true)
    end, true)
    if not pid then return false end
    running = true
    local started = os.time()
    local function reap(tries)
        if not ffiutil.isSubProcessDone(pid) and tries > 0 then
            UIManager:scheduleIn(1, function() reap(tries - 1) end)
        end
    end
    local function poll()
        local done = ffiutil.isSubProcessDone(pid)
        local ready = read_fd and ffiutil.getNonBlockingReadSize(read_fd) ~= 0
        if done or ready then
            local output = read_fd and ffiutil.readAllFromFD(read_fd) or ""
            running = false
            if not done then reap(30) end
            local result = M.collect(output, json)
            M.last_error = result.error
            local left = Arena.apply(result)
            if on_done then on_done(result, left) end
        elseif os.time() - started > 180 then
            ffiutil.terminateSubProcess(pid)
            -- Record what it had sent before it was stopped.
            local result = M.collect(read_fd and ffiutil.readAllFromFD(read_fd) or "", json)
            pcall(Arena.apply, result)
            M.last_error = "sending took too long"
            running = false
            reap(30)
        else
            UIManager:scheduleIn(1, poll)
        end
    end
    UIManager:scheduleIn(1, poll)
    return true
end

return M
