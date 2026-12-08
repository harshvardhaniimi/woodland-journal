-- The feeds page and Are.na notes without KOReader: feed addresses, RSS and
-- Atom parsing, article files, the saved list, the note queue and the block
-- text. Network code is exercised in KOReader's desktop build, not here.
-- Usage: luajit test_feeds.lua <repo-dir>
local root = arg[1]
package.path = root .. "/woodland.koplugin/?.lua;" .. package.path

-- Stand-ins: JSON that round-trips through memory, and files in memory.
local blobs, files = {}, {}
package.preload["dkjson"] = function()
    local function copy(v)
        if type(v) ~= "table" then return v end
        local t = {}
        for k, x in pairs(v) do t[k] = copy(x) end
        return t
    end
    return {
        encode = function(v) blobs[#blobs+1] = copy(v); return "json:" .. #blobs end,
        decode = function(s) return copy(blobs[tonumber(tostring(s):match("^json:(%d+)$"))]) end,
    }
end
package.preload["datastorage"] = function() return { getSettingsDir = function() return "/kobo/settings" end } end
package.preload["util"] = function() return { makePath = function() end } end
local real_open, real_rename = io.open, os.rename
io.open = function(path, mode)
    if path:sub(1, 6) ~= "/kobo/" then return real_open(path, mode) end
    if mode and mode:find("w") then
        local parts = {}
        return { write = function(self, data) parts[#parts+1] = data; return self end,
            flush = function() return true end,
            close = function() files[path] = table.concat(parts); return true end }
    end
    if not files[path] then return nil end
    return { read = function() return files[path] end, close = function() return true end }
end
os.rename = function(a, b)
    if a:sub(1, 6) ~= "/kobo/" then return real_rename(a, b) end
    files[b], files[a] = files[a], nil
    return true
end

local n, failures = 0, 0
local function check(label, ok)
    n = n + 1
    if not ok then failures = failures + 1; print("FAIL", label) end
end

local Net = require("woodland_journal/net")
local Feeds = require("woodland_journal/feeds")
local Arena = require("woodland_journal/arena")

-- Addresses: https only, plain shape.
check("plain https address", Net.wellFormed("https://www.lesswrong.com/feed.xml?view=rss&karmaThreshold=2"))
for _, bad in ipairs{ "http://example.com/feed", "https://example.com", "https://user@example.com/x", "https://example.com:8443/x",
        "https://example.com/a b", "https://example.com/a\nb", "https://example.com/../x", "https://localhost/x",
        "https://example.com/x#y", "file:///etc/passwd", "https://0xc0.0xa8.0x1.0xfe/", "https://192.168.1.1/", "https://router.local1/", "https://" .. string.rep("a", 1100) .. ".com/", 7, nil } do
    check("refused address " .. tostring(bad):sub(1, 30), not Net.wellFormed(bad))
end
check("host", Net.host("https://WWW.Example.com/x") == "www.example.com")
check("https added", Feeds.normaliseUrl("  www.lesswrong.com/feed.xml ") == "https://www.lesswrong.com/feed.xml")
check("path added, host lowered", Feeds.normaliseUrl("HTTPS://Example.COM") == "https://example.com/")
check("http refused with a reason", select(2, Feeds.normaliseUrl("http://example.com/feed")) ~= nil
    and Feeds.normaliseUrl("http://example.com/feed") == nil)
check("nonsense refused", Feeds.normaliseUrl("not a feed") == nil and Feeds.normaliseUrl("") == nil)

-- The feed list.
local list = {}
local lw = Feeds.add(list, "www.lesswrong.com/feed.xml")
check("feed added with host as name", lw and lw.id == "lesswrong-com" and lw.name == "lesswrong.com" and not lw.named)
check("duplicate refused", Feeds.add(list, "https://www.lesswrong.com/feed.xml") == nil and #list == 1)
local named = Feeds.add(list, "https://example.org/atom.xml", "My  Blog")
check("named feed", named.id == "my-blog" and named.named)
check("id made unique", Feeds.add(list, "https://example.net/rss", "My Blog").id == "my-blog-2")
check("list saved and read back", Feeds.saveList(list) and #Feeds.list() == 3 and Feeds.list()[1].url == lw.url)
check("refresh stays on the feeds' hosts", Feeds.allowedUrl("https://lesswrong.com/other", list)
    and Feeds.allowedUrl("https://www.example.org/x", list)
    and not Feeds.allowedUrl("https://evil.example/feed.xml", list)
    and not Feeds.allowedUrl("http://www.lesswrong.com/feed.xml", list))

-- RSS.
local rss = [==[<?xml version="1.0" encoding="UTF-8"?><rss xmlns:dc="http://purl.org/dc/elements/1.1/" version="2.0"><channel>
<title><![CDATA[Test & Feed]]></title><link>https://example.com</link>
<item><title><![CDATA[First <b>post</b>]]></title><description><![CDATA[<p onclick="x()" style="color:red">Hello <a href="javascript:alert(1)">link</a></p><script>bad()</script><img src="https://x/y.png"/><iframe src="https://x"></iframe><p>Second para</p>]]></description><link>https://example.com/posts/1?a=1&amp;b=2</link><guid isPermaLink="false">id-1</guid><dc:creator>Asha</dc:creator><pubDate>Mon, 07 Dec 2026 18:36:06 GMT</pubDate></item>
<item><title>Older</title><description>Plain text only.

Two paragraphs.</description><link>http://example.com/insecure</link><guid>id-0</guid><pubDate>Sun, 06 Dec 2026 08:00:00 GMT</pubDate></item>
<item><title>Twice</title><description>x</description><guid>id-1</guid></item>
<item><description></description></item>
</channel></rss>]==]
local parsed = Feeds.parse(rss)
check("feed title", parsed.title == "Test & Feed")
check("duplicates and empty items dropped", #parsed.articles == 2)
local first, older = parsed.articles[1], parsed.articles[2]
check("title without tags", first.title == "First post" and first.author == "Asha")
check("link decoded", first.url == "https://example.com/posts/1?a=1&b=2")
check("http link not kept", older.url == nil)
check("dates", Feeds.day(first.date) == "7 Dec 2026" and Feeds.day(older.date) == "6 Dec 2026" and first.date > older.date)
check("stable keys", first.key == Feeds.key("id-1") and first.key:match("^%x+$") and #first.key == 16 and first.key ~= older.key)
check("more dates", Feeds.day(Feeds.parseDate("2026-01-31T23:59:59+05:30")) == "31 Jan 2026"
    and Feeds.day(Feeds.parseDate("2024-02-29")) == "29 Feb 2024" and Feeds.parseDate("yesterday") == nil
    and Feeds.parseDate("1970-01-01T00:00:00Z") == 0)

-- Atom.
local atom = [==[<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Atom Blog</title>
<entry><title>Only entry</title><id>tag:example.org,2026:1</id><updated>2026-11-30T10:00:00Z</updated>
<link rel="self" href="https://example.org/self"/><link rel="alternate" href="https://example.org/posts/only"/>
<author><name>Ravi</name></author><content type="html">&lt;p&gt;Body &amp;amp; more&lt;/p&gt;</content></entry></feed>]==]
local a = Feeds.parse(atom)
check("atom entry", a.title == "Atom Blog" and #a.articles == 1 and a.articles[1].url == "https://example.org/posts/only"
    and a.articles[1].author == "Ravi" and Feeds.day(a.articles[1].date) == "30 Nov 2026"
    and a.articles[1].html == "<p>Body &amp; more</p>")
check("not a feed", not pcall(Feeds.parse, "<html>Blocked</html>"))
check("entity declarations refused", not pcall(Feeds.parse, '<!DOCTYPE x [<!ENTITY a "b">]><rss/>'))
local many = { "<rss><channel>" }
for i = 1, 300 do many[#many+1] = "<item><title>t" .. i .. "</title><guid>g" .. i .. "</guid></item>" end
many[#many+1] = "</channel></rss>"
check("item limit", #Feeds.parse(table.concat(many)).articles == Feeds.FEED_MAX_ITEMS)

-- Article files.
local html = Feeds.articleHtml(first, "Test & Feed")
check("scripts, frames, images, handlers and styles removed", not html:find("script", 1, true) and not html:find("iframe", 1, true)
    and not html:find("<img", 1, true) and not html:find("onclick", 1, true) and not html:find("style=", 1, true)
    and not html:lower():find("javascript:", 1, true))
check("text kept", html:find("Hello", 1, true) and html:find("<p>Second para</p>", 1, true))
check("heading and facts", html:find("<h1>First post</h1>", 1, true) and html:find("Asha · Test &amp; Feed · 7 Dec 2026", 1, true)
    and html:find('href="https://example.com/posts/1?a=1&amp;b=2"', 1, true))
local plain = Feeds.articleHtml(older, "F")
check("plain text becomes paragraphs", plain:find("<p>Plain text only.</p><p>Two paragraphs.</p>", 1, true) ~= nil)
check("title escaped", Feeds.articleHtml({ title="a <b> & c", html="x" }):find("<h1>a &lt;b&gt; &amp; c</h1>", 1, true) ~= nil)
check("article paths recognised", select(2, Feeds.isArticle("/kobo/settings/simpleui/woodland-feeds/articles/my-blog/00ff00ff00ff00ff.html")) == "00ff00ff00ff00ff"
    and Feeds.isArticle("/kobo/books/Some Book.epub") == nil and Feeds.isArticle(nil) == nil
    and Feeds.isArticle("/x/woodland-feeds/articles/../../secret.html") == nil)

-- Merging a refresh into the saved list.
local saved = { { key="k1", title="One", date=100, opened=true }, { key="k2", title="Two", date=50 } }
local merged, fresh, dropped = Feeds.merge(saved, { { key="k3", title="Three", date=200, html="x" }, { key="k1", title="One again", date=100 } })
check("newest first, opened kept, new found", #merged == 3 and merged[1].key == "k3" and merged[2].key == "k1"
    and merged[2].opened == true and merged[2].title == "One again" and merged[3].key == "k2" and #fresh == 1 and fresh[1].key == "k3"
    and #dropped == 0 and merged[1].html == nil)
local long = {}
for i = 1, Feeds.KEEP_ARTICLES + 5 do long[i] = { key="x" .. i, title="t", date=1000 - i } end
merged, fresh, dropped = Feeds.merge(long, {})
check("oldest dropped beyond the limit", #merged == Feeds.KEEP_ARTICLES and #dropped == 5 and merged[#merged].key == "x" .. Feeds.KEEP_ARTICLES)
local index = { feeds={ ["lesswrong-com"]={ articles={ { key="aa", title="A", date=5 }, { key="zz/..", title="bad" } } },
    ["my-blog"]={ articles={ { key="bb", title="B", date=9, opened=true } } } } }
local all = Feeds.articles(Feeds.list(), index)
check("all feeds, newest first, bad keys skipped", #all == 2 and all[1].key == "bb" and all[1].feed_name == "My Blog" and all[1].opened
    and all[2].feed_id == "lesswrong-com")
check("one feed", #Feeds.articles(Feeds.list(), index, "my-blog") == 1)

-- Are.na settings.
check("channel from address", Arena.parseChannel("https://www.are.na/harsh/kobo-notes-abc123/") == "kobo-notes-abc123"
    and Arena.parseChannel(" kobo-notes ") == "kobo-notes" and Arena.parseChannel("12345") == "12345")
check("bad channel", Arena.parseChannel("two words") == nil and Arena.parseChannel("") == nil)
check("token", Arena.parseToken(" abcDEF123-_x ") == "abcDEF123-_x" and Arena.parseToken("short") == nil
    and Arena.parseToken("has\r\nInjected: header") == nil and Arena.parseToken(nil) == nil)
check("off until both are set", Arena.config() == nil)
Arena.saveConfig("https://www.are.na/harsh/kobo-notes", "token-1234567890")
check("config saved", Arena.config().channel == "kobo-notes" and Arena.config().token == "token-1234567890")

-- The queue.
local article = { id="lesswrong-com/aa", title="A [bracketed] title", url="https://www.lesswrong.com/posts/x/a", feed="LessWrong" }
local queue = Arena.queue()
local notes = {
    { drawer="lighten", text="First line\nsecond line", datetime="2026-12-07 23:40:12", chapter="Intro" },
    { text="a bookmark, not a highlight", datetime="2026-12-07 23:41:00" },
    { drawer="lighten", text="Another passage", datetime="2026-12-07 23:45:00", note="My thought" },
}
check("highlights queued, bookmarks not", Arena.capture(queue, article, notes) and #queue.items == 2 and #Arena.waiting(queue) == 2)
check("no change, no write", not Arena.capture(queue, article, notes))
Arena.saveQueue(queue)
local block = Arena.block(queue.items[1])
check("block text", block.title == "A [bracketed] title" and block.value ==
    "> First line\n> second line\n\n— [A \\[bracketed\\] title](https://www.lesswrong.com/posts/x/a)  \nLessWrong · Intro · highlighted 7 Dec 2026, 23:40")
check("note in block", Arena.block(queue.items[2]).value:find("> Another passage\n\nMy thought\n\n— ", 1, true) == 1)
-- A push that sent the first and failed on the second.
local left = Arena.apply({ done={ [queue.items[1].key]={ block_id=77, sig=queue.items[1].sig } }, error="offline" })
queue = Arena.queue()
check("sent recorded, the rest waits", left == 1 and queue.items[1].block_id == 77 and #Arena.waiting(queue) == 1
    and Arena.waiting(queue)[1].text == "Another passage")
-- A note added later to a sent highlight makes it wait again, as an update.
notes[1].note = "Added afterwards"
check("edited note waits again", Arena.capture(queue, article, notes) and #Arena.waiting(queue) == 2
    and Arena.waiting(queue)[1].block_id == 77 and Arena.waiting(queue)[1].note == "Added afterwards")
-- Deleting highlights: an unsent one leaves the queue, a sent one stays
-- (marked gone) so it is never sent again.
check("a deleted unsent highlight leaves the queue", Arena.capture(queue, article, { notes[1] }) and #queue.items == 1
    and queue.items[1].block_id == 77)
do
    local q = { items={} }
    Arena.capture(q, article, { notes[3] })
    check("with no highlights at all, unsent notes are kept", not Arena.capture(q, article, {}) and #q.items == 1)
end
check("a deleted sent highlight stays, marked gone", Arena.capture(queue, article, {}) and #queue.items == 1
    and queue.items[1].gone == true)
check("a highlight that comes back is not gone", Arena.capture(queue, article, { notes[1] }) and queue.items[1].gone == nil)
Arena.capture(queue, article, {})
-- Another article's entries are untouched.
check("other articles untouched", not Arena.capture(queue, { id="my-blog/bb", title="B" }, {}) and #queue.items == 1)
local big = Arena.queue()
big.items = {}
Arena.capture(big, article, { { drawer="x", text=string.rep("é", 10000), datetime="2026-01-01 00:00:00" } })
check("long highlights cut on a character", #big.items[1].text <= Arena.TEXT_MAX_BYTES + 3 and big.items[1].text:sub(-3) == "…"
    and not big.items[1].text:sub(1, -4):find("\195$"))
-- Old sent entries lose their text but stay known, so they are not re-sent.
do
    local kept = Arena.SENT_KEPT
    Arena.SENT_KEPT = 1
    local q2 = { items={} }
    local hs = { { drawer="x", text="one", datetime="2026-01-01 00:00:01" }, { drawer="x", text="two", datetime="2026-01-01 00:00:02" },
        { drawer="x", text="three", datetime="2026-01-01 00:00:03" } }
    Arena.capture(q2, article, hs)
    Arena.saveQueue(q2)
    local done = {}
    for i, e in ipairs(q2.items) do done[e.key] = { block_id=100 + i, sig=e.sig } end
    check("all sent", Arena.apply({ done=done }) == 0)
    q2 = Arena.queue()
    check("older sent entries are kept without text", #q2.items == 3 and q2.items[1].text == "" and q2.items[2].text == ""
        and q2.items[3].text == "three")
    check("and are not sent again", not Arena.capture(q2, article, hs) and #Arena.waiting(q2) == 0)
    hs[1].note = "now with a note"
    check("an edit fills one in again as an update", Arena.capture(q2, article, hs) and #Arena.waiting(q2) == 1
        and Arena.waiting(q2)[1].text == "one" and Arena.waiting(q2)[1].block_id == 101)
    -- A note Are.na refuses is set aside until it is edited.
    Arena.saveQueue(q2)
    local refused = Arena.waiting(q2)[1]
    check("refused note set aside", Arena.apply({ failed={ [refused.key]={ failed="Are.na answered 422", sig=refused.sig } } }) == 0)
    q2 = Arena.queue()
    hs[1].note = "edited again"
    check("until it is edited", Arena.capture(q2, article, hs) and #Arena.waiting(q2) == 1)
    Arena.SENT_KEPT = kept
    Arena.saveQueue({ items={} })
end
-- The background worker's lines, including a worker stopped part-way.
do
    local Sync
    package.preload["logger"] = function() return { warn=function() end, info=function() end } end
    Sync = require("woodland_journal/sync")
    local lines = { decode=function(s)
        local key, id = s:match('^item (%S+) (%d+)$')
        if key then return { key=key, outcome={ comment_id=tonumber(id), sig="s" } } end
        if s == "end" then return { sent=2 } end
        error("not json")
    end }
    local r = Sync.collect("item a 1\nitem b 2\nend\n", lines)
    check("worker lines collected", r.sent == 2 and r.done.a.comment_id == 1 and r.done.b.comment_id == 2 and r.error == nil)
    r = Sync.collect("item a 1\nitem b", lines)
    check("a stopped worker's finished notes are still recorded", r.sent == 1 and r.done.a ~= nil and r.done.b == nil)
end
check("when", Arena.when("2026-01-05 07:03:59") == "5 Jan 2026, 07:03" and Arena.when("soon") == nil)

-- Readings: the Are.na channel as a reading queue.
local Readings = require("woodland_journal/readings")
check("reading paths recognised", Readings.isArticle("/kobo/settings/simpleui/woodland-readings/articles/53915522.html") == "53915522"
    and Readings.isArticle("/kobo/settings/simpleui/woodland-readings/articles/../x.html") == nil
    and Readings.isArticle("/kobo/settings/simpleui/woodland-feeds/articles/a/00ff.html") == nil)
check("links cleaned", Readings.cleanUrl("http://Example.com/a/b?x=1#frag") == "https://example.com/a/b?x=1"
    and Readings.cleanUrl("https://example.com") == "https://example.com/"
    and Readings.cleanUrl("ftp://example.com/x") == nil and Readings.cleanUrl("https://exa mple.com/") == nil)
check("site name", Readings.site("https://www.theatlantic.com/x") == "theatlantic.com")
local page = { data={
    { id=101, type="Link", title="First  saved", created_at="2026-12-06T10:18:24Z", source={ url="https://www.example.com/one#top" } },
    { id=102, type="Text", title="A thought", created_at="2026-12-05T08:00:00Z", content={ html="<p>Words of my own</p>" } },
    { id=103, type="Image", title="A picture", source={ url="https://example.com/p.png" } },
    { id=104, type="Link", title="Odd", source={ url="https://exa mple.com/x" } },
    { id="not-a-number", type="Link", source={ url="https://example.com/x" } },
    { id=101, type="Link", title="Again", source={ url="https://www.example.com/one" } },
}, meta={ has_more_pages=false } }
local entries = Readings.entries(page)
check("links and text blocks become entries", #entries == 4 and entries[1].id == "101" and entries[1].url == "https://www.example.com/one"
    and entries[1].site == "example.com" and entries[1].title == "First saved" and Feeds.day(entries[1].saved) == "6 Dec 2026"
    and entries[2].kind == "text" and entries[2].html == "<p>Words of my own</p>")
check("an address this device cannot fetch is kept without one", entries[3].id == "104" and entries[3].url == nil)
local queue_saved = { { id="101", title="Fetched title", state="saved", via="wayback", words=900, opened=true, percent=0.4,
        finished=true, hidden=true },
    { id="099", title="Removed from the channel", state="saved" } }
local merged_q, gone = Readings.merge(queue_saved, entries)
check("channel order wins, saved state kept, removed blocks reported", #merged_q == 3 and merged_q[1].id == "101"
    and merged_q[1].state == "saved" and merged_q[1].title == "Fetched title" and merged_q[1].via == "wayback"
    and merged_q[1].opened == true and merged_q[2].state == "new" and #gone == 1 and gone[1].id == "099")
check("a refresh keeps progress, finished and removed marks", merged_q[1].percent == 0.4 and merged_q[1].finished == true
    and merged_q[1].hidden == true)
check("letters outside ASCII are percent-encoded", Readings.cleanUrl("https://example.com/caf\195\169|x") == "https://example.com/caf%C3%A9%7Cx")
local now = 1800000000
local pending = { { id="1", state="saved" }, { id="2", state="new" }, { id="3", state="missing", tries=1, tried_at=now - 100 },
    { id="4", state="missing", tries=1, tried_at=now - 2 * 86400 }, { id="5", state="missing", tries=3, tried_at=0 }, { id="6", state="new" } }
pending[#pending+1] = { id="7", state="new", hidden=true }
local todo = Readings.toFetch(pending, now, 10)
check("new first, then day-old failures with tries left", #todo == 3 and todo[1].id == "2" and todo[2].id == "6" and todo[3].id == "4")
check("fetch limit", #Readings.toFetch(pending, now, 1) == 1)
local wb = { decode=function(s) return s end }
check("wayback snapshot as the page was", Readings.waybackUrl({ archived_snapshots={ closest={ status="200",
    url="http://web.archive.org/web/20261202045229/https://www.theatlantic.com/a/b/" } } }, wb)
    == "https://web.archive.org/web/20261202045229id_/https://www.theatlantic.com/a/b/")
check("no snapshot", Readings.waybackUrl({ archived_snapshots={} }, wb) == nil
    and Readings.waybackUrl({ archived_snapshots={ closest={ status="404", url="http://web.archive.org/web/1/https://x.com/" } } }, wb) == nil
    and Readings.waybackUrl({ archived_snapshots={ closest={ status="200", url="https://evil.example/web/1/https://x.com/" } } }, wb) == nil)
-- Notes from a reading become a comment on its block.
Arena.saveSettings{ channel="kobo-notes", readings="https://www.are.na/harsh/readings-abc", token="token-1234567890" }
check("readings channel saved", Arena.settings().readings == "readings-abc" and Arena.config().channel == "kobo-notes")
Arena.saveSettings{ readings="readings-abc", token="token-1234567890" }
check("usable with a readings channel alone", Arena.config() ~= nil and Arena.config().channel == nil)
local rq = { items={} }
Arena.capture(rq, { id="readings/101", title="First saved", url="https://www.example.com/one", feed="example.com", block="101" },
    { { drawer="lighten", text="A passage by @someone\nsecond line", datetime="2026-12-07 23:40:12", note="My thought" } })
check("reading highlight carries its block", #rq.items == 1 and rq.items[1].block == "101")
check("comment text", Arena.comment(rq.items[1]) ==
    "> A passage by @\226\128\139someone\n> second line\n\nMy thought\n\n— highlighted on Kobo, 7 Dec 2026, 23:40")
rq.items[1].comment_id, rq.items[1].sent_sig = "9", rq.items[1].sig
check("a sent comment is kept when its highlight is deleted", Arena.capture(rq, { id="readings/101", block="101" }, {})
    and #rq.items == 1 and rq.items[1].gone == true and #Arena.waiting(rq) == 0)

print(string.format("%s feeds: %d checks, %d failures", failures == 0 and "PASS" or "FAIL", n, failures))
os.exit(failures == 0 and 0 or 1)
