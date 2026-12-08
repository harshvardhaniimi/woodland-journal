-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Reader mode without KOReader: small made-up pages for the shapes the
-- extractor must handle (ordinary sites, archive.ph and Wayback copies,
-- <br>-separated text), titles, links, refusals, hostile input and text.
-- Usage: luajit test_readable.lua <repo-dir>
local root = arg[1]
package.path = root .. "/woodland.koplugin/?.lua;" .. package.path

local n, failures = 0, 0
local function check(label, ok)
    n = n + 1
    if not ok then failures = failures + 1; print("FAIL", label) end
end

local R = require("woodland_journal/readable")
local Feeds = require("woodland_journal/feeds")

local function has(s, needle) return s ~= nil and s:find(needle, 1, true) ~= nil end

-- Prose: n distinct sentences, so that each fixture has real paragraphs.
local function prose(tag, count)
    local words = { "river", "lantern", "harvest", "orchard", "meadow", "pebble", "compass", "thistle", "ember", "willow" }
    local out = {}
    for i = 1, count do
        out[#out + 1] = string.format("The %s near the %s shows %s %d, and the %s keeps its quiet, patient shape.",
            words[i % 10 + 1], words[(i * 3) % 10 + 1], tag, i, words[(i * 7) % 10 + 1])
    end
    return table.concat(out, " ")
end

-- Safe output: nothing cleanHtml would have to remove, well nested.
local function safe(html)
    local low = html:lower()
    for _, bad in ipairs{ "<script", "<style", "<iframe", "<form", "<input", "<button", "<img", "<svg", "<object",
            "javascript:", " on%a+%s*=", " style%s*=", "<!--", "<meta", "<link" } do
        if low:find(bad) then return false end
    end
    local stack = {}
    for close, tag, selfClose in html:gmatch("<(/?)(%a%w*)[^>]-(/?)>") do
        if selfClose == "/" then
            -- void
        elseif close == "" then
            stack[#stack + 1] = tag
        else
            if stack[#stack] ~= tag then return false end
            stack[#stack] = nil
        end
    end
    return #stack == 0 and Feeds.cleanHtml(html) == html
end

-- An ordinary article page with its usual surroundings.
local page = [[<!DOCTYPE html><html><head><meta charset="utf-8">
<title>Notes on Rivers | The Atlantic</title>
<meta property="og:site_name" content="The Atlantic">
<meta name="author" content="Asha Rao">
<script>var x = "<p>not text</p>";</script><style>p { color: red }</style>
</head><body onload="go()">
<header class="site-header"><nav><ul><li><a href="/">Home</a></li><li><a href="/about">About us</a></li></ul></nav></header>
<div class="cookie-banner">We use cookies to improve your experience on this site. Accept all cookies to continue browsing.</div>
<main><article class="post">
<h1>Notes on Rivers</h1>
<p class="byline">By Asha Rao</p>
<div class="share-bar"><a href="https://twitter.com/x">Share on Twitter</a> <a href="https://facebook.com/x">Facebook</a></div>
<p onclick="evil()" style="color:red">]] .. prose("first", 6) .. [[ See <a href="../archive/2020/rivers.html">the older piece</a>
and <a href="javascript:alert(1)">this trick</a> and <a href="#note-1">a note</a>.</p>
<h3>Where they go</h3>
<p>]] .. prose("second", 6) .. [[ <em>Really</em> <strong>so</strong>.</p>
<iframe src="https://ads.example/x"></iframe>
<form action="/subscribe"><input name="email"><button>Go</button></form>
<ul><li>]] .. prose("item", 2) .. [[</li><li>Second item of the list</li></ul>
<blockquote><p>]] .. prose("quote", 2) .. [[</p></blockquote>
<pre>  line one
    line two &lt;kept&gt;</pre>
<p>]] .. prose("third", 5) .. [[</p>
<div class="newsletter-signup"><h3>Get our newsletter</h3><p>Sign up for our weekly newsletter with the best stories, delivered to your inbox every Sunday morning.</p></div>
<h2>Related</h2>
<ul><li><a href="/a">Another story about rivers</a></li><li><a href="/b">And one about lakes</a></li></ul>
</article>
<aside class="sidebar"><h3>Most popular</h3><p>]] .. prose("sidebar", 2) .. [[</p></aside>
<section id="comments"><h2>Comments</h2><div class="comment"><p>]] .. prose("comment", 12) .. [[</p></div></section>
</main>
<footer class="site-footer"><p>Copyright 2026 The Example Company. All rights reserved. Terms of use and privacy policy apply.</p></footer>
</body></html>]]

local a, why = R.extract(page, "https://www.theatlantic.com/ideas/2026/12/rivers/123/")
check("ordinary article extracted", a ~= nil)
a = a or { html = "", title = "", words = 0 }
check("title without the site name", a.title == "Notes on Rivers")
check("author from meta", a.author == "Asha Rao")
check("article text kept", has(a.html, "shows first 1,") and has(a.html, "shows third 5,") and has(a.html, "shows quote 2,"))
check("navigation, cookie banner, share bar dropped", not has(a.html, "Home") and not has(a.html, "cookies")
    and not has(a.html, "Share on Twitter"))
check("newsletter, related, sidebar, comments, footer dropped", not has(a.html, "newsletter")
    and not has(a.html, "Another story") and not has(a.html, "sidebar") and not has(a.html, "comment")
    and not has(a.html, "Copyright"))
check("heading repeating the title dropped, byline dropped", not has(a.html, "Notes on Rivers") and not has(a.html, "By Asha"))
check("h3 kept", has(a.html, "<h3>Where they go</h3>"))
check("relative link made absolute", has(a.html, '<a href="https://www.theatlantic.com/ideas/2026/12/rivers/archive/2020/rivers.html">the older piece</a>'))
check("javascript and fragment links reduced to text", has(a.html, "and this trick and a note.") and not has(a.html:lower(), "javascript"))
check("emphasis, list, quote, pre", has(a.html, "<em>Really</em> <strong>so</strong>") and has(a.html, "<li>Second item of the list</li>")
    and has(a.html, "<blockquote><p>") and has(a.html, "<pre>  line one\n    line two &lt;kept&gt;</pre>"))
check("no scripts, styles, frames, forms or handlers", safe(a.html) and not has(a.html, "not text"))
check("word count", a.words > 200 and a.words < 400)

-- <br><br> paragraphs in a layout table (paulgraham.com).
local pg = [[<html><head><title>Taste for Makers</title></head><body><table width="100%"><tr>
<td><img src="/nav.gif"><a href="/index.html">Home</a></td><td><font size="2" face="verdana">February 2002<br><br>]] ..
    prose("pg-one", 5) .. "<br><br>" .. prose("pg-two", 5) .. "<br>\n<br>" .. prose("pg-three", 5) ..
    [[<br>A line with one break<br>after it.<br><br></font></td></tr></table></body></html>]]
a = R.extract(pg, "https://paulgraham.com/taste.html")
check("br-separated text read", a ~= nil and a.title == "Taste for Makers")
if a then
    local paragraphs = select(2, a.html:gsub("<p>", ""))
    check("double breaks become paragraphs", paragraphs == 4 and has(a.html, "<p>The") and not has(a.html, "<br/><br/>"))
    check("single break kept", has(a.html, "A line with one break<br/>after it."))
    check("layout cell with links left out", not has(a.html, "Home"))
end

-- Text in plain <div>s and table cells, no <p> at all.
local divs = "<html><body><div id='x'><div>" .. prose("div-one", 6) .. "</div><div>" .. prose("div-two", 6) ..
    "</div></div><table><tr><td>" .. prose("cell", 6) .. "</td></tr></table></body></html>"
a = R.extract(divs, "https://example.org/divs")
check("text in divs and cells", a ~= nil and has(a.html, "<p>The") and has(a.html, "div-two 6") and has(a.html, "cell 6"))

-- An archive.ph copy: archive chrome around <div id="CONTENT">, inline
-- styles, no <p>, links through archive.ph/o/.
local archive = [[<!DOCTYPE html><html><head><meta property="og:site_name" content="archive.ph"/>
<meta property="og:title" content="Long Read About Lanterns - The N&#x2026;"/>
<title>Long Read About Lanterns - The Newspaper</title></head><body>
<div id="HEADER" style="display:table"><form action="https://archive.ph/search/"><input name="q"/></form>
<div>archived 18 Nov 2026 22:40:37 UTC</div><a href="https://archive.ph/">all snapshots from host www.example.com</a>
<textarea id="SHARE_HTMLCODE">&lt;a href=&quot;http://archive.today/x&quot;&gt;</textarea></div>
<div id="SOLID"><div id="CONTENT" style="background-color:white;position:relative">
<div class="html1" style="position:relative"><div style="font-family:serif;font-size:16px">
<div style="display:block"><a href="https://archive.ph/o/AbCd/https://www.example.com/section">Section</a></div>
<div style="display:block"><h1 style="font-size:40px">Long Read About Lanterns</h1></div>
<div style="display:none">Hidden subscribe box with a long call to action that nobody can see on the page.</div>
<div aria-hidden="true"><span>Credit...</span><span>Some Photographer</span></div>
<section name="articleBody" style="display:block"><div style="margin:0"><div style="margin:0">]] .. prose("arch-one", 5) ..
    [[ <a href="https://archive.ph/o/AbCd/https://www.example.com/source%23part" style="color:blue">a source</a>.</div>
<div style="margin:0">]] .. prose("arch-two", 5) .. [[</div></div><div style="margin:0"><div style="margin:0">]] ..
    prose("arch-three", 5) .. [[</div></div></section>
</div></div></div></div>
<div id="FOOTER">archive.ph is a time capsule for web pages. Contact us with any questions about this archive.</div>
</body></html>]]
a, why = R.extract(archive, "https://www.example.com/2026/11/lanterns.html")
check("archive.ph copy extracted", a ~= nil)
a = a or { html = "", title = "" }
check("archive title from the copied page", a.title == "Long Read About Lanterns")
check("archive chrome dropped", not has(a.html, "archived 18 Nov") and not has(a.html, "time capsule")
    and not has(a.html, "snapshots") and not has(a.html, "archive.today") and not has(a.html, "Hidden subscribe"))
check("archive text kept as paragraphs", has(a.html, "<p>The") and has(a.html, "arch-one 1,") and has(a.html, "arch-three 5,"))
check("archive.ph links point at the original", has(a.html, '<a href="https://www.example.com/source#part">a source</a>'))
check("archive output safe", safe(a.html))

-- A Wayback copy: relative links resolve against the original address.
local wayback = [[<html><head><title>Lantern Notes - Ember Blog</title><base href="https://web.archive.org/web/2024/https://ember.example/"></head>
<body><article><p>]] .. prose("wb", 8) .. [[ Links: <a href="/posts/one">root</a>, <a href="two.html">sibling</a>,
<a href="../three/">parent</a>, <a href="./four?x=1&amp;y=2">dot</a>, <a href="?page=2">query</a>,
<a href="//cdn.example/five">scheme-relative</a>, <a href="/web/20240101000000/https://other.example/six">wayback</a>,
<a href="https://web.archive.org/web/20240101000000id_/http://other.example/seven">wayback absolute</a>,
<a href="mailto:x@example.com">mail</a>, <a href="ftp://example.com/f">ftp</a>.</p></article></body></html>]]
a = R.extract(wayback, "https://ember.example/blog/2024/lanterns/index.html")
check("wayback copy extracted", a ~= nil)
a = a or { html = "" }
check("root-relative link", has(a.html, 'href="https://ember.example/posts/one"'))
check("sibling link", has(a.html, 'href="https://ember.example/blog/2024/lanterns/two.html"'))
check("parent link", has(a.html, 'href="https://ember.example/blog/2024/three/"'))
check("dot link with query", has(a.html, 'href="https://ember.example/blog/2024/lanterns/four?x=1&amp;y=2"'))
check("query link", has(a.html, 'href="https://ember.example/blog/2024/lanterns/index.html?page=2"'))
check("scheme-relative link", has(a.html, 'href="https://cdn.example/five"'))
check("wayback links unwrapped", has(a.html, 'href="https://other.example/six"') and has(a.html, 'href="http://other.example/seven"'))
check("mail and ftp links reduced to text", has(a.html, "mail, ftp.") and not has(a.html, "mailto") and not has(a.html, "ftp:"))
check("never web.archive.org", not has(a.html, "web.archive.org"))

-- Titles.
local function titled(title, url, extra)
    local html = "<html><head><title>" .. title .. "</title>" .. (extra or "") .. "</head><body><p>" ..
        prose("t", 10) .. "</p></body></html>"
    local r = R.extract(html, url)
    return r and r.title
end
check("suffix with a pipe", titled("Why Lanterns Glow | The Atlantic", "https://www.theatlantic.com/x") == "Why Lanterns Glow")
check("suffix matching the host", titled("India is on the Move - Marginal REVOLUTION", "https://marginalrevolution.com/x") == "India is on the Move")
check("suffix matching og:site_name", titled("Don’t solve problems — LessWrong", "https://www.lesswrong.com/posts/x") == "Don’t solve problems")
check("part of the title kept", titled("Why I believe AI can think - Part 1 of 3", "https://blog.example.com/p/x") == "Why I believe AI can think - Part 1 of 3")
check("og:title preferred", titled("Ignored | Site", "https://a.example/x", '<meta property="og:title" content="The Real Title">') == "The Real Title")
check("title entities decoded", titled("Rock &amp; Roll &#8212; Notes", "https://rock.example/x") == "Rock & Roll — Notes")

-- Pages that are not the article.
local stub = [[<html><head><title>Subscribe to read | The Daily</title></head><body><nav><a href="/">Home</a></nav>
<h1>A Big Story</h1><p>The first two lines of a big story appear here for everyone to read.</p>
<div class="paywall"><p>Subscribe to continue reading. Already a subscriber? Log in.</p></div></body></html>]]
local r, reason = R.extract(stub, "https://daily.example/story")
check("paywall stub refused", r == nil and reason == "this page is behind a paywall")
local teaser = "<html><body><article><p>" .. prose("teaser", 14) ..
    "</p><p>This post is for paid subscribers. Keep reading with a 7-day free trial.</p></article></body></html>"
r, reason = R.extract(teaser, "https://x.substack.com/p/y")
check("paid-post teaser refused", r == nil and reason == "this page is behind a paywall")
r, reason = R.extract([[<html><head><title>Just a moment...</title></head><body><div id="challenge">
<p>Verifying you are human. This may take a few seconds.</p><noscript>Enable JavaScript and cookies to continue</noscript></div></body></html>]], "https://a.example/")
check("bot check refused", r == nil and reason:find("bot check", 1, true) ~= nil)
r, reason = R.extract("<html><body><h1>Members</h1><p>Please log in to continue.</p><form><input></form></body></html>", "https://a.example/")
check("login page refused", r == nil and reason == "this page asks for a login")
r, reason = R.extract("<html><body><p>Short note of a few words only.</p></body></html>", "https://a.example/")
check("too short refused", r == nil and reason == "no article text found")
r, reason = R.extract("\31\139\8\0\0\0\0\0" .. string.rep("\1\2\3\0", 300), "https://a.example/")
check("compressed bytes refused", r == nil and reason:find("not a web page", 1, true) ~= nil)
check("empty and nil refused", R.extract("", "https://a.example/") == nil and R.extract(nil) == nil)
local listing = { "<html><body><main>" }
for i = 1, 8 do
    listing[#listing + 1] = "<h2><a href='/p/" .. i .. "'>Issue " .. i .. ": a post</a></h2><p>" .. prose("post " .. i, 2) .. "</p>"
end
listing[#listing + 1] = "</main></body></html>"
r, reason = R.extract(table.concat(listing), "https://news.example/")
check("list of posts refused", r == nil and reason == "this page is a list of articles, not one article")
-- React pages keep the article in a hidden div until a script moves it;
-- a comments section longer than the post is still dropped.
local react = [[<html><body><div hidden=""></div><div hidden id="S:0"><div class="PostsPage-postContent commentOnSelection">
<p>]] .. prose("react", 8) .. [[</p></div><div class="CommentsListSection-root"><p>]] .. prose("reply", 30) ..
    [[</p></div></div></body></html>]]
a = R.extract(react, "https://www.lesswrong.com/posts/x")
check("hidden React content read, comments dropped", a ~= nil and has(a.html, "react 8,") and not has(a.html, "reply"))

-- Tables: a data table stays a table, without attributes.
local tbl = "<html><body><article><p>" .. prose("tbl", 8) .. [[</p><table class="x" border="1"><tr><th>Year</th><th>Count</th></tr>
<tr><td>2024</td><td>12</td></tr><tr><td>2025</td><td>15</td></tr></table></article></body></html>]]
a = R.extract(tbl, "https://a.example/t")
check("data table kept simply", a ~= nil and has(a.html, "<table><tr><th>Year</th><th>Count</th></tr><tr><td>2024</td><td>12</td></tr>"))

-- Entities and UTF-8 (Devanagari) survive.
local hindi = "हिन्दी में एक लंबा वाक्य जो पढ़ने के लिए यहाँ लिखा गया है।"
local text = [[<html><head><meta charset="utf-8"><title>भारत की नदियाँ</title></head><body><article><p>]] ..
    string.rep(hindi .. " ", 20) .. [[</p><p>Entities: &amp; &lt;script&gt; &quot;q&quot; &#8212; &#x2014; &mdash; &nbsp;x &#2344;&#x92E; &eacute;
&#0; &#xD800; &#x110000; &bogus; caf&eacute; — Ünïcödé “quotes”.</p></article></body></html>]]
a = R.extract(text, "https://hi.example/nadi")
check("Devanagari article extracted", a ~= nil and a.title == "भारत की नदियाँ")
a = a or { html = "", words = 0 }
check("Devanagari text intact", has(a.html, hindi))
check("Devanagari words counted", a.words >= 20 * 13)
check("entities decoded and re-escaped", has(a.html, "Entities: &amp; &lt;script&gt; &quot;q&quot; — — — x नम é"))
check("bad numeric entities replaced, unknown kept", has(a.html, "\239\191\189 \239\191\189 &amp;bogus; café — Ünïcödé “quotes”."))
check("no NUL or raw script", not a.html:find("%z") and not has(a.html, "<script"))
local bad = "<html><body><p>" .. prose("bytes", 12) .. " broken \255\254 bytes</p></body></html>"
a = R.extract(bad, "https://a.example/")
check("invalid UTF-8 replaced", a ~= nil and has(a.html, "broken \239\191\189\239\191\189 bytes"))
local latin = '<html><head><meta charset="iso-8859-1"><title>Caf\233</title></head><body><p>' .. prose("latin", 12) ..
    " na\239ve caf\233 \147quoted\148</p></body></html>"
a = R.extract(latin, "https://a.example/")
check("Latin-1 page read as Latin-1", a ~= nil and a.title == "Café" and has(a.html, "naïve café “quoted”"))

-- Hostile input: every case must finish quickly and not throw.
local function timed(label, html)
    local t0 = os.clock()
    local ok, res, why = pcall(R.extract, html, "https://h.example/")
    local dt = os.clock() - t0
    check(label .. " (" .. string.format("%.3f", dt) .. " s)", ok and dt < 1.0)
    return res, why, dt
end
timed("100k unclosed tags", string.rep("<div><span><b>", 100000))
timed("100k unclosed quotes", string.rep('<a href="x', 100000))
timed("100k unclosed single quotes", string.rep("<a title='x ", 100000))
timed("deeply nested divs", string.rep("<div>", 60000) .. prose("deep", 20) .. string.rep("</div>", 60000))
timed("100k stray end tags", "<div><p>" .. prose("stray", 12) .. "</p>" .. string.rep("</span></li></td>", 100000) .. "</div>")
timed("3 MiB single line", string.rep("word ", 3 * 1024 * 1024 / 5))
timed("3 MiB of entities", string.rep("&amp;&#x41;&bogus", 200000))
timed("3 MiB of less-than signs", string.rep("< <<a <!", 400000))
timed("unclosed comment", "<p>" .. prose("c", 12) .. "</p><!--" .. string.rep("x", 2000000))
timed("unclosed script", "<p>" .. prose("s", 12) .. "</p><script>" .. string.rep("var x = '<p>';", 200000))
timed("unclosed attribute run", "<div " .. string.rep("a=b ", 700000))
local big, bigWhy = timed("too many elements", string.rep("<i>x</i>", 400000))
check("too many elements refused with a reason", big == nil and bigWhy == "this page is too large to read")
local long = "<html><body><p>" .. string.rep(prose("long", 10) .. " ", 40000) .. "</p></body></html>"
check("long input is cut to MAX_BYTES", #long > R.MAX_BYTES)
local cut = timed("over-long page", long)
check("over-long page still read", cut ~= nil and #cut.html <= R.MAX_OUTPUT_BYTES + 4096)
check("limits are named", R.MAX_BYTES == 3 * 1024 * 1024 and R.MAX_NODES > 0 and R.MAX_DEPTH > 0 and R.MIN_WORDS > 0)

print(string.format("%s readable: %d checks, %d failures", failures == 0 and "PASS" or "FAIL", n, failures))
os.exit(failures == 0 and 0 or 1)
