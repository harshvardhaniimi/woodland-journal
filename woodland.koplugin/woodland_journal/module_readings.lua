-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The Readings page's behaviour: builds the list from the saved queue, opens
-- articles in KOReader's reader, and runs Refresh (send waiting notes, list
-- the Are.na channel, fetch new articles). Used by module_feeds.lua when a
-- readings channel is set.
local Arena = require("woodland_journal/arena")
local Feeds = require("woodland_journal/feeds")
local Readings = require("woodland_journal/readings")
local Scene = require("woodland_journal/readings_scene")
local Sync = require("woodland_journal/sync")
local M = {}

-- The tab shown and the page of its list; kept while KOReader runs, so
-- returning from an article restores both.
local filter, page = "all", 1

local function statusLine(index)
    local parts = { "Are.na" }
    local waiting = #Arena.waiting()
    if waiting > 0 then parts[#parts+1] = waiting == 1 and "1 note waiting" or (waiting .. " notes waiting") end
    if index.updated then
        parts[#parts+1] = (os.date("Refreshed %d %b, %H:%M", index.updated):gsub(" 0", " "))
    else
        parts[#parts+1] = "Not refreshed yet"
    end
    if Sync.last_error and waiting > 0 then parts[#parts+1] = "last send failed" end
    return table.concat(parts, " · ")
end

function M.heightFor(aspect) return Scene.heightFor(aspect) end
M.width = Scene.width

function M.build(width, ctx, max_height)
    local UIManager = require("ui/uimanager")
    local Info = require("ui/widget/infomessage")
    local settings = Arena.settings()
    local index = Readings.index()
    -- Highlights made in each reading, from the queue.
    local highlights = {}
    for _, e in ipairs(Arena.queue().items) do
        if e.block and not e.gone then highlights[tostring(e.block)] = (highlights[tostring(e.block)] or 0) + 1 end
    end
    local counts, shown, total = { unread=0, started=0, finished=0 }, {}, 0
    for _, a in ipairs(index.articles) do
        if not a.hidden then
            total = total + 1
            local state = Scene.state(a)
            counts[state] = counts[state] + 1
            if filter == "all" or filter == state then
                -- A view of the saved entry with what only this page needs.
                -- The day it was saved, by this Kobo's clock.
                local day = tonumber(a.saved) and (os.date("%d %b %Y", tonumber(a.saved)):gsub("^0", "")) or nil
                shown[#shown+1] = setmetatable({ day=day, highlights=highlights[a.id] }, { __index=a })
            end
        end
    end
    local scene, p, pages = Scene.build({ articles=shown, total=total, filter=filter, counts=counts,
        status=statusLine(index), configured=settings.readings ~= nil and settings.token ~= nil },
        page, max_height / math.floor(width))
    page = p
    local screen = ctx._screen_widget
    local function refresh()
        if screen and screen._refreshImmediate then screen:_refreshImmediate(false) end
    end
    local function turn(delta)
        local nextpage = math.max(1, math.min(page + delta, pages))
        if nextpage == page then return false end
        page = nextpage; refresh(); return true
    end

    local function sync(retry_id)
        local config = Arena.config()
        if not (config and config.readings) then
            UIManager:show(Info:new{ text="Enter your readings channel and access token in Tools → Woodland Journal → Are.na." })
            return
        end
        local Trapper = require("ui/trapper")
        require("ui/network/manager"):runWhenOnline(function()
            Trapper:wrap(function()
                local waiting = not Sync.busy() and Arena.waiting() or {}
                -- No background send while this Refresh sends the notes itself.
                local held = not Sync.busy()
                if held then Sync.setBusy(true) end
                local finished, ok, report, pushed = Trapper:dismissableRunInSubprocess(function()
                    -- Notes first.
                    local sent
                    if #waiting > 0 then
                        local pushed_ok, result = pcall(Arena.push, config, waiting, function(key, outcome)
                            -- Saved note by note: a cancelled Refresh never sends one twice.
                            local one = { done={}, failed={} }
                            one[outcome.failed and "failed" or "done"][key] = outcome
                            Arena.apply(one)
                        end)
                        sent = pushed_ok and { sent=result.sent, error=result.error }
                            or { sent=0, error=tostring(result) }
                    end
                    if retry_id then pcall(Readings.retry, retry_id) end
                    local fetched, outcome = pcall(Readings.refresh, config)
                    return fetched, outcome, sent
                end, "Refreshing your readings…\nNew articles are fetched a few at a time.\nTap to cancel; what is saved stays available.")
                if held then Sync.setBusy(false) end
                -- The worker rewrote the list on storage.
                Readings.forget()
                if not finished then refresh(); return end
                local lines = {}
                if ok and type(report) == "table" then
                    lines[#lines+1] = report.listed .. " saved in your channel."
                    if report.fetched > 0 then
                        lines[#lines+1] = (report.fetched == 1 and "1 article" or (report.fetched .. " articles")) .. " fetched."
                    end
                    if report.failed > 0 then
                        lines[#lines+1] = report.failed .. " could not be fetched; they are marked in the list."
                    end
                    if report.left > 0 then
                        lines[#lines+1] = report.left .. " more to fetch: choose Refresh again."
                    end
                else
                    lines[#lines+1] = "Refresh did not finish; articles already saved are kept.\n"
                        .. (tostring(report):gsub("^.-:%d+: ", ""))
                end
                if type(pushed) == "table" then
                    Sync.last_error = pushed.error
                    if (pushed.sent or 0) > 0 then
                        lines[#lines+1] = (pushed.sent == 1 and "1 note" or (pushed.sent .. " notes")) .. " sent to Are.na."
                    end
                    if pushed.error then lines[#lines+1] = "Are.na: " .. pushed.error end
                end
                refresh()
                UIManager:show(Info:new{ text=table.concat(lines, "\n"), timeout=#lines > 2 and 10 or 5 })
            end)
        end)
    end

    -- Whether the article's text is on this Kobo (a saved entry whose file
    -- is there and not empty).
    local function available(a)
        local attr = a.state == "saved" and require("libs/libkoreader-lfs").attributes(Readings.articlePath(a.id))
        return attr and attr.mode == "file" and (attr.size or 0) > 0
    end
    local function open(a)
        if not available(a) then return false end
        pcall(Readings.markOpened, a.id)
        if ctx and ctx.open_fn then ctx.open_fn(Readings.articlePath(a.id)) end
        return true
    end

    local function menu(a)
        local Dialog = require("ui/widget/buttondialog")
        local dialog
        local rows = {}
        local function row(label, fn)
            rows[#rows+1] = {{ text=label, callback=function() UIManager:close(dialog); fn() end }}
        end
        local state = Scene.state(a)
        if available(a) then
            row(state == "started" and "Continue reading" or "Open", function() open(a) end)
        else
            row("Try fetching it again (Wi-Fi)", function() sync(a.id) end)
        end
        if state == "finished" then
            row("Mark as unread", function()
                Readings.update(a.id, { finished=false, opened=false, percent=0 })
                -- KOReader remembers where the article was left: start it
                -- again from the top, keeping its highlights.
                pcall(function()
                    local settings = require("docsettings"):open(Readings.articlePath(a.id))
                    for _, key in ipairs{ "last_xpointer", "last_page", "percent_finished", "last_percent" } do
                        settings:delSetting(key)
                    end
                    local summary = settings:readSetting("summary")
                    if type(summary) == "table" then summary.status = "reading"; settings:saveSetting("summary", summary) end
                    settings:flush()
                end)
                refresh()
            end)
        else
            row("Mark as finished", function() Readings.update(a.id, { finished=true }); refresh() end)
        end
        row("Remove from this Kobo", function()
            UIManager:show(require("ui/widget/confirmbox"):new{
                text="Remove “" .. (a.title or "") .. "” from this Kobo's list?\n\nIt stays in your Are.na channel, and notes waiting to be sent are kept.",
                ok_text="Remove",
                ok_callback=function() Readings.update(a.id, { hidden=true }); refresh() end,
            })
        end)
        row("Close", function() end)
        local facts = { a.site or "" }
        if a.state == "saved" and not available(a) then facts[#facts+1] = "its file is missing from this Kobo" end
        if a.state == "missing" then facts[#facts+1] = "could not be fetched: " .. tostring(a.why or "unknown reason") end
        if a.via == "archive.ph" or a.via == "wayback" then facts[#facts+1] = "from an archived copy (" .. a.via .. ")" end
        if (a.highlights or 0) > 0 then facts[#facts+1] = a.highlights .. " highlighted" end
        local title = tostring(a.title or "")
        if #title > 140 then title = (title:sub(1, 140):gsub("[\192-\255][\128-\191]*$", "")) .. "…" end
        dialog = Dialog:new{ title=title .. "\n" .. table.concat(facts, " · "), buttons=rows }
        UIManager:show(dialog)
    end

    local actions = {
        previous=function() turn(-1) end, next=function() turn(1) end,
        home=function()
            local Layout = require("woodland_journal/layout")
            Layout.showPage(screen, Layout.pageOf("woodland_journal") or 1)
        end,
        filter=function(target)
            if filter ~= target.filter then filter, page = target.filter, 1; refresh() end
        end,
        article=function(target) if not open(target.article) then menu(target.article) end end,
        menu=function(target) menu(target.article) end,
        sync=function() sync() end,
        notes=function()
            UIManager:show(Info:new{ text="Highlights and notes you make in a reading are saved on this Kobo and added "
                .. "as comments to that article in Are.na when the Kobo is online. Offline, they wait and go with the next Refresh." })
        end,
    }
    local widget = require("woodland_journal/widget"):new{ width=math.floor(width), max_height=max_height,
        scene=scene, ctx=ctx, actions=actions }
    widget.onSwipe = function(_, _, gesture)
        if gesture and gesture.direction == "west" then return turn(1) end
        if gesture and gesture.direction == "east" then return turn(-1) end
        return false
    end
    return widget
end

return M
