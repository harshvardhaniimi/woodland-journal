-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Reader mode for saved links: reads a whole web page (an ordinary site, an
-- archive.ph copy or a Wayback Machine copy) and keeps only the article it
-- carries, as plain HTML for KOReader: paragraphs, headings, lists, quotes,
-- code, simple tables, links and emphasis. Pure Lua with one pass over the
-- tags and limits on size, depth and element count, so that a hostile page
-- cannot make it hang or run out of memory on the Kobo.
local M = {}

-- Limits.
-- MAX_BYTES: a longer page is cut to this many bytes before it is read.
M.MAX_BYTES = 3 * 1024 * 1024
-- MAX_NODES: elements and text pieces kept while reading; a page with more
-- is refused with a reason.
M.MAX_NODES = 200000
-- MAX_DEPTH: elements open at once; tags nested deeper are read as part of
-- the element that holds them.
M.MAX_DEPTH = 200
-- MIN_WORDS: an article with fewer words than this is not an article.
M.MIN_WORDS = 120
-- MAX_OUTPUT_BYTES: the article is cut (between characters) at this size.
M.MAX_OUTPUT_BYTES = 600 * 1024
-- MAX_JSON_BYTES: JSON-LD kept per script while looking for the author.
M.MAX_JSON_BYTES = 64 * 1024
-- MAX_TITLE_BYTES: longest title or author kept.
M.MAX_TITLE_BYTES = 300

local byte, char, sub, find, match, gmatch, gsub, lower =
    string.byte, string.char, string.sub, string.find, string.match, string.gmatch, string.gsub, string.lower
local concat, floor, huge = table.concat, math.floor, math.huge

local function set(words)
    local t = {}
    for w in gmatch(words, "%S+") do t[w] = true end
    return t
end

-- Tags --------------------------------------------------------------------

local VOID = set"area base br col embed hr img input link meta param source track wbr keygen frame basefont isindex image"
-- Skipped up to their closing tag without reading what is inside.
local RAW = set"script style textarea title xmp iframe noembed noframes noscript svg math template plaintext"
-- Elements that start a block; the rest are read as inline.
local BLOCK = set[[address article aside blockquote body center details dialog dd dir div dl dt fieldset
    figcaption figure footer form frameset h1 h2 h3 h4 h5 h6 header hgroup hr html li main menu nav ol p pre
    section summary table tbody td tfoot th thead tr ul caption legend]]
-- A start tag of one of these closes an open <p>.
local CLOSES_P = set[[address article aside blockquote center details dialog dir div dl fieldset figcaption
    figure footer form h1 h2 h3 h4 h5 h6 header hgroup hr main menu nav ol p pre section summary table ul li dd dt]]
local P_SCOPE = set"button table td th caption html marquee object template applet"
local LIST_SCOPE = set"ul ol table td th"
local DL_SCOPE = set"dl table td th"
local CELL_SCOPE = set"tr table"
local ROW_SCOPE = set"table"
-- Paragraph-like elements: never chosen as the whole article on their own.
local PARAGRAPHS = set"p pre blockquote li h1 h2 h3 h4 h5 h6 dd dt figcaption ul ol dl"
local HEADINGS = { h1 = "h2", h2 = "h2", h3 = "h3", h4 = "h4", h5 = "h4", h6 = "h4" }
-- Never read or written.
local DROP = set[[script style textarea title xmp iframe noembed noframes noscript svg math template
    button select option optgroup input img picture video audio canvas object embed map area source track
    datalist output progress meter dialog link meta base head label]]
-- Dropped when they hold little of the page's text.
local WEAK_TAGS = set"nav footer aside header menu"
-- Inline tags written out (as named); other inline tags keep only their text.
local KEEP_INLINE = { em = "em", i = "i", strong = "strong", b = "b", u = "u", s = "s", strike = "s", del = "s",
    sup = "sup", sub = "sub", code = "code", kbd = "code", tt = "code", samp = "code", cite = "cite",
    small = "small", q = "q", mark = "em", dfn = "em", var = "i" }

local CLOSE_PATTERN = {}
for name in pairs(RAW) do
    CLOSE_PATTERN[name] = "</" .. gsub(name, "%a", function(c) return "[" .. c:upper() .. c .. "]" end)
end

-- Class and id patterns (Lua patterns, matched against the lower-cased
-- class and id). COMMENT_WORDS and STRONG_WORDS: dropped (a STRONG one
-- only while it holds less than half the page's prose). WEAK_WORDS:
-- dropped unless a POSITIVE word is there too or the element holds much of
-- the page's prose.
local COMMENT_WORDS = { "comments", "%f[%w]comment%f[%W]", "comment[%-_]", "commentlist", "disqus",
    "%f[%w]respond%f[%W]", "%f[%w]replies%f[%W]" }
local STRONG_WORDS = { "%f[%w]share", "sharing", "social", "related", "recommend", "newsletter", "subscribe",
    "subscription", "signup", "sign%-up", "cookie", "consent", "gdpr", "sidebar", "breadcrumb", "promo", "advert",
    "outbrain", "taboola", "recirc", "popular", "trending", "modal", "popup", "skip%-link", "skiplink",
    "screen%-reader", "sr%-only", "visually%-hidden", "visuallyhidden", "wm%-ipp", "donato", "read%-next",
    "readnext", "more%-stories", "sharedaddy", "%f[%w]likes%f[%W]", "reactions", "embedded%-post", "postembed" }
local WEAK_WORDS = { "nav", "menu", "footer", "header", "masthead", "byline", "author", "%f[%w]meta", "tags",
    "%f[%w]tag%-", "widget", "toolbar", "pagination", "pager", "banner", "skip", "hidden", "dropdown", "caption",
    "credit", "login", "signin", "sign%-in", "%f[%w]ad%f[%W]", "%f[%w]ads%f[%W]", "%-ad%-", "ad%-slot",
    "adslot", "ad%-container", "ad%-wrapper", "%f[%w]ads%-", "dfp", "sponsor", "jump", "button", "%f[%w]btn",
    "icon", "logo", "rating", "%f[%w]toc%f[%W]", "%f[%w]date", "dateline", "timestamp", "profile", "avatar",
    "follow", "%f[%w]print", "tooltip", "overlay", "%f[%w]alert", "notice", "footnote%-back", "top%-question",
    "accordion" }
local POSITIVE_WORDS = { "article", "content", "entry", "main", "post", "story", "body", "text", "prose",
    "markdown", "blog", "essay" }
local WEAK_ROLES = set"navigation banner contentinfo complementary dialog alertdialog menu menubar search toolbar tablist tab"

-- Text --------------------------------------------------------------------

local ENTITIES = {
    amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " ", ensp = " ", emsp = " ", thinsp = " ",
    hellip = "…", mdash = "—", ndash = "–", minus = "−", lsquo = "‘", rsquo = "’", sbquo = "‚", ldquo = "“",
    rdquo = "”", bdquo = "„", laquo = "«", raquo = "»", lsaquo = "‹", rsaquo = "›", bull = "•", middot = "·",
    copy = "©", reg = "®", trade = "™", deg = "°", plusmn = "±", times = "×", divide = "÷", frac12 = "½",
    frac14 = "¼", frac34 = "¾", sup1 = "¹", sup2 = "²", sup3 = "³", micro = "µ", para = "¶", sect = "§",
    dagger = "†", Dagger = "‡", prime = "′", Prime = "″", euro = "€", pound = "£", yen = "¥", cent = "¢",
    iexcl = "¡", iquest = "¿", shy = "", zwj = "\226\128\141", zwnj = "\226\128\140", lrm = "", rlm = "",
    larr = "←", rarr = "→", uarr = "↑", darr = "↓", harr = "↔", rArr = "⇒", lArr = "⇐", hArr = "⇔",
    le = "≤", ge = "≥", ne = "≠", asymp = "≈", infin = "∞", sum = "∑", prod = "∏", radic = "√", part = "∂",
    alpha = "α", beta = "β", gamma = "γ", delta = "δ", epsilon = "ε", lambda = "λ", mu = "μ", pi = "π",
    sigma = "σ", tau = "τ", phi = "φ", omega = "ω", theta = "θ", Delta = "Δ", Sigma = "Σ", Omega = "Ω",
    agrave = "à", aacute = "á", acirc = "â", atilde = "ã", auml = "ä", aring = "å", aelig = "æ", ccedil = "ç",
    egrave = "è", eacute = "é", ecirc = "ê", euml = "ë", igrave = "ì", iacute = "í", icirc = "î", iuml = "ï",
    ntilde = "ñ", ograve = "ò", oacute = "ó", ocirc = "ô", otilde = "õ", ouml = "ö", oslash = "ø", ugrave = "ù",
    uacute = "ú", ucirc = "û", uuml = "ü", yacute = "ý", yuml = "ÿ", szlig = "ß", eth = "ð", thorn = "þ",
    Agrave = "À", Aacute = "Á", Acirc = "Â", Atilde = "Ã", Auml = "Ä", Aring = "Å", AElig = "Æ", Ccedil = "Ç",
    Egrave = "È", Eacute = "É", Ecirc = "Ê", Euml = "Ë", Igrave = "Ì", Iacute = "Í", Icirc = "Î", Iuml = "Ï",
    Ntilde = "Ñ", Ograve = "Ò", Oacute = "Ó", Ocirc = "Ô", Otilde = "Õ", Ouml = "Ö", Oslash = "Ø", Ugrave = "Ù",
    Uacute = "Ú", Ucirc = "Û", Uuml = "Ü", Yacute = "Ý", oelig = "œ", OElig = "Œ", scaron = "š", Scaron = "Š",
}

-- Windows-1252 for the bytes 0x80 to 0x9F, which pages use as if they were
-- characters (in numeric entities and in Latin-1 text).
local CP1252 = { [0x80] = 0x20AC, [0x82] = 0x201A, [0x83] = 0x0192, [0x84] = 0x201E, [0x85] = 0x2026,
    [0x86] = 0x2020, [0x87] = 0x2021, [0x88] = 0x02C6, [0x89] = 0x2030, [0x8A] = 0x0160, [0x8B] = 0x2039,
    [0x8C] = 0x0152, [0x8E] = 0x017D, [0x91] = 0x2018, [0x92] = 0x2019, [0x93] = 0x201C, [0x94] = 0x201D,
    [0x95] = 0x2022, [0x96] = 0x2013, [0x97] = 0x2014, [0x98] = 0x02DC, [0x99] = 0x2122, [0x9A] = 0x0161,
    [0x9B] = 0x203A, [0x9C] = 0x0153, [0x9E] = 0x017E, [0x9F] = 0x0178 }

local REPLACEMENT = "\239\191\189"

local function utf8(cp)
    if cp >= 0x80 and cp <= 0x9F then cp = CP1252[cp] or 0xFFFD end
    if cp < 0x20 then
        if cp == 9 or cp == 10 or cp == 13 then return char(cp) end
        return ""
    elseif cp < 0x80 then return char(cp)
    elseif cp < 0x800 then return char(0xC0 + floor(cp / 64), 0x80 + cp % 64)
    elseif cp < 0x10000 then
        if cp >= 0xD800 and cp <= 0xDFFF then return REPLACEMENT end
        return char(0xE0 + floor(cp / 4096), 0x80 + floor(cp / 64) % 64, 0x80 + cp % 64)
    elseif cp <= 0x10FFFF then
        return char(0xF0 + floor(cp / 262144), 0x80 + floor(cp / 4096) % 64, 0x80 + floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return REPLACEMENT
end

local function entity(e)
    if byte(e) == 35 then
        local c = byte(e, 2)
        local cp
        if c == 120 or c == 88 then cp = #e <= 9 and tonumber(sub(e, 3), 16) else cp = #e <= 9 and tonumber(sub(e, 2)) end
        if not cp then return nil end
        return utf8(cp)
    end
    return ENTITIES[e]
end

local function decode(s)
    if not find(s, "&", 1, true) then return s end
    return (gsub(s, "&(#?%w+);", entity))
end

-- Latin-1 (or Windows-1252) text as UTF-8.
local function fromLatin1(s)
    return (gsub(s, "[\128-\255]", function(c) return utf8(byte(c)) end))
end

-- The length of the valid UTF-8 sequence at i (a byte >= 0x80), or 0.
local function sequence(s, i, n)
    local c = byte(s, i)
    local len = c >= 0xF0 and c <= 0xF4 and 4 or c >= 0xE0 and c < 0xF0 and 3 or c >= 0xC2 and c < 0xE0 and 2 or 0
    if len == 0 or i + len - 1 > n then return 0 end
    for k = i + 1, i + len - 1 do
        local d = byte(s, k)
        if d < 0x80 or d > 0xBF then return 0 end
    end
    local d = byte(s, i + 1)
    if (c == 0xE0 and d < 0xA0) or (c == 0xED and d > 0x9F) or (c == 0xF0 and d < 0x90) or (c == 0xF4 and d > 0x8F) then
        return 0
    end
    return len
end

-- Whether s is valid UTF-8 (looking at most at limit bytes beyond ASCII).
local function isUtf8(s, limit)
    local n = #s
    local i = find(s, "[\128-\255]")
    local seen = 0
    while i and seen < limit do
        local len = sequence(s, i, n)
        if len == 0 then return false end
        seen = seen + len
        i = find(s, "[\128-\255]", i + len)
    end
    return true
end

-- UTF-8 with each invalid byte replaced, and without control characters
-- that XML forbids.
local function fixUtf8(s)
    s = gsub(s, "[%z\1-\8\11\12\14-\31\127]", "")
    local i = find(s, "[\128-\255]")
    if not i then return s end
    local out, last, n = {}, 1, #s
    while i do
        local len = sequence(s, i, n)
        if len > 0 then
            i = i + len
        else
            out[#out + 1] = sub(s, last, i - 1)
            out[#out + 1] = REPLACEMENT
            i = i + 1
            last = i
        end
        i = find(s, "[\128-\255]", i)
    end
    if last == 1 then return s end
    out[#out + 1] = sub(s, last)
    return concat(out)
end

-- Quotes are escaped too, so that text such as ` style='x'` cannot look
-- like an attribute to the cleaning done when the article file is written.
local ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&#39;" }
local function escape(s)
    return (gsub(s, "[&<>\"']", ESCAPES))
end

local function trim(s)
    return (gsub(gsub(s, "^%s+", ""), "%s+$", ""))
end

local function oneLine(s, limit)
    s = trim(gsub(s, "%s+", " "))
    if #s > limit then s = gsub(sub(s, 1, limit), "[\192-\255][\128-\191]*$", "") end
    return s
end

-- Attributes --------------------------------------------------------------

local function parseAttrs(s)
    local t = {}
    if not s then return t end
    local p, n = 1, #s
    while p <= n do
        local a, b = find(s, "[^%s/=\"'][^%s/=]*", p)
        if not a then break end
        local name = lower(sub(s, a, b))
        local value = ""
        p = b + 1
        local eq = match(s, "^%s*=%s*()", p)
        if eq then
            local c = byte(s, eq)
            if c == 34 or c == 39 then
                local close = find(s, c == 34 and '"' or "'", eq + 1, true) or n + 1
                value = sub(s, eq + 1, close - 1)
                p = close + 1
            else
                local e = find(s, "[%s>]", eq) or n + 1
                value = sub(s, eq, e - 1)
                p = e
            end
        end
        if t[name] == nil then t[name] = value end
    end
    return t
end

local function attrs(node)
    local a = node.a
    if not a then
        a = parseAttrs(node.attrs)
        node.a = a
    end
    return a
end

-- Reading the page -----------------------------------------------------------

-- Reads HTML into a tree. An element is { tag=, attrs=, parent=, [i]=child },
-- a child is an element or a string of text (entities decoded, white space
-- collapsed outside <pre>). Returns the document, or nil and a reason.
local function parse(html, latin1)
    local n = #html
    local root = { tag = "#root" }
    local doc = { root = root, meta = {}, json = {}, h1 = {} }
    local stack, depth, cur = { root }, 1, root
    local open = {}
    local count = 0
    local pos = 1
    local cache = {}

    -- The next position of a character at or after p, remembered so that
    -- hostile input (thousands of unclosed quotes) is still read in one pass.
    local function nextOf(ch, p)
        local c = cache[ch]
        if c == nil or c < p then
            c = find(html, ch, p, true) or huge
            cache[ch] = c
        end
        if c == huge then return nil end
        return c
    end

    local function addText(s)
        s = decode(s)
        if latin1 then s = fromLatin1(s) end
        -- No-break spaces as plain spaces, so that words and patterns see them.
        if find(s, "\194\160", 1, true) then s = gsub(s, "\194\160", " ") end
        if (open.pre or 0) == 0 then
            s = gsub(s, "[ \t\r\n\f]+", " ")
        end
        local last = cur[#cur]
        if s == " " and (last == nil or last == " ") then return true end
        count = count + 1
        if count > M.MAX_NODES then return false end
        cur[#cur + 1] = s
        return true
    end

    local function popTo(i)
        for k = depth, i, -1 do
            local t = stack[k].tag
            open[t] = open[t] - 1
            stack[k] = nil
        end
        depth = i - 1
        cur = stack[depth]
    end

    -- Closes the nearest open element named a (or b), unless a scope
    -- element comes first.
    local function closeIn(a, b, scope)
        if (open[a] or 0) == 0 and (not b or (open[b] or 0) == 0) then return end
        for i = depth, math.max(2, depth - 64), -1 do
            local t = stack[i].tag
            if t == a or t == b then popTo(i) return end
            if scope[t] then return end
        end
    end

    local textFrom = 1 -- where the text not yet added starts
    while true do
        local lt = pos <= n and find(html, "<", pos, true)
        if not lt then
            if textFrom <= n and not addText(sub(html, textFrom)) then return nil, "this page is too large to read" end
            break
        end
        local c = byte(html, lt + 1)
        -- A "<" that starts no tag is text.
        local tagLike = c == 33 or c == 47 or c == 63 or (c and match(html, "^%a", lt + 1))
        if tagLike and lt > textFrom and not addText(sub(html, textFrom, lt - 1)) then
            return nil, "this page is too large to read"
        end
        if not tagLike then
            pos = lt + 1
        elseif c == 33 then -- <!-- comment -->, <!DOCTYPE>, <![CDATA[
            if sub(html, lt, lt + 3) == "<!--" then
                local e = find(html, "-->", lt + 4, true)
                if not e then break end
                pos = e + 3
            else
                local e = nextOf(">", lt + 2)
                if not e then break end
                pos = e + 1
            end
        elseif c == 47 then -- end tag
            local name = match(html, "^[%a][^%s/>]*", lt + 2)
            local e = nextOf(">", lt + 2 + (name and #name or 0))
            if not e then break end
            pos = e + 1
            if name then
                local tag = lower(name)
                if (open[tag] or 0) > 0 then
                    for i = depth, 2, -1 do
                        if stack[i].tag == tag then popTo(i) break end
                    end
                elseif tag == "br" then
                    -- A third line break in a row adds nothing; a flood of
                    -- them must not grow the tree without limit.
                    local last, before = cur[#cur], cur[#cur - 1]
                    if not (last and last.tag == "br" and before and before.tag == "br") then
                        count = count + 1
                        if count > M.MAX_NODES then return nil, "this page is too large to read" end
                        cur[#cur + 1] = { tag = "br", parent = cur }
                    end
                end
            end
        elseif c == 63 then -- <?xml ...?>
            local e = nextOf(">", lt + 2)
            if not e then break end
            pos = e + 1
        else
            local name = match(html, "^[%a][^%s/>]*", lt + 1)
            do
                -- The end of the tag, skipping quoted attribute values.
                local p = lt + 1 + #name
                local q, e = p, nil
                while true do
                    local k = find(html, "[>\"']", q)
                    if not k then break end
                    local ch = byte(html, k)
                    if ch == 62 then e = k break end
                    local j = k - 1
                    local b = byte(html, j)
                    while j > p and (b == 32 or b == 9 or b == 10 or b == 13 or b == 12) do
                        j = j - 1
                        b = byte(html, j)
                    end
                    if b == 61 then
                        local close = nextOf(ch == 34 and '"' or "'", k + 1)
                        if not close then break end
                        q = close + 1
                    else
                        q = k + 1
                    end
                end
                if not e then break end
                pos = e + 1
                local tag = lower(name)
                local raw = e > p and sub(html, p, e - 1) or nil
                if raw and not find(raw, "[^%s/]") then raw = nil end
                local selfClosing = byte(html, e - 1) == 47
                if RAW[tag] then
                    if (tag == "svg" or tag == "math") and selfClosing then
                        -- nothing inside
                    else
                        local cs = find(html, CLOSE_PATTERN[tag], pos)
                        local inside = sub(html, pos, (cs or n + 1) - 1)
                        if tag == "title" and not doc.title then
                            doc.title = sub(inside, 1, 4 * M.MAX_TITLE_BYTES)
                        elseif tag == "script" and raw and #doc.json < 8 and find(lower(raw), "ld+json", 1, true) then
                            doc.json[#doc.json + 1] = sub(inside, 1, M.MAX_JSON_BYTES)
                        end
                        if not cs then break end
                        local ce = nextOf(">", cs)
                        if not ce then break end
                        pos = ce + 1
                    end
                elseif tag == "html" or tag == "head" or tag == "body" then
                    -- read as part of the page
                elseif VOID[tag] then
                    if tag == "meta" then
                        local a = parseAttrs(raw)
                        local key = lower(a.property or a.name or a.itemprop or "")
                        if key ~= "" and a.content and doc.meta[key] == nil then doc.meta[key] = a.content end
                        local cs = a.charset or match(lower(a.content or ""), "charset=([%w%-_]+)")
                        if cs and not doc.charset then doc.charset = lower(cs) end
                    elseif tag == "base" then
                        doc.base = doc.base or parseAttrs(raw).href
                    elseif tag == "br" or tag == "hr" or tag == "img" or tag == "image" then
                        local last, before = cur[#cur], cur[#cur - 1]
                        local repeated = last and last.tag == tag
                            and (tag ~= "br" or (before and before.tag == "br"))
                        if not repeated then
                            count = count + 1
                            if count > M.MAX_NODES then return nil, "this page is too large to read" end
                            cur[#cur + 1] = { tag = tag, parent = cur }
                        end
                    end
                else
                    if CLOSES_P[tag] and (open.p or 0) > 0 then closeIn("p", nil, P_SCOPE) end
                    if tag == "li" then closeIn("li", nil, LIST_SCOPE)
                    elseif tag == "dt" or tag == "dd" then closeIn("dt", "dd", DL_SCOPE)
                    elseif tag == "td" or tag == "th" then closeIn("td", "th", CELL_SCOPE)
                    elseif tag == "tr" then closeIn("tr", nil, ROW_SCOPE)
                    elseif tag == "option" then closeIn("option", nil, ROW_SCOPE)
                    elseif HEADINGS[tag] and HEADINGS[cur.tag] then popTo(depth)
                    end
                    count = count + 1
                    if count > M.MAX_NODES then return nil, "this page is too large to read" end
                    local node = { tag = tag, attrs = raw, parent = cur }
                    cur[#cur + 1] = node
                    if depth < M.MAX_DEPTH then
                        depth = depth + 1
                        stack[depth] = node
                        cur = node
                        open[tag] = (open[tag] or 0) + 1
                    end
                    if tag == "h1" and #doc.h1 < 8 then doc.h1[#doc.h1 + 1] = node end
                    if raw and not doc.content and tag == "div" and find(raw, 'id="CONTENT"', 1, true) then
                        doc.content = node
                    end
                end
            end
        end
        if tagLike then textFrom = pos end
    end
    return doc
end

-- Addresses ---------------------------------------------------------------

local function splitUrl(u)
    if type(u) ~= "string" then return nil end
    local scheme, auth, path = match(u, "^(%a[%w+.%-]*)://([^/?#]+)([^#]*)")
    if not scheme then return nil end
    scheme = lower(scheme)
    if scheme ~= "http" and scheme ~= "https" then return nil end
    if path == "" then path = "/" elseif byte(path) == 63 then path = "/" .. path end
    return { scheme = scheme, auth = auth, path = path }
end

-- The address an archive copy points at, for a link into archive.ph or the
-- Wayback Machine.
local function unwrap(u)
    local inner = match(u, "^https?://archive%.%a+/o/%w+/(.+)$")
        or match(u, "^https?://web%.archive%.org/web/%d+%a*_?/(.+)$")
    if inner then
        if not match(inner, "^%a[%w+.%-]*:") then inner = "http://" .. inner end
        if not find(inner, "#", 1, true) then inner = gsub(inner, "%%23", "#", 1) end
        return inner
    end
    return u
end

local function removeDots(p)
    local path, rest = match(p, "^([^?#]*)(.*)$")
    if not find(path, "/%.%.?/") and not find(path, "/%.%.?$") then return p end
    local out = {}
    local trailing = false
    for seg in gmatch(path .. "/", "([^/]*)/") do
        trailing = false
        if seg == "." then trailing = true
        elseif seg == ".." then
            if #out > 1 then out[#out] = nil end
            trailing = true
        else out[#out + 1] = seg end
    end
    path = concat(out, "/")
    if byte(path) ~= 47 then path = "/" .. path end
    if trailing and sub(path, -1) ~= "/" then path = path .. "/" end
    return path .. rest
end

-- An absolute http(s) address for a link, or nil for one to drop.
local function resolve(base, href)
    href = gsub(decode(href), "[%s%c]", "")
    if href == "" or #href > 2048 or byte(href) == 35 then return nil end
    href = match(href, "^/o/%w+/(https?://.+)$") or match(href, "^/web/%d+%a*_?/(https?://.+)$") or href
    local scheme = match(href, "^(%a[%w+.%-]*):")
    local url
    if scheme then
        scheme = lower(scheme)
        if (scheme ~= "http" and scheme ~= "https") or not match(href, "^%a+://[^/?#]") then return nil end
        url = href
    elseif not base then
        return nil
    elseif sub(href, 1, 2) == "//" then
        if not match(href, "^//[^/?#]") then return nil end
        url = base.scheme .. ":" .. href
    elseif byte(href) == 47 then
        url = base.scheme .. "://" .. base.auth .. removeDots(href)
    elseif byte(href) == 63 then
        url = base.scheme .. "://" .. base.auth .. match(base.path, "^[^?]*") .. href
    else
        local dir = match(match(base.path, "^[^?]*"), "^(.*/)") or "/"
        url = base.scheme .. "://" .. base.auth .. removeDots(dir .. href)
    end
    url = unwrap(url)
    if not match(url, "^[Hh][Tt][Tt][Pp][Ss]?://[^/?#]") then return nil end
    return url
end

-- Scoring -----------------------------------------------------------------

local function words(s, list, plain)
    for _, w in ipairs(list) do
        if find(s, w, 1, plain) then return true end
    end
    return false
end

local function textOf(node, out)
    out = out or {}
    for i = 1, #node do
        local c = node[i]
        if type(c) == "string" then out[#out + 1] = c
        elseif not DROP[c.tag] then
            if BLOCK[c.tag] or c.tag == "br" then out[#out + 1] = " " end
            textOf(c, out)
        end
    end
    return out
end

local function plainText(node)
    return oneLine(concat(textOf(node)), 4000)
end

-- Marks what is never part of an article (node.kill) and what usually is
-- not (node.weak), from the tag, attributes, class and id.
local function classify(node, memo, start)
    local tag = node.tag
    if DROP[tag] then node.kill = true return end
    if WEAK_TAGS[tag] then node.weak = true end
    if not node.attrs then return end
    local a = attrs(node)
    -- Hidden elements are usually menus and pop-ups, but React pages keep
    -- the whole article in <div hidden id="S:0"> until a script moves it.
    local style = a.style
    if (a.hidden or a["aria-hidden"] == "true" or (style and (find(style, "display:%s*none") or find(style, "visibility:%s*hidden"))))
        and not match(a.id or "", "^S:%d+$") then
        node.weak = true
    end
    local role = a.role and lower(a.role)
    if role and WEAK_ROLES[role] then node.weak = true end
    local key = (a.class or "") .. " " .. (a.id or "") .. " " .. (a["data-component-name"] or "")
    if key == "  " then return end
    local verdict = memo[key]
    if verdict == nil then
        local k = lower(key)
        if words(k, COMMENT_WORDS) then verdict = "comments"
        elseif words(k, STRONG_WORDS) then verdict = "strong"
        elseif words(k, WEAK_WORDS) and not words(k, POSITIVE_WORDS, true) then verdict = "weak"
        else verdict = false end
        memo[key] = verdict
    end
    if verdict == "comments" or verdict == "strong" then
        if tag ~= "article" and tag ~= "main" and node ~= start then node.strong = verdict end
    elseif verdict == "weak" then
        node.weak = node.weak or "class"
    end
end

-- Text a block owns counts as prose when enough of it is not link text.
local function prose(t, l)
    local own = t - l
    if own >= 25 and l * 2 < t then return own end
    return 0
end

-- Measures a subtree. Returns its text length, link text length, prose
-- length (node.good), and the inline text and link text not yet owned by a
-- block. With exclude, dropped elements count for nothing.
local function measure(node, exclude, inLink, pass)
    local text, link, good, itext, ilink = 0, 0, 0, 0, 0
    local hasBlock, tables = false, 0
    for i = 1, #node do
        local c = node[i]
        if type(c) == "string" then
            local l = #c
            if l == 1 and c == " " then l = 0 end
            text, itext = text + l, itext + l
            if inLink then link, ilink = link + l, ilink + l end
        elseif not c.kill and not (exclude and c.drop) then
            local t, l, g, it, il, hb, tb = measure(c, exclude, inLink or c.tag == "a", pass)
            text, link, good = text + t, link + l, good + g
            itext, ilink = itext + it, ilink + il
            tables = tables + tb
            if hb or BLOCK[c.tag] then hasBlock = true end
        end
    end
    local tag = node.tag
    local own = 0
    if BLOCK[tag] or tag == "#root" then
        own = prose(itext, ilink)
        good = good + own
        itext, ilink = 0, 0
    end
    if tag == "table" then tables = tables + 1 end
    if pass == 1 then
        node.rg, node.rt = good, text
    else
        node.text, node.link, node.good, node.hasBlock, node.tables, node.own = text, link, good, hasBlock, tables, own
    end
    return text, link, good, itext, ilink, hasBlock, tables
end

-- Decides which weak and strong elements to drop, now that the share of
-- the page's prose each one holds is known.
local function decide(node, total)
    for i = 1, #node do
        local c = node[i]
        if type(c) == "table" and not c.kill then
            if c.strong == "comments" or (c.strong and (c.rg or 0) < 0.5 * total) then
                c.drop = true
            elseif c.weak and (c.rg or 0) < 0.3 * total
                and not (c.weak == "class" and PARAGRAPHS[c.tag] and (c.rg or 0) >= 150) then
                c.drop = true
            else
                decide(c, total)
            end
        end
    end
end

-- Writing the article -------------------------------------------------------

local function newWriter(ctx)
    return { ctx = ctx, blocks = {}, h = {}, t = {}, br = 0, any = false, size = 0 }
end

local function addBlock(w, tag, html, text, link)
    local ctx = w.ctx
    if ctx.bytes + #html > M.MAX_OUTPUT_BYTES + 4096 then ctx.full = true return end
    ctx.bytes = ctx.bytes + #html
    w.blocks[#w.blocks + 1] = { tag = tag, html = html, text = text, link = link or 0 }
end

local function flush(w)
    if w.any then
        local text = trim(concat(w.t))
        if text ~= "" then
            local html = concat(w.h)
            html = gsub(gsub(html, "^%s*<br/>%s*", ""), "%s*<br/>%s*$", "")
            addBlock(w, "p", "<p>" .. trim(html) .. "</p>", text, w.link)
        end
    end
    w.h, w.t, w.br, w.any, w.link, w.size = {}, {}, 0, false, 0, 0
end

local emitBlock, blockContext

-- Writes inline content into the writer's open paragraph.
local function inline(node, w, depth, inLink)
    local ctx = w.ctx
    for i = 1, #node do
        local c = node[i]
        if type(c) == "string" then
            if ctx.full then return end
            -- The output limit, checked as text is written so that one huge
            -- paragraph is cut too (on a character boundary).
            local room = M.MAX_OUTPUT_BYTES - ctx.bytes - w.size
            if #c > room then
                c = gsub(sub(c, 1, math.max(room, 0)), "[\192-\255][\128-\191]*$", "")
                ctx.full = true
            end
            if c ~= " " then w.br, w.any = 0, true end
            local e = escape(c)
            w.h[#w.h + 1] = e
            w.t[#w.t + 1] = c
            w.size = w.size + #e
            if inLink then w.link = (w.link or 0) + #c end
        elseif not c.kill and not c.drop then
            local tag = c.tag
            if tag == "br" then
                if depth == 0 and w.br >= 1 then
                    flush(w)
                else
                    w.br = w.br + 1
                    w.h[#w.h + 1] = "<br/>"
                    w.t[#w.t + 1] = " "
                end
            elseif tag == "a" then
                local href = not inLink and c.attrs and attrs(c).href
                href = href and resolve(ctx.base, href)
                if href then
                    w.h[#w.h + 1] = '<a href="' .. escape(href) .. '">'
                    inline(c, w, depth + 1, true)
                    w.h[#w.h + 1] = "</a>"
                else
                    inline(c, w, depth + 1, inLink)
                end
            elseif KEEP_INLINE[tag] then
                local out = KEEP_INLINE[tag]
                w.h[#w.h + 1] = "<" .. out .. ">"
                inline(c, w, depth + 1, inLink)
                w.h[#w.h + 1] = "</" .. out .. ">"
            elseif tag == "hr" or tag == "img" or tag == "image" then
                -- nothing to show
            else
                if BLOCK[tag] then w.h[#w.h + 1] = " "; w.t[#w.t + 1] = " " end
                inline(c, w, depth, inLink)
                if BLOCK[tag] then w.h[#w.h + 1] = " "; w.t[#w.t + 1] = " " end
            end
        end
    end
end

-- Inline content of an element as one piece of HTML and its text.
local function collect(node, ctx)
    local w = newWriter(ctx)
    inline(node, w, 1, false)
    local text = trim(gsub(concat(w.t), "%s+", " "))
    local html = trim(gsub(concat(w.h), "%s+", " "))
    html = gsub(gsub(html, "^<br/>%s*", ""), "%s*<br/>$", "")
    return html, text, w.link or 0
end

local function blocksOf(node, ctx)
    local w = newWriter(ctx)
    blockContext(node, w)
    return w.blocks
end

local function joinBlocks(blocks)
    local h, t, l = {}, {}, 0
    for i, b in ipairs(blocks) do
        h[i], t[i], l = b.html, b.text, l + b.link
    end
    return concat(h), concat(t, " "), l
end

local function isDataTable(node)
    if node.tables > 1 or node.good * 2 > node.text then return false end
    local rows = 0
    local function count(n)
        for i = 1, #n do
            local c = n[i]
            if type(c) == "table" then
                if c.tag == "tr" then rows = rows + 1
                elseif c.tag == "thead" or c.tag == "tbody" or c.tag == "tfoot" then count(c) end
            end
        end
    end
    count(node)
    return rows >= 2
end

local function dataTable(node, w)
    local ctx = w.ctx
    local rows, texts, link = {}, {}, 0
    local function walk(n)
        for i = 1, #n do
            local c = n[i]
            if type(c) == "table" and not c.kill and not c.drop and #rows < 300 then
                if c.tag == "tr" then
                    local cells = {}
                    for k = 1, #c do
                        local cell = c[k]
                        if type(cell) == "table" and (cell.tag == "td" or cell.tag == "th") and #cells < 30 then
                            local html, text, l = collect(cell, ctx)
                            cells[#cells + 1] = "<" .. cell.tag .. ">" .. html .. "</" .. cell.tag .. ">"
                            texts[#texts + 1] = text
                            link = link + l
                        end
                    end
                    if #cells > 0 then rows[#rows + 1] = "<tr>" .. concat(cells) .. "</tr>" end
                elseif c.tag == "thead" or c.tag == "tbody" or c.tag == "tfoot" then
                    walk(c)
                end
            end
        end
    end
    walk(node)
    if #rows > 0 then addBlock(w, "table", "<table>" .. concat(rows) .. "</table>", concat(texts, " "), link) end
end

local LINKY = set"div section article main ul ol dl table form center span font"

function emitBlock(c, w)
    local ctx = w.ctx
    if ctx.full then return end
    local tag = c.tag
    if LINKY[tag] and c.text > 0 and c.good == 0 and c.link * 10 > c.text * 6 then return end
    if HEADINGS[tag] then
        local html, text, l = collect(c, ctx)
        if text ~= "" then
            local h = HEADINGS[tag]
            addBlock(w, "h", "<" .. h .. ">" .. html .. "</" .. h .. ">", text, l)
        end
    elseif tag == "ul" or tag == "ol" then
        local items, texts, link = {}, {}, 0
        for i = 1, #c do
            local li = c[i]
            if type(li) == "table" and not li.kill and not li.drop then
                local html, text, l
                if li.hasBlock then
                    html, text, l = joinBlocks(blocksOf(li, ctx))
                else
                    html, text, l = collect(li, ctx)
                end
                if text ~= "" then
                    items[#items + 1] = "<li>" .. html .. "</li>"
                    texts[#texts + 1] = text
                    link = link + l
                end
            end
        end
        if #items > 0 then addBlock(w, "list", "<" .. tag .. ">" .. concat(items) .. "</" .. tag .. ">", concat(texts, " "), link) end
    elseif tag == "blockquote" then
        local html, text, l = joinBlocks(blocksOf(c, ctx))
        if text ~= "" then addBlock(w, "quote", "<blockquote>" .. html .. "</blockquote>", text, l) end
    elseif tag == "pre" then
        local text = concat(textOf(c))
        text = gsub(gsub(text, "^\r?\n", ""), "%s+$", "")
        if text ~= "" then addBlock(w, "pre", "<pre>" .. escape(text) .. "</pre>", text, 0) end
    elseif tag == "hr" then
        addBlock(w, "hr", "<hr/>", "", 0)
    elseif tag == "table" and isDataTable(c) then
        dataTable(c, w)
    else
        blockContext(c, w)
        flush(w)
    end
end

-- Writes the children of a container: runs of inline content become
-- paragraphs (split at <br><br>), block children are written in turn.
function blockContext(node, w)
    for i = 1, #node do
        if w.ctx.full then return end
        local c = node[i]
        if type(c) == "string" then
            inline({ c }, w, 0, false)
        elseif not c.kill and not c.drop then
            if c.tag == "br" then
                inline({ c }, w, 0, false)
            elseif BLOCK[c.tag] or c.hasBlock then
                flush(w)
                emitBlock(c, w)
            else
                inline({ c, tag = "#run" }, w, 0, false)
            end
        end
    end
end

-- Metadata ----------------------------------------------------------------

local SEPARATORS = { " | ", " - ", " – ", " — ", " :: ", " · ", " • ", " « ", " » " }

local function squash(s)
    return (gsub(lower(s or ""), "[^%w\128-\255]", ""))
end

-- A title without a trailing site name (" | The Atlantic").
local function stripSuffix(title, siteName, host, h1)
    local best
    for _, sep in ipairs(SEPARATORS) do
        local i = 0
        while true do
            local j = find(title, sep, i + 1, true)
            if not j then break end
            i = j
        end
        if i > 0 and (not best or i > best[1]) then best = { i, sep } end
    end
    if not best then return title end
    local head, tail = sub(title, 1, best[1] - 1), sub(title, best[1] + #best[2])
    head, tail = trim(head), trim(tail)
    if head == "" or tail == "" then return title end
    local t = squash(tail)
    local tailWords = select(2, gsub(tail, "%S+", ""))
    local clear = (siteName and t == squash(siteName))
        or (host and t ~= "" and (find(host, t, 1, true) or find(t, host, 1, true)))
        or (h1 and squash(h1) == squash(head))
        or (best[2] == " | " and tailWords <= 4)
        or (tailWords <= 4 and #head > 2 * #tail and #head >= 20 and not find(" " .. tail, " %l"))
    return clear and head or title
end

-- Classes, rel and itemprop values that mark the author's name.
local STRONG_BYLINE = { "author%-name", "authorname", "author__name", "byline__name", "byline%-name",
    "author%-link", "contributor%-name", "%f[%w]author%f[%W]" }

local function findAuthor(doc, ctx)
    local m = doc.meta
    local a = m.author or m["article:author"] or m["parsely-author"] or m["sailthru.author"] or m["dc.creator"]
    if a and not match(a, "^%a+://") and not find(a, "^@") then return a end
    for _, json in ipairs(doc.json) do
        local i = find(json, '"author"', 1, true)
        if i then
            -- Only the author's own object: up to its first closing brace.
            local seg = match(sub(json, i, i + 600), '^[^}]*')
            local name = match(seg, '^"author"%s*:%s*"([^"\\]+)"')
                or match(seg, '"name"%s*:%s*"([^"\\]+)"')
            if name and not match(name, "^%a+://") then return name end
        end
    end
    return ctx.byline
end

-- Words a page shows when it is not the article, looked for in its visible
-- text (scripts on ordinary pages mention captchas and paywalls too), and
-- a few marks of bot checks looked for in the HTML itself.
local CAPTCHA_MARKS = { "captcha", "just a moment", "checking your browser", "attention required",
    "verify you are a human", "verifying you are human", "verify you are human", "are you a robot",
    "are you a human", "enable javascript and cookies to continue", "access to this page has been denied",
    "unusual traffic", "verifying your device", "verifying device", "bot protection", "ddos protection",
    "security check", "please complete the security check", "access denied" }
local CAPTCHA_HTML = { "px-captcha", "awswafcookiedomainlist", "cf-browser-verification", "cf_chl_opt",
    "datadome", "captcha-delivery", "/challenge-platform/h/" }
local LOGIN_MARKS = { "sign in to continue", "log in to continue", "login to continue", "please log in",
    "please sign in", "you must be logged in", "sign in to read", "log in to read", "create an account to continue",
    "create a free account to continue", "login required" }
local PAYWALL_MARKS = { "subscribe to continue", "subscribe to read", "subscribers only", "for subscribers",
    "subscriber-only", "already a subscriber", "become a subscriber", "to continue reading", "to read this article",
    "this post is for paid subscribers", "this post is for paying subscribers", "keep reading with a 7-day free trial",
    "premium content", "start your free trial", "unlock this article" }
local PAYWALL_HTML = { 'class="paywall', "class='paywall", 'id="paywall', '"isaccessibleforfree":false',
    '"isaccessibleforfree": false', '"isaccessibleforfree":"false"', '"isaccessibleforfree": "false"' }
local TEASER_MARKS = { "this post is for paid subscribers", "this post is for paying subscribers",
    "already a subscriber", "verify access",
    "keep reading with a 7-day free trial", "subscribe to continue", "to continue reading", "subscribe to read",
    "unlock this article" }
local REDIRECT_HTML = { "location.replace(", "http-equiv=\"refresh\"", "http-equiv='refresh'", "http-equiv=refresh" }

-- The page's visible text, lower-cased (at most about 256 KiB of it).
local function visible(doc)
    local out, size = {}, 0
    local function walk(node)
        for i = 1, #node do
            if size > 262144 then return end
            local c = node[i]
            if type(c) == "string" then
                out[#out + 1] = c
                size = size + #c
            elseif not DROP[c.tag] then
                out[#out + 1] = " "
                walk(c)
            end
        end
    end
    walk(doc.root)
    return lower(concat(out)) .. " " .. lower(doc.title or "")
end

local function failure(doc, html)
    local text, low = visible(doc), lower(html)
    if #html < 20000 and words(low, REDIRECT_HTML, true) and #trim(text) < 400 then
        return "this page only redirects elsewhere"
    end
    if words(text, CAPTCHA_MARKS, true) or words(low, CAPTCHA_HTML, true) then
        return "this page is a bot check (CAPTCHA), not the article"
    end
    if words(text, LOGIN_MARKS, true) then return "this page asks for a login" end
    if words(text, PAYWALL_MARKS, true) or words(low, PAYWALL_HTML, true) then return "this page is behind a paywall" end
    return "no article text found"
end

-- Trimming ------------------------------------------------------------------

-- Short lines that are not the article (share bars, tags, bylines).
local JUNK_LINES = { "^share", "^subscribe", "^sign up", "^related", "^comments?%f[%A]", "^%d+ comments?",
    "^leave a ", "^like this", "^posted in", "^filed under", "^tags?:", "^tagged", "^categor", "^you might also",
    "^you may also", "^more from", "^read more", "^recommended", "^thanks for reading", "^follow ", "^advertisement",
    "^continue reading", "^previous post", "^next post", "^previous article", "^next article", "^«", "^←", "^copyright",
    "^©", "all rights reserved", "^about the author", "^support ", "^donate", "^newsletter", "^get the ", "^discussion",
    "^print", "^email", "^loading", "^listen", "^%d+ min read", "^published", "^updated",
    "^by [%u%l]", "^written by", "^posted by", "^photo", "^image", "^credit", "^getty", "^skip ", "^back to top",
    "^join ", "^upgrade", "^ready for more", "^discover more", "^no comments", "^reply", "^report ", "^cite this",
    "^originally published", "^%d+ likes?", "^like$", "^restack", "^more on ", "^read next", "^up next",
    "^keep reading", "^audio", "^watch", "^download", "^sponsored", "^%[?%d+%]?$", "^table of contents",
    "^contents$", "^on this page", "^in this article", "^topics?:?$", "^top questions", "^thank you for your patience",
    "^already a subscriber", "^want all of", "^log in", "^sign in", "read more…?$", "read more%.?$",
    "^if you liked this", "^if you enjoyed this", "^connect with ", "^find me on", "^this article was featured",
    "^this story was featured" }

-- Headings and short lines that start the part of a page after the
-- article; they and everything after them are dropped.
local SECTION_ENDS = { "^about the authors?$", "^about the writer$", "^related$", "^related posts?$",
    "^related articles?$", "^related stories$", "^related reading$", "^more from ", "^more stories", "^read next$",
    "^read more$", "^you might also like", "^you may also like", "^recommended", "^comments?$", "^%d+ comments?$",
    "^leave a reply", "^leave a comment", "^share this", "^like this:?$", "^most popular", "^most read", "^popular$",
    "^trending", "^discussion$", "^up next$", "^keep reading$", "^also on ", "^more in ", "^latest$",
    "^latest stories", "^more like this", "^join the discussion", "^share$", "^related content" }

-- Words of a sign-up, donation or follow-us box.
local PROMO_WORDS = { "subscri", "newsletter", "follow us", "follow me", "donat", "support our", "patreon",
    "facebook", "twitter", "instagram", "linkedin", "bluesky", "rss", "sign up", "email us", "contribution",
    "inbox", "liking us", "tip jar", "paid subscriber", "buy me a coffee" }

-- Meta lines at the top: a byline, a date, a reading time.
local MONTHS = { "january", "february", "march", "april", "may", "june", "july", "august", "september",
    "october", "november", "december", "jan%.? ", "feb%.? ", "mar%.? ", "apr%.? ", "jun%.? ", "jul%.? ", "aug%.? ",
    "sep%.? ", "sept%.? ", "oct%.? ", "nov%.? ", "dec%.? " }
local function isMetaLine(b)
    local low = lower(b.text)
    if #low > 150 then return false end
    if find(low, "^by%s") or find(low, "^words by") or find(low, "^written by") or find(low, "^posted")
        or find(low, "^published") or find(low, "^updated") or find(low, "min read") or find(low, "minute read")
        or find(low, "minutes? to read") or match(low, "^[%d%p%s]+$") then
        return true
    end
    if #low <= 60 and find(low, "%f[%d]1?[90]?%d%d%f[%D]") and find(low, "%d%d%d%d") then
        for _, m in ipairs(MONTHS) do
            if find(low, m) then return true end
        end
    end
    return false
end

local function isJunk(b, trailing)
    local text = b.text
    if b.tag == "hr" or not find(text, "[%a\128-\255]") then return true end
    local low = lower(text)
    if trailing and #text < 600 then
        local promo = 0
        for _, w in ipairs(PROMO_WORDS) do
            if find(low, w, 1, true) then promo = promo + 1 end
        end
        if promo >= 3 then return true end
        if find(low, "read more…?$") or find(low, "read more%.?$") or find(low, "continue reading…?$") then return true end
    end
    if #text > 200 then return false end
    if b.link * 2 > #text then return true end
    for _, p in ipairs(JUNK_LINES) do
        if find(low, p) then return true end
    end
    return false
end

local function trimBlocks(blocks, title)
    -- A first heading that repeats the title.
    local t = squash(title)
    for i = 1, math.min(#blocks, 6) do
        local b = blocks[i]
        if b.tag == "h" and t ~= "" and (squash(b.text) == t or (#t > 20 and find(squash(b.text), t, 1, true))) then
            table.remove(blocks, i)
            break
        end
    end
    -- Leading lines that are not the article: share bars, contents boxes
    -- (with the list under them), and among the first few blocks bylines,
    -- dates and reading times.
    -- Counted first and removed in one step: removing them one at a time
    -- from the front is slow when a page starts with thousands of them.
    local first = 1
    while first <= #blocks do
        local b = blocks[first]
        if b.tag == "hr" or (#b.text < 120 and (isJunk(b) or isMetaLine(b))) then
            first = first + 1
            local low = lower(b.text)
            if blocks[first] and blocks[first].tag == "list" and (find(low, "^top questions") or find(low, "contents")
                or find(low, "^in this article") or find(low, "^on this page")) then
                first = first + 1
            end
        else
            break
        end
    end
    if first > 1 then
        local n = #blocks
        for i = first, n do blocks[i - first + 1] = blocks[i] end
        for i = n - first + 2, n do blocks[i] = nil end
    end
    local i = 2
    while i <= math.min(#blocks, 5) do
        if isMetaLine(blocks[i]) then table.remove(blocks, i) else i = i + 1 end
    end
    -- The part after the article: from a "Related" or "Comments" heading in
    -- the last third of the text to the end.
    local total = 0
    for _, b in ipairs(blocks) do total = total + #b.text end
    local seen = 0
    for k, b in ipairs(blocks) do
        if seen > total * 0.66 and #b.text <= 60 then
            local low = lower(trim(gsub(b.text, "[:%s]+$", "")))
            for _, p in ipairs(SECTION_ENDS) do
                if find(low, p) then
                    for j = #blocks, k, -1 do blocks[j] = nil end
                    break
                end
            end
            if not blocks[k] then break end
        end
        seen = seen + #b.text
    end
    -- Trailing share bars, tags, sign-up boxes, teasers for other posts, and
    -- headings left with nothing under them.
    while #blocks > 0 do
        local b = blocks[#blocks]
        if b.tag == "h" or isJunk(b, true) then
            table.remove(blocks)
        else
            break
        end
    end
    return blocks
end

local function countWords(s)
    local n = select(2, gsub(s, "%S+", ""))
    -- Chinese, Japanese and Korean have no spaces: count two characters as
    -- a word.
    local cjk = select(2, gsub(s, "[\227-\237][\128-\191][\128-\191]", ""))
    return n + floor(cjk / 2)
end

-- Extraction ------------------------------------------------------------------

local function run(html, url)
    html = gsub(sub(html, 1, M.MAX_BYTES), "^\239\187\191", "")
    local first = sub(html, 1, 1024)
    if find(first, "^\31\139") or select(2, gsub(first, "[%z\1-\8\14-\26\28-\31]", "")) > 16 then
        return nil, "this is not a web page (compressed or binary data)"
    end
    -- Latin-1 only when the page says so and is not valid UTF-8 anyway.
    local cs = match(lower(sub(html, 1, 4096)), "charset%s*=%s*[\"']?([%w%-_]+)")
    local latin1 = (cs == "iso-8859-1" or cs == "windows-1252" or cs == "latin1") and not isUtf8(html, 65536)
    local doc, err = parse(html, latin1)
    if not doc then return nil, err end

    local m = doc.meta
    local archive = doc.content ~= nil and (find(lower(m["og:site_name"] or ""), "^archive%.")
        or m["twitter:site"] == "@archiveis")
    local start = archive and doc.content or doc.root

    local base = splitUrl(unwrap(url or ""))
    -- A <base> of the page's own, never one pointing into an archive.
    if doc.base and not archive and not find(lower(doc.base), "archive%.") then
        local b = resolve(base, doc.base)
        if b then base = splitUrl(b) or base end
    end
    local ctx = { base = base, bytes = 0 }

    -- Classify, measure, drop junk, measure again.
    local memo = {}
    local function walk(node)
        for i = 1, #node do
            local c = node[i]
            if type(c) == "table" then
                classify(c, memo, start)
                if not c.kill then walk(c) end
            end
        end
    end
    walk(start)
    measure(start, false, false, 1)
    local total = start.rg
    decide(start, total)
    measure(start, true, false, 2)

    -- The smallest element holding most of the prose, then its siblings
    -- that are prose too.
    local node = start
    while true do
        local best
        for i = 1, #node do
            local c = node[i]
            if type(c) == "table" and not c.kill and not c.drop and (not best or c.good > best.good) then best = c end
        end
        -- Not into a paragraph: its short neighbours belong to the article.
        if best and best.good > 0 and best.good >= 0.6 * node.good and not PARAGRAPHS[best.tag]
            and best.own * 2 < best.good then
            node = best
        else
            break
        end
    end
    local chosen = { node }
    if node ~= start then
        local parent = node.parent
        chosen = {}
        for i = 1, #parent do
            local c = parent[i]
            if c == node then
                chosen[#chosen + 1] = c
            elseif type(c) == "table" and not c.kill and not c.drop and c.good >= math.max(150, 0.1 * node.good)
                and c.link * 4 < c.text then
                chosen[#chosen + 1] = c
            end
        end
    end

    -- Title.
    local host = base and lower(gsub(gsub(base.auth, "^www%.", ""), "%.[%a]+$", "")) or nil
    host = host and gsub(host, "[^%w]", "") or nil
    -- Headings that could be the title: with letters, not a vote count; in
    -- an archive copy only inside the copied page, the longest first.
    local heads = {}
    for _, h in ipairs(doc.h1) do
        local inside = not archive
        local p = h.parent
        while p and not inside do
            if p == start then inside = true end
            p = p.parent
        end
        local text = plainText(h)
        if inside and #text >= 4 and find(text, "%a%a") then heads[#heads + 1] = text end
    end
    if archive then table.sort(heads, function(x, y) return #x > #y end) end
    local h1 = heads[1]
    local function text(s)
        if not s then return nil end
        s = decode(s)
        return latin1 and fromLatin1(s) or s
    end
    local siteName = not archive and text(m["og:site_name"]) or nil
    local og = not archive and m["og:title"] and oneLine(text(m["og:title"]), M.MAX_TITLE_BYTES) or nil
    local titleTag = doc.title and oneLine(text(doc.title), M.MAX_TITLE_BYTES) or nil
    if og == "" then og = nil end
    if titleTag == "" then titleTag = nil end
    og = og and stripSuffix(og, siteName, host, h1)
    titleTag = titleTag and stripSuffix(titleTag, siteName, host, h1)
    local function headed(t)
        for _, h in ipairs(heads) do
            if squash(h) == squash(t) then return true end
        end
        return false
    end
    local title
    if archive then title = h1 or titleTag
    elseif og and headed(og) then title = og
    elseif titleTag and headed(titleTag) then title = titleTag
    else title = og or titleTag or h1 end
    -- "Site | Title": a leading site name.
    if title then
        for _, sep in ipairs(SEPARATORS) do
            local i = find(title, sep, 1, true)
            if i then
                local first = squash(sub(title, 1, i - 1))
                if first ~= "" and (first == squash(siteName) or first == host) and #title - i > 10 then
                    title = trim(sub(title, i + #sep))
                    break
                end
            end
        end
    end
    -- "Name | keywords, keywords | Site" whose first part is the heading.
    if title and h1 then
        for _, sep in ipairs(SEPARATORS) do
            local i = find(title, sep, 1, true)
            if i and squash(sub(title, 1, i - 1)) == squash(h1) then title = trim(sub(title, 1, i - 1)) break end
        end
    end
    title = fixUtf8(oneLine(title or "", M.MAX_TITLE_BYTES))

    -- A byline element, for the author: first one marked as the author's
    -- name, else one called a byline or author, else one reading "By Name".
    local function byline(n, keys, depth)
        if depth > 60 then return end
        for i = 1, #n do
            if ctx.byline then return end
            local c = n[i]
            if type(c) == "table" and not c.kill and c.strong ~= "comments" then
                if keys == "by" then
                    -- A short element reading "By Name".
                    local t = (c.rt or 0) >= 5 and (c.rt or 0) <= 60 and plainText(c)
                    local name = t and match(t, "^[Bb][Yy]%s+(%u[^,|·•]-)%s*$")
                    if name and #name >= 4 and not find(name, "%d") then ctx.byline = name return end
                elseif c.attrs then
                    local a = attrs(c)
                    local k = lower((a.class or "") .. " " .. (a.rel or "") .. " " .. (a.itemprop or ""))
                    if words(k, keys) then
                        local t = gsub(plainText(c), "^[Bb][Yy]:?%s+", "")
                        local low = lower(t)
                        if #t >= 4 and #t <= 60 and find(t, "%a%a") and not find(t, "%d")
                            and select(2, gsub(t, "%S+", "")) <= 5 and not find(low, " is ") and not find(low, " writes ")
                            and not find(low, "^posted") and not find(low, "^published") and not find(low, "^on ")
                            and not find(low, "^home") then
                            ctx.byline = t
                            return
                        end
                    end
                end
                byline(c, keys, depth + 1)
            end
        end
    end
    byline(start, STRONG_BYLINE, 0)
    if not ctx.byline then byline(start, { "byline", "author" }, 0) end
    if not ctx.byline then byline(start, "by", 0) end
    local author = findAuthor(doc, ctx)
    if author then
        author = fixUtf8(oneLine(text(author), M.MAX_TITLE_BYTES))
        author = gsub(author, "^[Bb][Yy]:?%s+", "")
        if author == "" then author = nil end
    end

    -- Write.
    local w = newWriter(ctx)
    for _, c in ipairs(chosen) do
        if BLOCK[c.tag] or c.hasBlock or c.tag == "#root" then
            flush(w)
            if c.tag == "#root" or c == start then blockContext(c, w) else emitBlock(c, w) end
        else
            inline({ c, tag = "#run" }, w, 0, false)
        end
    end
    flush(w)
    local blocks = trimBlocks(w.blocks, title)
    local htmlParts, textParts = {}, {}
    for i, b in ipairs(blocks) do
        htmlParts[i], textParts[i] = b.html, b.text
    end
    local body = fixUtf8(concat(htmlParts, "\n"))
    local n = countWords(concat(textParts, " "))
    -- Many headings with little under each: a list of posts.
    local textBytes, headings = 0, 0
    for _, b in ipairs(blocks) do
        textBytes = textBytes + #b.text
        if b.tag == "h" then headings = headings + 1 end
    end
    if n >= M.MIN_WORDS and headings >= 5 and textBytes < 400 * headings then
        return nil, "this page is a list of articles, not one article"
    end
    if n < M.MIN_WORDS then return nil, failure(doc, html) end
    -- A short teaser with a paywall or a bot check around it.
    if n < 600 then
        local text = visible(doc)
        if words(text, CAPTCHA_MARKS, true) and words(lower(html), CAPTCHA_HTML, true) then
            return nil, "this page is a bot check (CAPTCHA), not the article"
        end
        if words(text, TEASER_MARKS, true) then return nil, "this page is behind a paywall" end
    end
    return { title = title ~= "" and title or "Untitled", author = author, html = body, words = n }
end

-- The article in a web page: { title, author (or nil), html, words }, or nil
-- and a short reason. url is the page's own address (for an archive copy,
-- the address of the original page): relative links are made absolute
-- against it.
function M.extract(html, url)
    if type(html) ~= "string" or html == "" then return nil, "the page was empty" end
    local ok, result, reason = pcall(run, html, url)
    if not ok then return nil, "could not read this page" end
    return result, reason
end

return M
