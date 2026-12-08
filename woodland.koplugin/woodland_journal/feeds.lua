-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The reader's RSS and Atom feeds, kept for offline reading. A refresh the
-- reader starts fetches each feed and saves every article as a small HTML
-- file that KOReader opens like a book, so highlights and notes work as usual.
local Files = require("woodland_journal/files")
local Net = require("woodland_journal/net")
local M = {}

-- What one refresh may take in and keep: a feed document, its tags, the
-- articles read from one feed, one article's text, the articles kept for a
-- feed, the number of feeds, and the free space a refresh leaves on the Kobo.
M.FEED_MAX_BYTES, M.FEED_MAX_TAGS, M.FEED_MAX_ITEMS = 4*1024*1024, 200000, 50
M.ARTICLE_MAX_BYTES, M.KEEP_ARTICLES, M.MAX_FEEDS = 600*1024, 100, 30
M.KEEP_FREE_BYTES = 200*1024*1024

function M.directory()
    return require("datastorage"):getSettingsDir() .. "/simpleui/woodland-feeds"
end

-- Feeds -------------------------------------------------------------------

-- A feed address as typed: adds https:// and a path when missing. Nil with
-- a reason when it is not an https address of a plain shape.
function M.normaliseUrl(text)
    local url = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if url == "" then return nil, "No address was given." end
    if url:match("^[Hh][Tt][Tt][Pp]://") then return nil, "Only https:// feeds are supported." end
    if not url:match("^%a[%w+.-]*://") then url = "https://" .. url end
    url = url:gsub("^[Hh][Tt][Tt][Pp][Ss]://", "https://")
    if not url:match("^https://[^/]+/") then url = url .. "/" end
    url = url:gsub("^https://[^/]+", string.lower)
    if not Net.wellFormed(url) then return nil, "That does not look like a feed address." end
    return url
end

local function slug(text)
    local s = tostring(text or ""):lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
    return s:sub(1, 40):gsub("%-+$", "")
end

-- The saved feeds: a list of { id, name, url, named } (named: the reader
-- chose the name, so a refresh does not replace it with the feed's title).
function M.list()
    local data = Files.readJson(M.directory() .. "/feeds.json")
    local feeds = {}
    for _, f in ipairs(type(data) == "table" and type(data.feeds) == "table" and data.feeds or {}) do
        if type(f) == "table" and type(f.id) == "string" and f.id:match("^[%w%-]+$") and #f.id <= 60
                and Net.wellFormed(f.url) and #feeds < M.MAX_FEEDS then
            feeds[#feeds+1] = { id=f.id, url=f.url, named=f.named == true,
                name=(tostring(f.name or f.id):gsub("[%c]", " ")):sub(1, 80) }
        end
    end
    return feeds
end

function M.saveList(feeds)
    Files.makeDir(M.directory())
    return Files.writeJson(M.directory() .. "/feeds.json", { feeds=feeds })
end

-- Adds a feed to a list (not saved). Returns the feed, or nil and a reason.
function M.add(feeds, address, name)
    local url, reason = M.normaliseUrl(address)
    if not url then return nil, reason end
    if #feeds >= M.MAX_FEEDS then return nil, "That is as many feeds as Woodland keeps." end
    for _, f in ipairs(feeds) do
        if f.url == url then return nil, "That feed is already in your list." end
    end
    name = (tostring(name or ""):gsub("[%c%s]+", " "):gsub("^ ", ""):gsub(" $", "")):sub(1, 80)
    local host = Net.host(url):gsub("^www%.", "")
    local base = slug(name ~= "" and name or host)
    if base == "" then base = "feed" end
    local id, n = base, 1
    local function taken(candidate)
        for _, f in ipairs(feeds) do if f.id == candidate then return true end end
    end
    while taken(id) do n = n + 1; id = base .. "-" .. n end
    local feed = { id=id, url=url, name=name ~= "" and name or host, named=name ~= "" }
    feeds[#feeds+1] = feed
    return feed
end

-- A refresh may fetch only from the hosts of the reader's own feeds (with or
-- without "www."), so a redirect cannot lead anywhere else.
function M.allowedUrl(url, feeds)
    if not Net.wellFormed(url) then return false end
    local host = Net.host(url):gsub("^www%.", "")
    for _, f in ipairs(feeds or {}) do
        if Net.host(f.url):gsub("^www%.", "") == host then return true end
    end
    return false
end

-- Parsing -----------------------------------------------------------------

-- Text of an element: a string, or a table holding text parts (and
-- attributes); for a repeated element, the first one.
local function text(v)
    if type(v) == "string" then return v end
    if type(v) ~= "table" then return "" end
    if type(v[1]) == "table" then return text(v[1]) end
    local parts = {}
    for _, part in ipairs(v) do
        if type(part) == "string" then parts[#parts+1] = part end
    end
    return table.concat(parts)
end

local function list(v)
    if type(v) ~= "table" then return {} end
    if v[1] == nil or type(v[1]) ~= "table" then return { v } end
    return v
end

-- Cap text without splitting a UTF-8 character.
local function cut(s, limit)
    if #s <= limit then return s end
    return (s:sub(1, limit):gsub("[\192-\255][\128-\191]*$", ""))
end

local function oneLine(s, limit)
    s = text(s):gsub("<[^>]*>", ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    local shortened = cut(s, limit or 300)
    return shortened ~= s and shortened .. "…" or s
end

local MONTHS = { jan=1, feb=2, mar=3, apr=4, may=5, jun=6, jul=7, aug=8, sep=9, oct=10, nov=11, dec=12 }
local MONTH_NAMES = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- Seconds since 1970 for a UTC date, without the C library's time zone.
local function utc(y, m, d, hh, mm, ss)
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    if not (y and m and d) or m < 1 or m > 12 or d < 1 or d > 31 or y < 1970 or y > 9999 then return nil end
    if m <= 2 then y, m = y - 1, m + 12 end
    local days = 365 * y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400)
        + math.floor((153 * (m - 3) + 2) / 5) + d - 719469
    return days * 86400 + (tonumber(hh) or 0) * 3600 + (tonumber(mm) or 0) * 60 + (tonumber(ss) or 0)
end

-- "Mon, 07 Dec 2026 18:36:06 GMT" (RSS) or "2026-12-07T18:36:06Z" (Atom).
-- The zone is ignored: dates only order the list and show a day.
function M.parseDate(v)
    local s = text(v):sub(1, 64)
    local d, mon, y, hh, mm, ss = s:match("(%d%d?)%s+(%a%a%a)%a*%s+(%d%d%d%d)%s+(%d%d?):(%d%d):?(%d*)")
    if d then return utc(y, MONTHS[mon:lower()], d, hh, mm, ss) end
    y, mon, d, hh, mm, ss = s:match("^%s*(%d%d%d%d)%-(%d%d)%-(%d%d)[Tt ](%d%d):(%d%d):?(%d*)")
    if y then return utc(y, mon, d, hh, mm, ss) end
    y, mon, d = s:match("^%s*(%d%d%d%d)%-(%d%d)%-(%d%d)")
    if y then return utc(y, mon, d) end
    d, mon, y = s:match("(%d%d?)%s+(%a%a%a)%a*%s+(%d%d%d%d)")
    if d then return utc(y, MONTHS[mon:lower()], d) end
end

-- "7 Dec 2026" for a time from parseDate.
function M.day(t)
    if not t then return nil end
    local days = math.floor(t / 86400) + 719468
    local era = math.floor(days / 146097)
    local doe = days - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp < 10 and mp + 3 or mp - 9
    local y = yoe + era * 400 + (m <= 2 and 1 or 0)
    return d .. " " .. MONTH_NAMES[m] .. " " .. y
end

-- A short, stable file name for an article, from its id or address.
function M.key(id)
    local bit = require("bit")
    local a, b = 5381, 52711
    for i = 1, #id do
        local c = id:byte(i)
        a = bit.bxor(bit.tobit(a * 33), c)
        b = bit.tobit(bit.bxor(b, c) * 16777619)
    end
    return bit.tohex(a) .. bit.tohex(b)
end

local function atomLink(v)
    if type(v) ~= "table" then return text(v) end
    local first
    for _, link in ipairs(v._attr and { v } or v) do
        local attr = type(link) == "table" and link._attr
        if attr and type(attr.href) == "string" then
            if attr.rel == nil or attr.rel == "alternate" then return attr.href end
            first = first or attr.href
        end
    end
    return first or ""
end

-- Reads an RSS 2.0 or Atom document. Returns { title, articles }, where an
-- article is { key, title, author, date, url, html } and html is the body as
-- the feed gave it (cleaned later, when the article file is written).
function M.parse(xml)
    assert(type(xml) == "string" and #xml <= M.FEED_MAX_BYTES and not xml:find("<!ENTITY", 1, true),
        "This is not a feed Woodland can read")
    assert(select(2, xml:gsub("<", "")) <= M.FEED_MAX_TAGS, "This feed is too large")
    local h = require("woodland_journal/xml_handler").simpleTreeHandler()
    -- One argument only: a second one would switch attribute parsing off.
    require("woodland_journal/xml").xmlParser(h):parse((xml:gsub("^\239\187\191", "")))
    local root = h.root or {}
    local channel = type(root.rss) == "table" and root.rss.channel
    local atom = type(root.feed) == "table" and root.feed
    assert(type(channel) == "table" or atom, "This address did not return an RSS or Atom feed")
    local source = type(channel) == "table" and channel or atom
    local articles, seen = {}, {}
    for _, it in ipairs(list(type(channel) == "table" and channel.item or atom.entry)) do
        if #articles >= M.FEED_MAX_ITEMS then break end
        local link = channel and text(it.link) or atomLink(it.link)
        link = link:gsub("^%s+", ""):gsub("%s+$", "")
        local id = text(it.guid or it.id)
        if id == "" then id = link end
        local title = oneLine(it.title)
        local body = text(it["content:encoded"])
        if body == "" then body = text(it.content) end
        if body == "" then body = text(it.description or it.summary) end
        if id ~= "" and (title ~= "" or body ~= "") then
            local key = M.key(id)
            if not seen[key] then
                seen[key] = true
                local author = it["dc:creator"] or it.author
                if type(author) == "table" and author.name then author = author.name end
                articles[#articles+1] = {
                    key=key, title=title ~= "" and title or "Untitled", author=oneLine(author, 120),
                    date=M.parseDate(it.pubDate or it.published or it.updated or it["dc:date"]),
                    url=Net.wellFormed(link) and link or nil,
                    html=cut(body, M.ARTICLE_MAX_BYTES),
                }
            end
        end
    end
    return { title=oneLine(source.title, 80), articles=articles }
end

-- Article files -----------------------------------------------------------

-- What may stay in an article: structure and emphasis, nothing else.
local KEPT = {}
for name in ("p br hr h1 h2 h3 h4 h5 h6 ul ol li blockquote pre code em i b strong u s sub sup a table thead tbody tfoot "
        .. "tr td th caption div span figure figcaption dl dt dd small cite q del ins mark abbr"):gmatch("%a%w*") do
    KEPT[name] = true
end
-- Elements dropped together with everything inside them.
local DROPPED = {}
for name in ("script style iframe object svg video audio form noscript head template math select textarea button "
        .. "canvas applet frameset"):gmatch("%a+") do
    DROPPED[name] = true
end

-- The article body for KOReader's renderer: text, links and structure only.
-- One pass over the tags: a tag on the list above is written again without
-- its attributes (a link keeps an http or https address), every other tag is
-- left out, and scripts, styles, frames and forms go with their contents.
-- No images (the Kobo is offline when the article is read, and nothing is
-- fetched while reading). Anything left unclosed drops the rest of the text,
-- so hostile markup can neither slip through nor slow the pass down.
function M.cleanHtml(html)
    html = tostring(html or ""):gsub("%z", "")
    local low = html:lower()
    local out, n, pos, len = {}, 0, 1, #html
    while pos <= len do
        local lt = low:find("<", pos, true)
        if not lt then
            n = n + 1; out[n] = html:sub(pos)
            break
        end
        if lt > pos then n = n + 1; out[n] = html:sub(pos, lt - 1) end
        if low:sub(lt, lt + 3) == "<!--" then
            local stop = low:find("-->", lt + 4, true)
            if not stop then break end
            pos = stop + 3
        else
            local gt = low:find(">", lt + 1, true)
            if not gt then break end
            local closing, name = low:match("^<(/?)(%a%w*)", lt)
            if not name then
                local c = low:sub(lt + 1, lt + 1)
                if c == "!" or c == "?" or c == "/" then
                    pos = gt + 1
                else
                    -- A "<" that is text, not a tag.
                    n = n + 1; out[n] = "&lt;"
                    pos = lt + 1
                end
            elseif DROPPED[name] and closing == "" then
                local stop = low:find("</" .. name, gt + 1, true)
                local last = stop and low:find(">", stop, true)
                if not last then break end
                pos = last + 1
            else
                if KEPT[name] then
                    n = n + 1
                    if closing == "/" then
                        out[n] = (name == "br" or name == "hr") and "" or ("</" .. name .. ">")
                    elseif name == "br" or name == "hr" then
                        out[n] = "<" .. name .. "/>"
                    elseif name == "a" then
                        local raw = html:sub(lt, gt)
                        local href = raw:match('[Hh][Rr][Ee][Ff]%s*=%s*"([^"]*)"') or raw:match("[Hh][Rr][Ee][Ff]%s*=%s*'([^']*)'")
                            or raw:match("[Hh][Rr][Ee][Ff]%s*=%s*([^%s>\"']+)")
                        if href and href:match("^[Hh][Tt][Tt][Pp][Ss]?://[^%s%c]+$") then
                            out[n] = '<a href="' .. href:gsub('"', "&quot;"):gsub("<", "&lt;"):gsub(">", "&gt;") .. '">'
                        else
                            out[n] = "<a>"
                        end
                    else
                        out[n] = "<" .. name .. ">"
                    end
                end
                pos = gt + 1
            end
        end
    end
    return table.concat(out)
end

local function escape(s)
    return (tostring(s or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

-- The whole article file: title, a line saying who wrote it, where and when,
-- the article's address, then the cleaned body.
function M.articleHtml(article, feed_name)
    local body = M.cleanHtml(article.html)
    if not body:find("<%a") then
        -- Plain text: keep its paragraphs.
        body = "<p>" .. escape(body):gsub("\r", ""):gsub("\n%s*\n", "</p><p>"):gsub("\n", "<br/>") .. "</p>"
    end
    local by = {}
    if article.author and article.author ~= "" then by[#by+1] = escape(article.author) end
    if feed_name and feed_name ~= "" then by[#by+1] = escape(feed_name) end
    if article.date then by[#by+1] = M.day(article.date) end
    local parts = {
        '<?xml version="1.0" encoding="UTF-8"?>\n<html><head><meta charset="utf-8"/><title>',
        escape(article.title), "</title></head><body>\n<h1>", escape(article.title), "</h1>\n",
    }
    if #by > 0 then parts[#parts+1] = "<p><i>" .. table.concat(by, " · ") .. "</i></p>\n" end
    if article.url then
        parts[#parts+1] = '<p><small><a href="' .. escape(article.url) .. '">' .. escape(article.url) .. "</a></small></p>\n"
    end
    parts[#parts+1] = "<hr/>\n" .. body .. "\n</body></html>\n"
    return table.concat(parts)
end

function M.articlePath(feed_id, key)
    return M.directory() .. "/articles/" .. feed_id .. "/" .. key .. ".html"
end

-- Whether a file KOReader has open is one of Woodland's saved articles.
-- Returns the feed id and the article key.
function M.isArticle(path)
    if type(path) ~= "string" then return nil end
    return path:match("/woodland%-feeds/articles/([%w%-]+)/(%x+)%.html$")
end

-- The saved index ---------------------------------------------------------

-- { feeds = { [feed id] = { updated, articles = { { key, title, author,
-- date, url, opened }, … } } } }, newest article first.
function M.index()
    local data = Files.readJson(M.directory() .. "/index.json")
    if type(data) ~= "table" or type(data.feeds) ~= "table" then return { feeds={} } end
    for id, entry in pairs(data.feeds) do
        if type(entry) ~= "table" or type(entry.articles) ~= "table" then data.feeds[id] = nil end
    end
    return data
end

function M.saveIndex(index)
    Files.makeDir(M.directory())
    return Files.writeJson(M.directory() .. "/index.json", index)
end

-- Newest first; articles without a date keep the feed's order after dated ones.
local function byDate(a, b)
    if a.date and b.date and a.date ~= b.date then return a.date > b.date end
    if (a.date ~= nil) ~= (b.date ~= nil) then return a.date ~= nil end
    return a.order < b.order
end

-- Joins a feed's saved articles with a fresh parse. Returns the new list
-- (at most KEEP_ARTICLES), the articles that are new, and those dropped.
function M.merge(saved, parsed)
    local known, merged, fresh, dropped = {}, {}, {}, {}
    for _, a in ipairs(saved or {}) do known[a.key] = a end
    local seen = {}
    for _, a in ipairs(parsed) do
        local old = known[a.key]
        local entry = { key=a.key, title=a.title, author=a.author, date=a.date or (old and old.date), url=a.url,
            opened=old and old.opened or nil }
        seen[a.key] = true
        merged[#merged+1] = entry
        if not old then fresh[#fresh+1] = a end
    end
    for _, a in ipairs(saved or {}) do
        if not seen[a.key] then merged[#merged+1] = a end
    end
    for i, a in ipairs(merged) do a.order = i end
    table.sort(merged, byDate)
    for i = #merged, 1, -1 do
        merged[i].order = nil
        if i > M.KEEP_ARTICLES then dropped[#dropped+1] = table.remove(merged, i) end
    end
    return merged, fresh, dropped
end

-- Every saved article of one feed, or of all feeds, newest first; each
-- carries feed_id and feed_name.
function M.articles(feeds, index, feed_id)
    local out = {}
    for _, feed in ipairs(feeds) do
        if not feed_id or feed.id == feed_id then
            local entry = index.feeds[feed.id]
            for _, a in ipairs(entry and entry.articles or {}) do
                if type(a) == "table" and type(a.key) == "string" and a.key:match("^%x+$") then
                    out[#out+1] = { key=a.key, title=tostring(a.title or ""), author=tostring(a.author or ""),
                        date=tonumber(a.date), url=a.url, opened=a.opened == true,
                        feed_id=feed.id, feed_name=feed.name, order=#out + 1 }
                end
            end
        end
    end
    table.sort(out, byDate)
    return out
end

function M.find(index, feed_id, key)
    local entry = index.feeds[feed_id]
    for _, a in ipairs(entry and entry.articles or {}) do
        if a.key == key then return a end
    end
end

function M.markOpened(feed_id, key)
    local index = M.index()
    local article = M.find(index, feed_id, key)
    if article and not article.opened then
        article.opened = true
        M.saveIndex(index)
    end
end

-- Refresh -----------------------------------------------------------------

local function short(err)
    return (tostring(err):gsub("^.-:%d+: ", ""):gsub("[%c]", " ")):sub(1, 160)
end

-- Fetches every feed and saves new articles. Runs in a cancellable worker;
-- each feed's files are written before the index names them, and the index
-- is replaced in one step at the end. Returns { new, failed = { "name: why" } }.
function M.refresh()
    local feeds = M.list()
    local index = M.index()
    local lfs = require("libs/libkoreader-lfs")
    local report = { new=0, failed={}, feeds=#feeds }
    local renamed = false
    for _, feed in ipairs(feeds) do
        local ok, err = pcall(function()
            local code, body = Net.request{ url=feed.url, maxbytes=M.FEED_MAX_BYTES,
                allowed=function(url) return M.allowedUrl(url, feeds) end }
            assert(code == 200, "the feed answered " .. tostring(code))
            local parsed = M.parse(body)
            local saved = index.feeds[feed.id] and index.feeds[feed.id].articles
            local merged, fresh, dropped = M.merge(saved, parsed.articles)
            local dir = M.directory() .. "/articles/" .. feed.id
            Files.makeDir(dir)
            local name = feed.named and feed.name or (parsed.title ~= "" and parsed.title or feed.name)
            local unwritten = {}
            for _, article in ipairs(fresh) do
                local free = require("util").diskUsage(dir).available
                local path = M.articlePath(feed.id, article.key)
                if lfs.attributes(path, "mode") == "file" then
                    -- Saved by an earlier refresh that did not finish.
                elseif (not free or free > M.KEEP_FREE_BYTES) and Files.write(path, M.articleHtml(article, name)) then
                    report.new = report.new + 1
                else
                    unwritten[article.key] = true
                end
            end
            for i = #merged, 1, -1 do
                if unwritten[merged[i].key] then table.remove(merged, i) end
            end
            -- Articles that fell off the end of the list and were never opened.
            for _, article in ipairs(dropped) do
                if not article.opened then os.remove(M.articlePath(feed.id, article.key)) end
            end
            index.feeds[feed.id] = { updated=os.time(), articles=merged }
            if not feed.named and name ~= feed.name then feed.name = name; renamed = true end
        end)
        if not ok then report.failed[#report.failed+1] = feed.name .. ": " .. short(err) end
    end
    index.updated = os.time()
    assert(M.saveIndex(index), "Could not save the article list")
    if renamed then M.saveList(feeds) end
    return report
end

return M
