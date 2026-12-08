-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Highlights and notes made in feed articles, sent to one Are.na channel.
-- Every highlight is first saved in a queue on the Kobo; the queue is sent
-- when the Kobo is online (after a highlight, or on Refresh), so nothing is
-- lost while offline. Off until the reader adds a channel and an access token.
local Files = require("woodland_journal/files")
local Net = require("woodland_journal/net")
local M = {}

M.API = "https://api.are.na/v3/blocks"
-- Limits: one highlight's text and note, the queue, and sent entries kept
-- (so an edited note can update its block).
M.TEXT_MAX_BYTES, M.QUEUE_MAX, M.SENT_KEPT = 8000, 20000, 500

function M.directory()
    return require("datastorage"):getSettingsDir() .. "/simpleui/woodland-arena"
end

-- Settings ----------------------------------------------------------------

-- A channel as typed: its address (https://www.are.na/name/channel-slug),
-- its slug or its number.
function M.parseChannel(text)
    local s = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("[?#].*$", ""):gsub("/+$", "")
    s = s:match("are%.na/[^/]+/([^/]+)$") or s:match("are%.na/channels?/([^/]+)$") or s
    if s:match("^[%w%-_]+$") and #s <= 120 then return s end
end

function M.parseToken(text)
    local s = tostring(text or ""):gsub("%s+", "")
    if s:match("^[%w%-_%.~+/=]+$") and #s >= 8 and #s <= 300 then return s end
end

-- What is saved: { channel (where notes from feed articles go), readings
-- (the channel read as a reading queue), token }; any may be nil.
function M.settings()
    local data = Files.readJson(M.directory() .. "/arena.json") or {}
    return { channel=M.parseChannel(data.channel), readings=M.parseChannel(data.readings),
        token=M.parseToken(data.token) }
end

-- The settings once Are.na is usable: a token and at least one channel.
function M.config()
    local s = M.settings()
    if s.token and (s.channel or s.readings) then return s end
    return nil, { channel=s.channel, readings=s.readings, has_token=s.token ~= nil }
end

function M.saveSettings(s)
    Files.makeDir(M.directory())
    return Files.writeJson(M.directory() .. "/arena.json", { channel=M.parseChannel(s.channel),
        readings=M.parseChannel(s.readings), token=M.parseToken(s.token) })
end

function M.saveConfig(channel, token)
    return M.saveSettings{ channel=channel, token=token, readings=M.settings().readings }
end

-- The queue ---------------------------------------------------------------

-- { items = { { key, article, title, url, feed, text, note, chapter,
-- datetime, sig, sent_sig, block_id, block, comment_id }, … } }. An item is
-- waiting while its sig (text and note) differs from sent_sig. With block
-- (the Are.na block of a reading) it is sent as a comment on that block and
-- comment_id is the comment; otherwise it becomes a text block (block_id) in
-- the notes channel.
function M.queue()
    local data = Files.readJson(M.directory() .. "/queue.json")
    if type(data) ~= "table" or type(data.items) ~= "table" then return { items={} } end
    local items = {}
    for _, e in ipairs(data.items) do
        if type(e) == "table" and type(e.key) == "string" and type(e.text) == "string" then items[#items+1] = e end
    end
    data.items = items
    return data
end

function M.saveQueue(queue)
    Files.makeDir(M.directory())
    return Files.writeJson(M.directory() .. "/queue.json", queue)
end

-- Waiting: not yet sent as it is now, and not refused by Are.na as it is now.
local function isWaiting(e) return e.sig ~= e.sent_sig and e.sig ~= e.failed_sig end

function M.waiting(queue)
    local out = {}
    for _, e in ipairs((queue or M.queue()).items) do
        if isWaiting(e) then out[#out+1] = e end
    end
    return out
end

local function cut(s, limit)
    s = tostring(s or "")
    if #s <= limit then return s end
    return (s:sub(1, limit):gsub("[\192-\255][\128-\191]*$", "")) .. "…"
end

-- Brings a queue in line with an article's highlights (KOReader's
-- annotation list): new highlights are added, changed text or notes make a
-- sent one wait again, and unsent ones whose highlight is gone are dropped.
-- article: { id, title, url, feed, block }. Returns true when the queue changed.
function M.capture(queue, article, annotations)
    local by_key, present, changed = {}, {}, false
    for _, e in ipairs(queue.items) do by_key[e.key] = e end
    for _, a in ipairs(annotations or {}) do
        -- Highlights have a drawer; plain bookmarks do not.
        if type(a) == "table" and a.drawer and type(a.text) == "string" and a.text ~= ""
                and type(a.datetime) == "string" then
            local key = article.id .. "|" .. a.datetime
            local note = type(a.note) == "string" and a.note ~= "" and cut(a.note, M.TEXT_MAX_BYTES) or nil
            local body = cut(a.text, M.TEXT_MAX_BYTES)
            -- A short fingerprint of the passage and note, so that sent
            -- entries can be kept small for as long as the highlight exists.
            local sig = require("woodland_journal/feeds").key(body .. "\n\n--\n\n" .. (note or ""))
            present[key] = true
            local e = by_key[key]
            if not e and #queue.items < M.QUEUE_MAX then
                e = { key=key, article=article.id, datetime=a.datetime }
                queue.items[#queue.items+1] = e
                by_key[key] = e
            end
            if e and e.sig ~= sig then
                e.title, e.url, e.feed, e.block = article.title, article.url, article.feed, article.block
                e.text, e.note, e.sig = body, note, sig
                e.chapter = type(a.chapter) == "string" and a.chapter ~= "" and cut(a.chapter, 200) or nil
                changed = true
            end
            if e and e.gone then e.gone = nil; changed = true end
        end
    end
    -- With no highlights at all the article's record may simply be gone
    -- (KOReader's own file for it was reset): unsent notes are kept then.
    local any = next(present) ~= nil
    for i = #queue.items, 1, -1 do
        local e = queue.items[i]
        if e.article == article.id and not present[e.key] then
            if not e.block_id and not e.comment_id and not any then
                -- kept
            elseif not e.block_id and not e.comment_id then
                table.remove(queue.items, i)
                changed = true
            elseif not e.gone then
                -- Already on Are.na: kept, so it is never sent again, but no
                -- longer counted as one of the article's highlights.
                e.gone = true
                changed = true
            end
        end
    end
    return changed
end

-- Blocks ------------------------------------------------------------------

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- "2026-12-07 23:40:12" -> "7 Dec 2026, 23:40"
function M.when(datetime)
    local y, m, d, hh, mm = tostring(datetime):match("^(%d%d%d%d)%-(%d%d)%-(%d%d) (%d%d):(%d%d)")
    if not (y and MONTHS[tonumber(m)]) then return nil end
    return tonumber(d) .. " " .. MONTHS[tonumber(m)] .. " " .. y .. ", " .. hh .. ":" .. mm
end

local function mdText(s)
    return (tostring(s):gsub("([%[%]])", "\\%1"))
end

-- Quoted text and notes as they go to Are.na: "@" is followed by a
-- zero-width space so nobody is mentioned, and "![" cannot start an image.
local function plainText(s)
    return (tostring(s):gsub("@", "@\226\128\139"):gsub("!%[", "!\\["))
end

-- The Are.na text block for a queued highlight: the passage as a quotation,
-- the reader's note, then the article (linked), the feed and when it was
-- highlighted.
function M.block(e)
    local quote = {}
    for line in (plainText(e.text):gsub("\r", "") .. "\n"):gmatch("(.-)\n") do quote[#quote+1] = "> " .. line end
    local parts = { table.concat(quote, "\n") }
    if e.note then parts[#parts+1] = plainText(e.note) end
    local title = e.title and e.title ~= "" and e.title or "Untitled"
    local source = e.url and ("[" .. mdText(title) .. "](" .. e.url .. ")") or mdText(title)
    local facts = {}
    if e.feed and e.feed ~= "" then facts[#facts+1] = e.feed end
    if e.chapter and e.chapter ~= title then facts[#facts+1] = e.chapter end
    local when = M.when(e.datetime)
    if when then facts[#facts+1] = "highlighted " .. when end
    parts[#parts+1] = "— " .. source .. (#facts > 0 and "  \n" .. table.concat(facts, " · ") or "")
    return { title=cut(title, 200), value=table.concat(parts, "\n\n") }
end

-- The comment for a highlight in a reading, attached to its own block: the
-- passage, the reader's note and when it was highlighted. "@" is followed by
-- a zero-width space so that quoted text never mentions an Are.na user.
function M.comment(e)
    local quote = {}
    for line in (plainText(e.text):gsub("\r", "") .. "\n"):gmatch("(.-)\n") do quote[#quote+1] = "> " .. line end
    local parts = { table.concat(quote, "\n") }
    if e.note then parts[#parts+1] = plainText(e.note) end
    local when = M.when(e.datetime)
    parts[#parts+1] = "— highlighted on Kobo" .. (when and (", " .. when) or "")
    return table.concat(parts, "\n\n")
end

local function allowed(url)
    return url == M.API or url:match("^https://api%.are%.na/v3/blocks/%d+$") ~= nil
        or url:match("^https://api%.are%.na/v3/blocks/%d+/comments$") ~= nil
        or url:match("^https://api%.are%.na/v3/comments/%d+$") ~= nil
end

local function reason(code, body)
    local ok, data = pcall(require("dkjson").decode, body or "")
    local said = ok and type(data) == "table" and (data.error or data.message or (type(data.details) == "table" and data.details.message))
    said = type(said) == "string" and (": " .. said:gsub("[%c]", " "):sub(1, 120)) or ""
    if code == 401 then return "Are.na did not accept the access token" .. said end
    if code == 403 then return "The access token may not add to this channel" .. said end
    if code == 404 then return "Are.na has no such channel" .. said end
    if code == 429 then return "Are.na asked to slow down; the rest will go next time" end
    return "Are.na answered " .. tostring(code) .. said
end

-- Sends waiting items, oldest first. Runs in a worker and changes nothing on
-- the Kobo: it returns { done = { [key] = { block_id, sig } }, error }, and
-- M.apply records the result. It stops at the first failure, so the queue
-- keeps its order and nothing is sent twice.
-- on_item(key, outcome), when given, is called after each item, so the
-- caller can record progress even if the worker is stopped part-way.
function M.push(config, items, on_item)
    local json = require("dkjson")
    local result = { done={}, failed={}, sent=0 }
    local function record(key, outcome)
        if outcome.failed then result.failed[key] = outcome else result.done[key] = outcome end
        if on_item then pcall(on_item, key, outcome) end
    end
    local headers = { ["Authorization"]="Bearer " .. config.token, ["Content-Type"]="application/json",
        ["Accept"]="application/json" }
    for _, e in ipairs(items) do
        local block = M.block(e)
        local url, method, payload = M.API, "POST", nil
        local reading = tostring(e.block or ""):match("^%d+$")
        if reading then
            -- Comments cannot be edited: an edited note replaces its comment.
            if e.comment_id then
                pcall(Net.request, { url="https://api.are.na/v3/comments/" .. tostring(e.comment_id), method="DELETE",
                    allowed=allowed, maxbytes=1024 * 1024, headers=headers })
            end
            url, payload = M.API .. "/" .. reading .. "/comments", { body=M.comment(e) }
        elseif not config.channel then
            -- No notes channel is set: notes from feed articles keep waiting.
            url = nil
        elseif e.block_id then
            url, method = M.API .. "/" .. tostring(e.block_id), "PUT"
            payload = { content=block.value, title=block.title }
        else
            payload = { value=block.value, title=block.title,
                channel_ids={ tonumber(config.channel) or config.channel },
                original_source_url=e.url, original_source_title=e.url and block.title or nil }
        end
        if not url then goto continue end
        local ok, code, body = pcall(Net.request, { url=url, method=method, allowed=allowed, maxbytes=1024 * 1024,
            headers=headers, body=json.encode(payload) })
        if not ok then
            result.error = (tostring(code):gsub("^.-:%d+: ", ""):gsub("[%c]", " ")):sub(1, 160)
            break
        end
        if code == 200 or code == 201 then
            local decoded_ok, data = pcall(json.decode, body)
            -- Kept as digits, never as a floating-point number.
            local id = decoded_ok and type(data) == "table" and tonumber(data.id) or tonumber(e.block_id)
            id = id and id > 0 and id < 2^53 and string.format("%.0f", id) or nil
            if not id then result.error = "Are.na's answer could not be read"; break end
            record(e.key, reading and { comment_id=id, sig=e.sig } or { block_id=id, sig=e.sig })
            result.sent = result.sent + 1
        elseif code == 404 and reading then
            -- The article was taken out of Are.na: nothing to attach the note to.
            record(e.key, { comment_id=e.comment_id or 0, sig=e.sig })
        elseif code == 404 and e.block_id then
            -- The block was deleted on Are.na: leave it deleted.
            record(e.key, { block_id=e.block_id, sig=e.sig })
        elseif code == 400 or code == 413 or code == 422 then
            -- Are.na will not take this one as it is: set it aside (an edit
            -- makes it wait again) so the notes after it are still sent.
            record(e.key, { failed=reason(code, body), sig=e.sig })
        else
            result.error = reason(code, body)
            break
        end
        ::continue::
    end
    return result
end

-- Records a push in the saved queue. An item edited while it was being sent
-- keeps waiting. Returns the number still waiting.
function M.apply(result)
    local queue = M.queue()
    local sent = 0
    for _, e in ipairs(queue.items) do
        local done = type(result) == "table" and type(result.done) == "table" and result.done[e.key]
        if done then
            e.block_id, e.comment_id = done.block_id or e.block_id, done.comment_id or e.comment_id
            e.sent_sig, e.failed_sig, e.why = done.sig, nil, nil
        end
        local failed = type(result) == "table" and type(result.failed) == "table" and result.failed[e.key]
        if failed then e.failed_sig, e.why = failed.sig, failed.failed end
        if e.sig == e.sent_sig then sent = sent + 1 end
    end
    -- Older sent entries are kept without their text: each still says "this
    -- highlight is on Are.na", so it is never sent a second time, and an
    -- edit to it fills the text in again.
    local extra = sent - M.SENT_KEPT
    for _, e in ipairs(queue.items) do
        if extra <= 0 then break end
        if e.sig == e.sent_sig then
            extra = extra - 1
            e.text, e.note, e.title, e.url, e.chapter, e.feed = "", nil, nil, nil, nil, nil
        end
    end
    M.saveQueue(queue)
    return #M.waiting(queue)
end

return M
