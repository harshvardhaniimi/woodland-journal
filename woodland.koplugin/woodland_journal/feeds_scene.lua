-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The feeds page in Woodland's visual language: saved articles, newest
-- first, with unread ones marked. Height follows the space SimpleUI offers.
local M = { width=1000, height=1200 }
local MARGIN, RIGHT = 40, 960
local ROW = 124

function M.heightFor(aspect)
    return math.max(1000, math.floor(M.width * (aspect or 1.2)))
end

local function layout(height, has_status)
    local footer = height - 78
    local top = 104 + 68 + (has_status and 66 or 28)
    local rows = math.max(1, math.floor((footer - 18 - top) / ROW))
    -- Rows share the space evenly, so the list ends just above the footer.
    return footer, top, rows, (footer - 18 - top) / rows
end

-- view: { title, articles, updated, has_feeds, status }. Returns the scene,
-- the page shown and the number of pages.
function M.build(view, page, aspect)
    local height = M.heightFor(aspect)
    local scene = { width=M.width, height=height, items={}, targets={}, color_refresh=true }
    local function item(t) scene.items[#scene.items+1] = t; return t end
    local function text(s, x, y, w, size, font, color, align)
        return item{ kind="text", text=s, x=x, y=y, w=w, size=size, font=font or "ui",
            color=color or "ink", align=align or "left" }
    end
    local function button(label, x, y, w, h, action)
        item{ kind="frame", x=x, y=y, w=w, h=h, color="moss", stroke=3, radius=10 }
        text(label, x + 8, y, w - 16, 24, "ui_bold", "ink", "center").box_h = h
        scene.targets[#scene.targets+1] = { x=x, y=y, w=w, h=h, action=action }
    end
    local articles = view.articles or {}
    local footer, top, rows, ROW = layout(height, view.status ~= nil)
    local pages = math.max(1, math.ceil(#articles / rows))
    page = math.max(1, math.min(page, pages))

    local unread = 0
    for _, a in ipairs(articles) do if not a.opened then unread = unread + 1 end end
    text(view.title or "Feeds", MARGIN, 4, RIGHT - MARGIN, 40, "display")
    local count = #articles == 1 and "1 article" or (#articles .. " articles")
    local saved = view.updated and os.date("saved %d %b %Y, %H:%M", view.updated):gsub(" 0", " ") or "not yet refreshed"
    text(count .. (unread > 0 and (", " .. unread .. " unread") or "") .. ", " .. saved,
        MARGIN, 62, RIGHT - MARGIN, 20, "ui", "ink2")
    local bw = (RIGHT - MARGIN - 40) / 3
    button("Feeds", MARGIN, 104, bw, 68, "feeds")
    button("Refresh", MARGIN + bw + 20, 104, bw, 68, "sync")
    button("Woodland home", MARGIN + 2 * (bw + 20), 104, bw, 68, "home")
    if view.status then
        text(view.status, MARGIN, 104 + 68 + 1, RIGHT - MARGIN, 19, "ui_italic", "ink2").box_h = 56
        scene.targets[#scene.targets+1] = { x=MARGIN, y=104 + 68 + 1, w=RIGHT - MARGIN, h=56, action="notes" }
    end

    for i = (page - 1) * rows + 1, math.min(page * rows, #articles) do
        local a = articles[i]
        local y = top + (i - (page - 1) * rows - 1) * ROW
        if not a.opened then item{ kind="rect", x=MARGIN, y=y + 8, w=8, h=ROW - 30, color="moss", radius=4 } end
        local facts = {}
        if a.author ~= "" then facts[#facts+1] = a.author end
        if view.show_feed and a.feed_name then facts[#facts+1] = a.feed_name end
        if a.day then facts[#facts+1] = a.day end
        item{ kind="stack", x=MARGIN + 28, y=y + 2, w=RIGHT - MARGIN - 28, h=ROW - 14, valign="top", blocks={
            { text=a.title, font=a.opened and "ui" or "ui_bold", size=24, max_lines=2 },
            { text=table.concat(facts, " · "), font="ui", size=19, color="ink2", max_lines=1, gap=4 },
        } }
        item{ kind="rect", x=MARGIN, y=y + ROW - 8, w=RIGHT - MARGIN, h=2, color="track" }
        scene.targets[#scene.targets+1] = { x=MARGIN, y=y, w=RIGHT - MARGIN, h=ROW - 8, action="article", article=a }
    end
    if #articles == 0 then
        item{ kind="stack", x=MARGIN + 60, y=top + 110, w=RIGHT - MARGIN - 120, h=260, valign="top", blocks={
            { text=view.has_feeds and "No articles saved yet." or "No feeds yet.", font="display", size=32,
                align="center", max_lines=2 },
            { text=view.has_feeds and "Connect to Wi-Fi and choose Refresh to fetch them."
                or "Choose Feeds, then Add a feed, and enter the address of an RSS or Atom feed, "
                    .. "such as www.lesswrong.com/feed.xml.",
                font="ui", size=22, color="ink2", align="center", max_lines=4, gap=12 },
        } }
    end
    if page > 1 then button("‹ Previous", MARGIN, footer, 260, 72, "previous") end
    text("Page " .. page .. " of " .. pages, MARGIN + 280, footer, RIGHT - MARGIN - 560, 22, "ui", "ink2", "center").box_h = 72
    if page < pages then button("Next ›", RIGHT - 260, footer, 260, 72, "next") end
    return scene, page, pages
end

return M
