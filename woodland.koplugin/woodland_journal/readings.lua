-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The reader's Are.na "readings" channel as a reading queue. A refresh the
-- reader starts lists the channel, fetches the text of each newly saved link
-- (directly, or from an archived copy when the site refuses) and saves it as
-- an HTML file that KOReader opens like a book.
local Files = require("woodland_journal/files")
local Net = require("woodland_journal/net")
local M = {}

-- Limits: channel pages listed (100 blocks each), new articles fetched in
-- one refresh, the seconds a refresh may spend fetching, one page's size,
-- tries before a link is left alone, and the free space a refresh leaves.
M.MAX_PAGES, M.FETCH_PER_REFRESH, M.FETCH_SECONDS = 10, 20, 300
M.PAGE_MAX_BYTES, M.MAX_TRIES, M.KEEP_FREE_BYTES = 3*1024*1024, 3, 200*1024*1024
M.API = "https://api.are.na/v3/channels/"
-- Sites often refuse clients they do not recognise; article pages are asked
-- for the way a desktop browser would.
M.USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0"

function M.directory()
    return require("datastorage"):getSettingsDir() .. "/simpleui/woodland-readings"
end

function M.articlePath(id)
    return M.directory() .. "/articles/" .. tostring(id) .. ".html"
end

-- Whether a file KOReader has open is a saved reading; returns its Are.na
-- block id.
function M.isArticle(path)
    if type(path) ~= "string" then return nil end
    return path:match("/woodland%-readings/articles/(%d+)%.html$")
end

-- The saved queue --------------------------------------------------------

-- { updated, articles = { { id, title, url, site, saved, state, via, words,
-- author, opened, tries, why }, … } } in the channel's order, newest first.
-- state: "saved" (text on this device), "missing" (could not be fetched) or
-- "new" (not tried yet).
-- Decoding the list takes a moment on a Kobo, so it is kept between page
-- turns and read again only when the file's size or time has changed.
local cached, cached_stamp
local function stamp()
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    local attr = ok and lfs.attributes(M.directory() .. "/index.json")
    return attr and (tostring(attr.size) .. ":" .. tostring(attr.modification)) or nil
end
-- Forget the kept list (after a worker process may have rewritten the file).
function M.forget() cached, cached_stamp = nil, nil end

function M.index()
    local now = stamp()
    if cached and now and now == cached_stamp then return cached end
    local data = Files.readJson(M.directory() .. "/index.json")
    if type(data) ~= "table" or type(data.articles) ~= "table" then return { articles={} } end
    cached, cached_stamp = data, now
    local articles = {}
    for _, a in ipairs(data.articles) do
        if type(a) == "table" and tostring(a.id):match("^%d+$") and #tostring(a.id) <= 18 then
            a.id = tostring(a.id)
            articles[#articles+1] = a
        end
    end
    data.articles = articles
    return data
end

function M.saveIndex(index)
    Files.makeDir(M.directory())
    local saved = Files.writeJson(M.directory() .. "/index.json", index)
    if saved then cached, cached_stamp = index, stamp() else M.forget() end
    return saved
end

function M.find(index, id)
    for _, a in ipairs(index.articles) do
        if a.id == tostring(id) then return a end
    end
end

-- Changes fields of one saved article (opened, percent, finished, hidden).
-- True when something changed and was saved.
function M.update(id, changes)
    local index = M.index()
    local article = M.find(index, id)
    if not article then return false end
    local changed = false
    for key, value in pairs(changes) do
        if article[key] ~= value then article[key] = value; changed = true end
    end
    return changed and M.saveIndex(index)
end

function M.markOpened(id) return M.update(id, { opened=true }) end

-- Lets a refresh try an article that could not be fetched once more now.
function M.retry(id) return M.update(id, { state="new", tries=0, tried_at=0 }) end

-- Reading the channel ------------------------------------------------------

local function oneLine(s, limit)
    s = tostring(s or ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    if #s <= limit then return s end
    return (s:sub(1, limit):gsub("[\192-\255][\128-\191]*$", "")) .. "…"
end

-- "www.theatlantic.com" -> "theatlantic.com"
function M.site(url)
    return (Net.host(url):gsub("^www%.", ""))
end

-- A link as saved: https, without a fragment. Nil when it is not an address
-- this device will fetch.
function M.cleanUrl(url)
    url = tostring(url or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("#.*$", "")
    -- Letters outside ASCII and a few marks are sent percent-encoded.
    url = url:gsub("[\128-\255|%[%]{}^\"<>\\` ]", function(c) return string.format("%%%02X", c:byte()) end)
    url = url:gsub("^[Hh][Tt][Tt][Pp][Ss]?://", "https://")
    if not url:match("^https://[^/]+/") and url:match("^https://[^/?]+$") then url = url .. "/" end
    url = url:gsub("^https://[^/]+", string.lower)
    if Net.wellFormed(url) then return url end
end

local function isoTime(s)
    local Feeds = require("woodland_journal/feeds")
    return Feeds.parseDate(s)
end

-- Turns one page of Are.na's channel contents (decoded JSON) into entries:
-- link blocks with an address, and text blocks with their own words.
function M.entries(page)
    local out = {}
    for _, b in ipairs(type(page) == "table" and type(page.data) == "table" and page.data or {}) do
        local id = type(b) == "table" and tostring(b.id or "")
        if id and id:match("^%d+$") and #id <= 18 then
            local source = type(b.source) == "table" and b.source or {}
            if b.type == "Link" and type(source.url) == "string" then
                local url = M.cleanUrl(source.url)
                out[#out+1] = { id=id, kind="link", url=url, raw_url=oneLine(source.url, 300),
                    title=oneLine((type(b.title) == "string" and b.title:match("%S") and b.title)
                        or (type(source.title) == "string" and source.title:match("%S") and source.title)
                        or (url and M.site(url)) or source.url, 300),
                    site=url and M.site(url) or oneLine(source.url, 60), saved=isoTime(b.created_at) }
            elseif b.type == "Text" and type(b.content) == "table" and type(b.content.html) == "string"
                    and #b.content.html > 0 then
                out[#out+1] = { id=id, kind="text", title=oneLine(b.title or "Note", 300), site="are.na",
                    saved=isoTime(b.created_at), html=b.content.html:sub(1, 600 * 1024) }
            end
        end
    end
    return out
end

-- Joins the saved queue with the channel as it is now: the channel's order
-- wins, saved state is kept, and blocks no longer in the channel are
-- returned as gone.
function M.merge(saved, entries)
    local known, merged, gone, seen = {}, {}, {}, {}
    for _, a in ipairs(saved or {}) do known[a.id] = a end
    for _, e in ipairs(entries) do
        if not seen[e.id] then
            seen[e.id] = true
            -- Everything this Kobo knows about the article is kept (reading
            -- progress, finished, removed, how it was fetched); only what the
            -- channel says about it is taken from the channel.
            local old = known[e.id] or {}
            local entry = {}
            for k, v in pairs(old) do entry[k] = v end
            entry.id, entry.kind, entry.url, entry.raw_url = e.id, e.kind, e.url, e.raw_url
            entry.site, entry.saved, entry.html = e.site, e.saved, e.html
            if old.state ~= "saved" or not old.title then entry.title = e.title end
            entry.state = old.state or "new"
            merged[#merged+1] = entry
        end
    end
    for _, a in ipairs(saved or {}) do
        if not seen[a.id] then gone[#gone+1] = a end
    end
    return merged, gone
end

-- Which entries a refresh should fetch now: new ones first, then earlier
-- failures that have tries left and were not tried in the last day.
function M.toFetch(articles, now, limit)
    local first, retry = {}, {}
    for _, a in ipairs(articles) do
        if a.hidden then
            -- Removed from this Kobo: not fetched.
        elseif a.state == "new" then first[#first+1] = a
        elseif a.state == "missing" and (a.tries or 0) < M.MAX_TRIES
                and (now - (a.tried_at or 0)) > 20 * 3600 then retry[#retry+1] = a end
    end
    local out = {}
    for _, group in ipairs{ first, retry } do
        for _, a in ipairs(group) do
            if #out < limit then out[#out+1] = a end
        end
    end
    return out
end

-- Fetching -----------------------------------------------------------------

local function anyHttps(url) return Net.wellFormed(url) end

local function get(url, agent)
    local code, body = Net.request{ url=url, allowed=anyHttps, maxbytes=M.PAGE_MAX_BYTES, seconds=40,
        headers={ ["User-Agent"]=agent or M.USER_AGENT, ["Accept"]="text/html,application/xhtml+xml,*/*;q=0.8",
            ["Accept-Language"]="en",
            -- Archives answer compressed unless asked not to; nothing here unpacks.
            ["Accept-Encoding"]="identity" } }
    if code ~= 200 then error("the site answered " .. tostring(code)) end
    return body
end

local function urlEncode(s)
    return (s:gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- The Wayback Machine's closest snapshot of url, as the page was (the
-- "id_" form, without the archive's own toolbar). Nil when there is none.
function M.waybackUrl(answer, json)
    local ok, data = pcall(json.decode, answer)
    local snap = ok and type(data) == "table" and type(data.archived_snapshots) == "table"
        and data.archived_snapshots.closest
    if type(snap) ~= "table" or type(snap.url) ~= "string" or tostring(snap.status) ~= "200" then return nil end
    local stamp, original = snap.url:match("^https?://web%.archive%.org/web/(%d+)/(.+)$")
    if not stamp then return nil end
    local url = "https://web.archive.org/web/" .. stamp .. "id_/" .. original
    if Net.wellFormed(url) then return url end
end

-- The text of one link: directly, then from the Wayback Machine, then from
-- archive.ph. Returns the extracted article and how it was obtained,
-- or nil and the reason the direct fetch failed.
function M.fetchArticle(url, extract, json)
    local why
    local function try(address, via)
        local ok, body = pcall(get, address)
        if not ok then return nil, (tostring(body):gsub("^.-:%d+: ", "")) end
        local article, reason = extract(body, url)
        if article then return article, via end
        return nil, reason or "no article text found"
    end
    local article, via = try(url, "direct")
    if article then return article, via end
    why = via
    -- The archives are asked about the address without its query string,
    -- which can hold a private sharing code.
    local plain = url:gsub("%?.*$", "")
    -- The Wayback Machine first: it has an API for this and answers
    -- programs; archive.ph usually asks them to prove they are human.
    local ok, answer = pcall(get, "https://archive.org/wayback/available?url=" .. urlEncode(plain))
    local snapshot = ok and M.waybackUrl(answer, json)
    if snapshot then
        article, via = try(snapshot, "wayback")
        if article then return article, via end
    end
    article, via = try("https://archive.ph/newest/" .. plain, "archive.ph")
    if article then return article, via end
    return nil, why
end

local function short(err)
    return (tostring(err):gsub("^.-:%d+: ", ""):gsub("[%c]", " ")):sub(1, 120)
end

-- Lists the channel and fetches what is new. Runs in a cancellable worker.
-- config: { readings (channel slug), token }. Each article file is written
-- before the index names it as saved, and the index is saved after every
-- article, so a cancelled refresh keeps what it fetched.
-- Returns { listed, new, fetched, failed, left }.
function M.refresh(config)
    local json = require("dkjson")
    local Feeds = require("woodland_journal/feeds")
    local extract = require("woodland_journal/readable").extract
    local lfs = require("libs/libkoreader-lfs")
    local channel = tostring(config.readings)
    assert(channel:match("^[%w%-_]+$"), "No readings channel is set")
    local function allowed(url)
        return url:match("^https://api%.are%.na/v3/channels/[%w%-_]+/contents%?per=100&page=%d+&sort=position_desc$") ~= nil
    end
    local entries, truncated = {}, false
    for page = 1, M.MAX_PAGES do
        local code, body = Net.request{ url=M.API .. channel .. "/contents?per=100&page=" .. page .. "&sort=position_desc",
            allowed=allowed, maxbytes=4 * 1024 * 1024,
            headers={ ["Authorization"]="Bearer " .. config.token, ["Accept"]="application/json" } }
        if code == 401 then error("Are.na did not accept the access token") end
        if code == 403 or code == 404 then error("Are.na has no channel “" .. channel .. "” that this token can read") end
        assert(code == 200, "Are.na answered " .. tostring(code))
        local ok, data = pcall(json.decode, body)
        assert(ok and type(data) == "table", "Are.na's answer could not be read")
        for _, e in ipairs(M.entries(data)) do entries[#entries+1] = e end
        local meta = type(data.meta) == "table" and data.meta or {}
        if not meta.has_more_pages then break end
        -- A channel longer than this refresh lists: what was not listed is
        -- kept as it is, not treated as removed.
        if page == M.MAX_PAGES then truncated = true end
    end
    local index = M.index()
    local articles, gone = M.merge(index.articles, entries)
    Files.makeDir(M.directory() .. "/articles")
    -- Leftovers of a refresh that was stopped mid-write.
    for _, dir in ipairs{ M.directory(), M.directory() .. "/articles" } do
        for name in lfs.dir(dir) do
            if name:match("%.%d+%.part$") then os.remove(dir .. "/" .. name) end
        end
    end
    for _, a in ipairs(gone) do
        if truncated then
            articles[#articles+1] = a
        elseif not a.opened then
            -- Taken out of the channel: forget it, and its file unless it was read.
            os.remove(M.articlePath(a.id))
        end
    end
    local report = { listed=#articles, new=0, fetched=0, failed=0, left=0 }
    for _, a in ipairs(articles) do
        if a.state == "new" then report.new = report.new + 1 end
    end
    local function save()
        local stored = {}
        for i, a in ipairs(articles) do
            stored[i] = {}
            for k, v in pairs(a) do if k ~= "html" then stored[i][k] = v end end
        end
        index.articles, index.updated = stored, os.time()
        assert(M.saveIndex(index), "Could not save the reading list")
    end
    save()
    local started = os.time()
    local queue = M.toFetch(articles, started, M.FETCH_PER_REFRESH)
    for _, a in ipairs(queue) do
        if os.time() - started > M.FETCH_SECONDS then break end
        local free = require("util").diskUsage(M.directory()).available
        if free and free < M.KEEP_FREE_BYTES then break end
        -- Marked as tried before it is fetched: a page that stalls or
        -- exhausts the worker is then not the first thing every later
        -- refresh tries again.
        a.tries, a.tried_at = (a.tries or 0) + 1, os.time()
        a.state, a.why = "missing", "the last refresh stopped while fetching it"
        save()
        local article, via
        if a.kind == "text" then
            article, via = { title=a.title, html=a.html, words=select(2, a.html:gsub("%S+", "")) }, "are.na"
        elseif a.url then
            local ok, result, how = pcall(M.fetchArticle, a.url, extract, json)
            if ok then article, via = result, how else via = short(result) end
        else
            via = "this address cannot be fetched"
        end
        local path = M.articlePath(a.id)
        if article and (article.title == nil or article.title == "" or article.title == "Untitled") then
            article.title = a.title
        end
        if article and Files.write(path, Feeds.articleHtml({ title=article.title,
                author=article.author, date=a.saved, url=a.url, html=article.html }, a.site)) then
            a.state, a.via, a.why = "saved", via, nil
            a.words, a.author = article.words, article.author
            if article.title and article.title ~= "" then a.title = oneLine(article.title, 300) end
            report.fetched = report.fetched + 1
        else
            a.state, a.why = "missing", short(via or "could not be saved")
            if lfs.attributes(path, "mode") == "file" then a.state = "saved" end
            report.failed = report.failed + 1
        end
        save()
        -- A page and its parsed tree can take several megabytes: give them
        -- back before the next one, the Kobo has little to spare.
        article = nil
        collectgarbage("collect")
    end
    report.left = #M.toFetch(articles, os.time(), 1000)
    return report
end

return M
