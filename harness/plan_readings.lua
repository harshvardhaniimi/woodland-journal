-- The Readings page (an Are.na readings channel is set): the list and its
-- tabs are shown and audited, an article's menu opens by tap and by long
-- press, an article opens, a highlight with a note reaches the queue as a
-- comment for that article's block, and closing returns to the list with
-- the reading's progress recorded. Needs a saved queue in the sandbox
-- (settings/simpleui/woodland-readings) and readings set in woodland-arena.
local logger = require("logger")
local function last() return rawget(_G, "WOODLAND_LAST") end
local function has(action)
    for _, t in ipairs(last() and last().scene.targets or {}) do if t.action == action then return true end end
end
local function tapFilter(id)
    local w = last()
    for _, t in ipairs(w.scene.targets) do
        if t.action == "filter" and t.filter == id then
            local Geom = require("ui/geometry")
            local x = math.floor(w.dimen.x + w.inset + (t.x + t.w / 2) * w.factor + 0.5)
            local y = math.floor(w.dimen.y + (t.y + t.h / 2) * w.factor + 0.5)
            require("ui/uimanager"):sendEvent(require("ui/event"):new("Gesture",
                { ges="tap", pos=Geom:new{ x=x, y=y, w=0, h=0 }, time=require("ui/time").now() }))
            return
        end
    end
    logger.warn("woodland-harness: no filter", id)
end
local function hold(action)
    local w = last()
    for _, t in ipairs(w.scene.targets) do
        if t.action == action then
            local Geom = require("ui/geometry")
            local x = math.floor(w.dimen.x + w.inset + (t.x + t.w / 2) * w.factor + 0.5)
            local y = math.floor(w.dimen.y + (t.y + t.h / 2) * w.factor + 0.5)
            require("ui/uimanager"):sendEvent(require("ui/event"):new("Gesture",
                { ges="hold", pos=Geom:new{ x=x, y=y, w=0, h=0 }, time=require("ui/time").now() }))
            return
        end
    end
end
local function topTitle()
    local UIManager = require("ui/uimanager")
    local top = UIManager._window_stack[#UIManager._window_stack]
    return top and top.widget and tostring(top.widget.title or top.widget.name or "")
end
local function rows(label)
    local n = 0
    for _, t in ipairs(last() and last().scene.targets or {}) do if t.action == "article" then n = n + 1 end end
    logger.info("woodland-check", label, "rows", n)
end
return {
    { lua=function() WOODLAND_LOG_STATE("readings on") end, wait=0.3 },
    { shot="r00-home", wait=0.3 },
    { lua=function() WOODLAND_AUDIT("dashboard with a Readings button") end, wait=0.3 },
    { lua=function() WOODLAND_TAP("feeds") end, wait=3 },
    { shot="r01-readings", wait=0.3 },
    { lua=function() WOODLAND_AUDIT("readings, all") end, wait=0.3 },
    { lua=function() tapFilter("started") end, wait=2 },
    { shot="r02-started", wait=0.3 },
    { lua=function() rows("started tab"); WOODLAND_AUDIT("readings, started") end, wait=0.3 },
    { lua=function() tapFilter("finished") end, wait=2 },
    { lua=function() rows("finished tab"); WOODLAND_AUDIT("readings, finished") end, wait=0.3 },
    { lua=function() tapFilter("unread") end, wait=2 },
    { lua=function() rows("unread tab"); WOODLAND_AUDIT("readings, unread") end, wait=0.3 },
    { lua=function() tapFilter("all") end, wait=2 },
    { lua=function() WOODLAND_TAP("next") end, wait=2 },
    { shot="r03-page-2", wait=0.3 },
    { lua=function() WOODLAND_AUDIT("readings, page 2") end, wait=0.3 },
    { lua=function() WOODLAND_TAP("previous") end, wait=2 },
    { lua=function() WOODLAND_TAP("menu") end, wait=2 },
    { shot="r04-article-menu", wait=0.3 },
    { lua=function() logger.info("woodland-check", "menu by tap:", topTitle():sub(1, 40)); WOODLAND_CLOSE_TOP() end, wait=1 },
    { lua=function() hold("article") end, wait=2 },
    { lua=function() logger.info("woodland-check", "menu by long press:", topTitle():sub(1, 40)); WOODLAND_CLOSE_TOP() end, wait=1 },
    { lua=function() WOODLAND_TAP("article") end, wait=8 },
    { shot="r05-article", wait=0.3 },
    { lua=function()
        local ui = require("apps/reader/readerui").instance
        local Geom = require("ui/geometry")
        local h = require("device").screen:getHeight()
        local selection = ui.document:getTextFromPositions(Geom:new{ x=150, y=math.floor(h * 0.55) },
            Geom:new{ x=900, y=math.floor(h * 0.62) })
        ui.highlight.selected_text = selection
        local index = ui.highlight:saveHighlight(true)
        local item = ui.annotation.annotations[index]
        item.note = "A note typed in the harness."
        ui:handleEvent(require("ui/event"):new("AnnotationsModified", { item }))
        ui:handleEvent(require("ui/event"):new("GotoPercent", 50))
    end, wait=4 },
    { lua=function()
        for _, e in ipairs(require("woodland_journal/arena").queue().items) do
            logger.info("woodland-check", "queued for block", tostring(e.block), "|", e.title, "|", e.text:sub(1, 40), "|", tostring(e.note))
            logger.info("woodland-check", "comment text:", (require("woodland_journal/arena").comment(e):gsub("\n", " / ")))
        end
    end, wait=0.3 },
    { lua=function() require("apps/reader/readerui").instance:onHome() end, wait=8 },
    { shot="r06-back-on-list", wait=0.3 },
    { lua=function()
        logger.info("woodland-check", "closing a reading returns to the list:", tostring(has("article") == true))
        local R = require("woodland_journal/readings")
        for _, a in ipairs(R.index().articles) do
            if a.opened and a.percent and a.percent > 0 and not a.finished then
                logger.info("woodland-check", "progress recorded", a.id, string.format("%.2f", a.percent))
            end
        end
        WOODLAND_AUDIT("readings after reading")
    end, wait=0.3 },
    { lua=function() WOODLAND_TAP("home") end, wait=3 },
    { shot="r07-home", wait=0.3 },
}
