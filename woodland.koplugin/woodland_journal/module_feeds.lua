-- SPDX-License-Identifier: AGPL-3.0-or-later
-- A home-screen page of RSS and Atom feeds, saved for offline reading.
-- Registered only when the reader turns the Feeds page on. Articles open in
-- KOReader's reader; highlights made there go to the Are.na queue.
local Device = require("device")
local Arena = require("woodland_journal/arena")
local Data = require("woodland_journal/data")
local Feeds = require("woodland_journal/feeds")
local Scene = require("woodland_journal/feeds_scene")
local Sync = require("woodland_journal/sync")
local M = { id="woodland_feeds", name="Feeds", enabled_key="woodland_feeds",
    default_on=false, default_enabled=true, has_covers=false, is_book_mod=true, owns_chrome=true,
    needs={} }

-- The feed shown (nil: all feeds) and the page of its list.
local selected, page = nil, 1

local function limit(ctx) return Data.moduleHeight(ctx, M.id) end

-- With an Are.na readings channel set, this page is the Readings queue;
-- otherwise it lists the reader's RSS feeds.
local function readings()
    local ok, settings = pcall(Arena.settings)
    if ok and settings.readings then return require("woodland_journal/module_readings") end
end

function M.getHeight(ctx)
    local UI = Data.resolve("infra/sui_core", "sui_core")
    local width = ctx and ctx.col_w or UI and UI.getInnerW() or Device.screen:getWidth()
    local h = limit(ctx)
    local scene = readings() or Scene
    return math.floor(math.min(h, width * scene.heightFor(h / width) / scene.width) + 0.5)
end

-- One line about Are.na under the buttons; nil while Are.na is not set up
-- and nothing is waiting.
local function arenaStatus()
    local config = Arena.config()
    local waiting = #Arena.waiting()
    if not config and waiting == 0 then return nil end
    local notes = waiting == 1 and "1 note" or (waiting .. " notes")
    if not config then return notes .. " saved on this Kobo. Set up Are.na in Tools → Woodland Journal to send them." end
    if waiting == 0 then return "Are.na: every highlight and note has been sent." end
    return "Are.na: " .. notes .. " waiting; Refresh sends them."
        .. (Sync.last_error and (" Last try: " .. Sync.last_error) or "")
end

function M.build(width, ctx)
    local Readings = readings()
    if Readings then return Readings.build(width, ctx, limit(ctx)) end
    local UIManager = require("ui/uimanager")
    local Info = require("ui/widget/infomessage")
    local feeds = Feeds.list()
    local index = Feeds.index()
    local feed
    for _, f in ipairs(feeds) do if f.id == selected then feed = f end end
    if not feed then selected = nil end
    local articles = Feeds.articles(feeds, index, selected)
    for _, a in ipairs(articles) do a.day = Feeds.day(a.date) end
    local updated = feed and index.feeds[feed.id] and index.feeds[feed.id].updated or (not feed and index.updated) or nil
    local max_height = limit(ctx)
    local scene, p, pages = Scene.build({
        title=feed and feed.name or "Feeds", articles=articles, updated=updated, has_feeds=#feeds > 0,
        show_feed=feed == nil and #feeds > 1, status=arenaStatus(),
    }, page, max_height / math.floor(width))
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

    local function addFeed()
        local InputDialog = require("ui/widget/inputdialog")
        local dialog
        dialog = InputDialog:new{
            title="Add a feed",
            description="The address of an RSS or Atom feed, for example www.lesswrong.com/feed.xml. "
                .. "Woodland fetches it only when you choose Refresh, over https.",
            input="",
            buttons={{
                { text="Cancel", id="close", callback=function() UIManager:close(dialog) end },
                { text="Add", is_enter_default=true, callback=function()
                    local list = Feeds.list()
                    local added, why = Feeds.add(list, dialog:getInputText())
                    if not added then UIManager:show(Info:new{ text=why }); return end
                    UIManager:close(dialog)
                    if not Feeds.saveList(list) then
                        UIManager:show(Info:new{ text="The feed could not be saved." }); return
                    end
                    selected, page = nil, 1
                    refresh()
                    UIManager:show(Info:new{ timeout=4, text="Added. Choose Refresh to fetch its articles." })
                end },
            }},
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
    end

    local function removeFeed()
        local Dialog = require("ui/widget/buttondialog")
        local dialog
        local rows = {}
        for _, f in ipairs(feeds) do
            rows[#rows+1] = {{ text=f.name, callback=function()
                UIManager:close(dialog)
                UIManager:show(require("ui/widget/confirmbox"):new{
                    text="Remove “" .. f.name .. "” from your feeds?\n\nIts saved articles stay on this Kobo but leave this page.",
                    ok_text="Remove",
                    ok_callback=function()
                        local list = Feeds.list()
                        for i = #list, 1, -1 do if list[i].id == f.id then table.remove(list, i) end end
                        Feeds.saveList(list)
                        selected, page = nil, 1
                        refresh()
                    end,
                })
            end }}
        end
        rows[#rows+1] = {{ text="Close", callback=function() UIManager:close(dialog) end }}
        dialog = Dialog:new{ title="Remove a feed", buttons=rows }
        UIManager:show(dialog)
    end

    local actions = {
        previous=function() turn(-1) end, next=function() turn(1) end,
        home=function()
            local Layout = require("woodland_journal/layout")
            Layout.showPage(screen, Layout.pageOf("woodland_journal") or 1)
        end,
        article=function(target)
            local a = target.article
            local path = Feeds.articlePath(a.feed_id, a.key)
            if require("libs/libkoreader-lfs").attributes(path, "mode") ~= "file" then
                UIManager:show(Info:new{ text="This article's file is missing. Choose Refresh to fetch it again." })
                return
            end
            pcall(Feeds.markOpened, a.feed_id, a.key)
            if ctx and ctx.open_fn then ctx.open_fn(path) end
        end,
        notes=function()
            UIManager:show(Info:new{ text="Highlights and notes you make in feed articles are saved on this Kobo "
                .. "and sent to your Are.na channel when it is online.\n\nSet the channel and access token in "
                .. "Tools → Woodland Journal → Are.na." })
        end,
        feeds=function()
            local Dialog = require("ui/widget/buttondialog")
            local dialog
            local rows = {}
            local function row(label, id)
                rows[#rows+1] = {{ text=label, callback=function()
                    selected, page = id, 1
                    UIManager:close(dialog); refresh()
                end }}
            end
            if #feeds > 1 then row("All feeds", nil) end
            for _, f in ipairs(feeds) do
                local entry = index.feeds[f.id]
                row(f.name .. (entry and (" (" .. #entry.articles .. ")") or " (not fetched yet)"), f.id)
            end
            rows[#rows+1] = {{ text="Add a feed…", callback=function() UIManager:close(dialog); addFeed() end }}
            if #feeds > 0 then
                rows[#rows+1] = {{ text="Remove a feed…", callback=function() UIManager:close(dialog); removeFeed() end }}
            end
            rows[#rows+1] = {{ text="Close", callback=function() UIManager:close(dialog) end }}
            dialog = Dialog:new{ title="Your feeds", buttons=rows }
            UIManager:show(dialog)
        end,
        sync=function()
            if #feeds == 0 and #Arena.waiting() == 0 then
                UIManager:show(Info:new{ text="Add a feed first: choose Feeds, then Add a feed." })
                return
            end
            local Trapper = require("ui/trapper")
            require("ui/network/manager"):runWhenOnline(function()
                Trapper:wrap(function()
                    local config = Arena.config()
                    local waiting = config and not Sync.busy() and Arena.waiting() or {}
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
                        local fetched, outcome = pcall(Feeds.refresh)
                        return fetched, outcome, sent
                    end, "Refreshing your feeds…\nTap to cancel; saved articles stay available.")
                    if held then Sync.setBusy(false) end
                    if not finished then refresh(); return end
                    local lines = {}
                    if ok and type(report) == "table" then
                        if report.feeds > 0 then
                            lines[#lines+1] = report.new == 1 and "1 new article." or (report.new .. " new articles.")
                        end
                        for _, failure in ipairs(report.failed or {}) do lines[#lines+1] = "Not fetched: " .. failure end
                    else
                        lines[#lines+1] = "Refresh failed; saved articles are unchanged.\n" .. tostring(report)
                    end
                    if type(pushed) == "table" then
                        Sync.last_error = pushed.error
                        if (pushed.sent or 0) > 0 then
                            lines[#lines+1] = (pushed.sent == 1 and "1 note" or (pushed.sent .. " notes")) .. " sent to Are.na."
                        end
                        if pushed.error then lines[#lines+1] = "Are.na: " .. pushed.error end
                    end
                    page = 1
                    refresh()
                    UIManager:show(Info:new{ text=table.concat(lines, "\n"), timeout=#lines > 1 and 8 or 4 })
                end)
            end)
        end,
    }
    local widget = require("woodland_journal/widget"):new{ width=math.floor(width), max_height=max_height,
        scene=scene, ctx=ctx, actions=actions }
    -- SimpleUI forwards body swipes to book modules. At the first and last
    -- page of the list, let the parent handle the swipe.
    widget.onSwipe = function(_, _, gesture)
        if gesture and gesture.direction == "west" then return turn(1) end
        if gesture and gesture.direction == "east" then return turn(-1) end
        return false
    end
    return widget
end

return M
