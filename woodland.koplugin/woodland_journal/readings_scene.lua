-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The Readings page: the reader's Are.na reading queue as a plain list,
-- newest save first, with tabs for All, Unread, Started and Finished.
-- Height follows the space SimpleUI offers.
local M = { width=1000, height=1200 }
local MARGIN, RIGHT = 40, 960
local ROW_MIN = 136
-- The bottom of the page carries only text: KOReader's corner gestures
-- (a tap in the bottom corners) live there, so every button and row ends
-- above this strip.
local NO_TAP = 124
M.FILTERS = { { id="all", label="All" }, { id="unread", label="Unread" }, { id="started", label="Started" },
    { id="finished", label="Finished" } }

function M.heightFor(aspect)
    return math.max(1000, math.floor(M.width * (aspect or 1.2)))
end

-- "unread", "started" or "finished" for a saved article.
function M.state(a)
    if a.finished then return "finished" end
    if a.opened and (a.percent or 0) > 0 then return "started" end
    return "unread"
end

local function minutes(words)
    if not words or words <= 0 then return nil end
    return math.max(1, math.floor(words / 230 + 0.5)) .. " min"
end

-- view: { articles (already filtered), total, filter, counts, status,
-- configured }. Returns the scene, the page shown and the number of pages.
function M.build(view, page, aspect)
    local height = M.heightFor(aspect)
    local scene = { width=M.width, height=height, items={}, targets={}, color_refresh=true }
    local function item(t) scene.items[#scene.items+1] = t; return t end
    local function text(s, x, y, w, size, font, color, align)
        return item{ kind="text", text=s, x=x, y=y, w=w, size=size, font=font or "ui",
            color=color or "ink", align=align or "left" }
    end
    local function target(x, y, w, h, spec)
        spec.x, spec.y, spec.w, spec.h = x, y, w, h
        scene.targets[#scene.targets+1] = spec
    end
    local function button(label, x, y, w, h, action)
        item{ kind="frame", x=x, y=y, w=w, h=h, color="moss", stroke=3, radius=10 }
        text(label, x + 8, y, w - 16, 24, "ui_bold", "ink", "center").box_h = h
        target(x, y, w, h, { action=action })
    end

    -- Header: title, how many are saved, Refresh.
    text("Readings", MARGIN, 0, 560, 46, "display")
    local saved = (view.total or 0) == 1 and "1 saved" or ((view.total or 0) .. " saved")
    text(saved .. " · Newest first", MARGIN, 62, 600, 20, "ui", "ink2")
    button("Refresh", RIGHT - 240, 12, 240, 68, "sync")

    -- Tabs: one frame, four cells, a bar under the chosen one.
    local tabs_y, tabs_h = 108, 66
    local cell = (RIGHT - MARGIN) / #M.FILTERS
    item{ kind="frame", x=MARGIN, y=tabs_y, w=RIGHT - MARGIN, h=tabs_h, color="moss", stroke=3, radius=10 }
    for i, f in ipairs(M.FILTERS) do
        local x = MARGIN + (i - 1) * cell
        if i > 1 then item{ kind="rect", x=x - 1, y=tabs_y + 3, w=2, h=tabs_h - 6, color="moss" } end
        local chosen = view.filter == f.id
        local count = view.counts and view.counts[f.id]
        text(f.label .. (count and f.id ~= "all" and (" " .. count) or ""), x + 6, tabs_y, cell - 12, 23,
            chosen and "ui_bold" or "ui", "ink", "center").box_h = tabs_h - (chosen and 6 or 0)
        if chosen then item{ kind="rect", x=x + 6, y=tabs_y + tabs_h - 11, w=cell - 12, h=7, color="moss", radius=3 } end
        target(x, tabs_y, cell, tabs_h, { action="filter", filter=f.id })
    end

    -- Rows share the space between the tabs and the status line evenly.
    local footer = height - NO_TAP - 72
    local top = tabs_y + tabs_h + 22
    local rows = math.max(1, math.floor((footer - 14 - top) / ROW_MIN))
    local row_h = (footer - 14 - top) / rows
    local articles = view.articles or {}
    local pages = math.max(1, math.ceil(#articles / rows))
    page = math.max(1, math.min(page, pages))
    for i = (page - 1) * rows + 1, math.min(page * rows, #articles) do
        local a = articles[i]
        local y = top + (i - (page - 1) * rows - 1) * row_h
        local state = M.state(a)
        local facts = { a.site or "" }
        if a.day then facts[#facts+1] = a.day end
        local time = minutes(a.words)
        if time then facts[#facts+1] = time end
        if (a.highlights or 0) > 0 then
            facts[#facts+1] = a.highlights == 1 and "1 highlight" or (a.highlights .. " highlights")
        end
        local blocks = {
            { text=a.title or "", font=state == "finished" and "ui" or "ui_bold", size=27, max_lines=2 },
            { text=table.concat(facts, " · "), font="ui", size=19, color="ink2", max_lines=1, gap=4 },
        }
        -- How the text was obtained, when it was not simply fetched.
        local note, dot
        if a.state == "missing" then note, dot = "Unavailable offline", "rust"
        elseif a.state == "new" then note, dot = "Not fetched yet", "rule"
        elseif a.via == "archive.ph" or a.via == "wayback" then note, dot = "Archived copy", "ochre" end
        local text_w = RIGHT - MARGIN - 250
        item{ kind="stack", x=MARGIN, y=y + 4, w=text_w, h=row_h - 16, valign="top", blocks=blocks }
        -- Reading state at the right; tapping it opens the article's menu.
        local label = state == "finished" and "Finished" or state == "started"
            and (math.min(99, math.max(1, math.floor((a.percent or 0) * 100 + 0.5))) .. "% read") or "Unread"
        local mark_x, mark_y = RIGHT - 216, y + row_h / 2 - (note and 34 or 18)
        if state == "finished" then
            item{ kind="rect", x=mark_x, y=mark_y, w=24, h=24, color="moss", radius=12 }
        else
            item{ kind="frame", x=mark_x, y=mark_y, w=24, h=24, color="moss", stroke=3, radius=12 }
            if state == "started" then item{ kind="rect", x=mark_x + 6, y=mark_y + 6, w=12, h=12, color="moss", radius=6 } end
        end
        text(label, mark_x + 36, mark_y - 16, 180, 21, "ui", "ink").box_h = 56
        if note then
            item{ kind="rect", x=mark_x + 5, y=mark_y + 42, w=14, h=14, color=dot, radius=7 }
            text(note, mark_x + 36, mark_y + 36, 180, 17, "ui_italic", "ink2")
        end
        item{ kind="rect", x=MARGIN, y=y + row_h - 6, w=RIGHT - MARGIN, h=2, color="track" }
        target(MARGIN, y, text_w, row_h - 8, { action="article", hold="menu", article=a })
        target(RIGHT - 236, y, 236, row_h - 8, { action="menu", hold="menu", article=a })
    end
    if #articles == 0 then
        local head, body
        if not view.configured then
            head = "Are.na is not set up yet."
            body = "Enter your readings channel and access token in Tools → Woodland Journal → Are.na."
        elseif (view.total or 0) == 0 then
            head = "Nothing saved here yet."
            body = "Save a link to your Readings channel in Are.na, then choose Refresh on Wi-Fi."
        else
            head = "Nothing under this tab."
            body = "Choose All to see every saved reading."
        end
        item{ kind="stack", x=MARGIN + 60, y=top + 110, w=RIGHT - MARGIN - 120, h=260, valign="top", blocks={
            { text=head, font="display", size=32, align="center", max_lines=2 },
            { text=body, font="ui", size=22, color="ink2", align="center", max_lines=4, gap=12 },
        } }
    end

    -- Paging; the dashboard is one tap away on page one. Below the buttons,
    -- in the strip that takes no taps: where things stand with Are.na.
    if page > 1 then button("‹ Previous", MARGIN, footer, 260, 72, "previous")
    else button("‹ Woodland", MARGIN, footer, 260, 72, "home") end
    text("Page " .. page .. " of " .. pages, MARGIN + 280, footer, RIGHT - MARGIN - 560, 22, "ui", "ink2", "center").box_h = 72
    if page < pages then button("Next ›", RIGHT - 260, footer, 260, 72, "next") end
    if view.status then
        text(view.status, MARGIN, footer + 72 + 26, RIGHT - MARGIN, 19, "ui", "ink2", "center")
    end
    return scene, page, pages
end

return M
