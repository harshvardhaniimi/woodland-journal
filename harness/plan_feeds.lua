-- Feeds page on: its list, paging and feed dialog are shown and audited; an
-- article opens in the reader, a highlight with a note is made there and
-- must reach the Are.na queue; the page then reports the waiting note.
-- Needs saved feeds in the sandbox (settings/simpleui/woodland-feeds).
local logger = require("logger")
local function plugin()
    local FM = require("apps/filemanager/filemanager")
    return FM.instance and FM.instance.woodland
end
local function gotoFeeds()
    local w = rawget(_G, "WOODLAND_LAST")
    local screen = w and w.ctx and w.ctx._screen_widget
    local page = require("woodland_journal/layout").pageOf("woodland_feeds")
    logger.info("woodland-check", "feeds page", tostring(page))
    require("woodland_journal/layout").showPage(screen, page)
end
local function queue(label)
    local q = require("woodland_journal/arena").queue()
    logger.info("woodland-check", label, "queued", #q.items)
    for _, e in ipairs(q.items) do
        logger.info("woodland-check", label, e.key, "|", e.title, "|", tostring(e.url), "|", e.feed, "|",
            e.text:sub(1, 60), "|", tostring(e.note))
    end
end
return {
    -- A saved feed turns the page on and places it after the dashboard.
    { lua=function() WOODLAND_LOG_STATE("feeds on") end, wait=0.3 },
    { shot="f00-home", wait=0.3 },
    { lua=function() WOODLAND_AUDIT("dashboard with a Feeds button") end, wait=0.3 },
    { lua=function() WOODLAND_TAP("feeds") end, wait=3 },
    { shot="f01-feeds", wait=0.3 },
    { lua=function() WOODLAND_AUDIT("feeds page 1") end, wait=0.3 },
    { lua=function() WOODLAND_TAP("next") end, wait=2 },
    { shot="f02-feeds-page-2", wait=0.3 },
    { lua=function() WOODLAND_AUDIT("feeds page 2") end, wait=0.3 },
    { lua=function() WOODLAND_TAP("feeds") end, wait=2 },
    { shot="f03-feed-dialog", wait=0.3 },
    { lua=function() WOODLAND_CLOSE_TOP() end, wait=1 },
    { lua=function() WOODLAND_TAP("article") end, wait=8 },
    { shot="f04-article", wait=0.3 },
    { lua=function()
        local ui = require("apps/reader/readerui").instance
        local Geom = require("ui/geometry")
        local h = require("device").screen:getHeight()
        local selection = ui.document:getTextFromPositions(Geom:new{ x=150, y=math.floor(h * 0.55) },
            Geom:new{ x=900, y=math.floor(h * 0.62) })
        logger.info("woodland-check", "selection", selection and selection.text)
        ui.highlight.selected_text = selection
        local index = ui.highlight:saveHighlight(true)
        rawset(_G, "WOODLAND_HIGHLIGHT", index)
    end, wait=3 },
    { lua=function() queue("after highlight") end, wait=0.3 },
    { lua=function()
        local ui = require("apps/reader/readerui").instance
        local item = ui.annotation.annotations[rawget(_G, "WOODLAND_HIGHLIGHT")]
        item.note = "A note typed in the harness."
        ui:handleEvent(require("ui/event"):new("AnnotationsModified", { item }))
    end, wait=3 },
    { shot="f05-highlight", wait=0.3 },
    { lua=function() queue("after note") end, wait=0.3 },
    -- Leave the article as the reader's own menu does (back to the file manager).
    { lua=function() require("apps/reader/readerui").instance:onHome() end, wait=8 },
    { lua=function() queue("after close") end, wait=0.3 },
    { shot="f06-after-close", wait=0.3 },
    { lua=function()
        local w = rawget(_G, "WOODLAND_LAST")
        local on_feeds = false
        for _, t in ipairs(w and w.scene.targets or {}) do if t.action == "article" then on_feeds = true end end
        logger.info("woodland-check", "closing an article returns to the Feeds page:", tostring(on_feeds))
    end, wait=0.3 },
    { lua=gotoFeeds, wait=3 },
    { shot="f07-feeds-with-note", wait=0.3 },
    { lua=function() WOODLAND_AUDIT("feeds page with a note") end, wait=0.3 },
    { lua=function() WOODLAND_TAP("home") end, wait=3 },
    { shot="f08-home", wait=0.3 },
}
