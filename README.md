# Woodland Journal

A reading dashboard for **KOReader on Kobo**, built as an add-on for the [SimpleUI](https://github.com/doctorhetfield-cmd/simpleui.koplugin) home screen.
Tree rings grow with the book you are reading, a week of reading minutes sits against your daily goal, the books you have in progress are a tap away, and an optional second page keeps an offline copy of your Goodreads shelves.

> **Status: preview, not yet released.**
> Woodland Journal has been used daily on exactly one e-reader.
> It is checked on other screen sizes only in KOReader's desktop build, never on those devices.
> Back up your Kobo before installing it, and expect rough edges anywhere else.

| Tested on | |
|---|---|
| Device | Kobo Libra Colour (the author's own) |
| Kobo firmware | 4.45.23792, 4.46.23852 |
| KOReader | v2026.07.1 |
| SimpleUI | 2.7.5 |
| SimpleUI Extra (optional, for the sleep screen) | 1.15.0 |
| Desktop layout checks | KOReader macOS nightly v2026.07.2-275, emulating the screens of the Libra Colour, Libra 2, Clara Colour, Clara BW, Sage, Elipsa 2E and Nia in portrait: no layout findings. Not checked on the devices themselves. |

![The Woodland Journal dashboard](docs/images/dashboard.png)

*Screenshots are from KOReader's desktop build at the Libra Colour's screen size, showing the author's own reading data, Goodreads shelves and Are.na reading list, copied from his Kobo.*

## What it does

- **Current book.** Cover, title, author, pages and time left, a Continue reading button, and ten irregular tree rings that fill as you read.
- **Finished book.** When you mark a book finished, or read to its last page, the dashboard says so, shows the finish date and offers your library.
- **Your week.** Today's minutes against your goal, your reading streak, books finished this year, and seven days of reading with the minutes under every day.
- **Also reading.** Up to two other books in progress, each opening where you left off.
- **Goodreads, if you want it.** A second home page with your public Goodreads shelves, saved for offline reading, and a page for each book with its description and your review. Without a Goodreads profile, the page does not exist and the dashboard says "Goodreads not available".
- **Readings from Are.na, if you want them.** Save links to an Are.na channel from any device; a home page lists them newest first, with tabs for Unread, Started and Finished, and keeps each article's text for offline reading. Articles open in KOReader like books, without images.
- **Highlights back to Are.na.** Highlights and notes you make in a reading are kept on the Kobo and added as comments to that article in Are.na when the Kobo is online.
- **Feeds instead.** Without an Are.na channel, the same page can list articles from RSS and Atom feeds you add.
- **A quiet quote** from a public-domain book each day.
- **Colour or monochrome.** Colour on Kobo colour screens, greys on black-and-white ones, chosen automatically.
- **Portrait.** The dashboard is designed for portrait. In landscape SimpleUI shows it in a narrow column, where its buttons are smaller than KOReader's own.

Nothing is sent anywhere unless you add a Goodreads profile or a feed and tap Refresh on Wi-Fi, or set up Are.na.

### Screenshots

| Reading | Book finished | First day |
|---|---|---|
| ![Dashboard with a book in progress](docs/images/dashboard.png) | ![Dashboard after finishing a book](docs/images/dashboard-finished.png) | ![Dashboard before any reading](docs/images/dashboard-first-day.png) |

| Readings | Started tab | Article menu |
|---|---|---|
| ![The Readings page](docs/images/readings.png) | ![Readings filtered to started articles](docs/images/readings-started.png) | ![An article's menu](docs/images/readings-article-menu.png) |

| An article | A highlight | Back on the list |
|---|---|---|
| ![An article open in KOReader](docs/images/article.png) | ![A highlighted passage](docs/images/article-highlight.png) | ![The list showing progress and a highlight](docs/images/readings-after-reading.png) |

| Goodreads shelf | A book on the shelf | Readings, second page |
|---|---|---|
| ![A Goodreads shelf](docs/images/goodreads-shelf.png) | ![A book from the shelf](docs/images/goodreads-book.png) | ![Page two of the Readings list](docs/images/readings-page-2.png) |

The "Book finished" and "First day" pictures are the same dashboard with the current book marked finished, and with the reading history emptied, in the desktop build.
The highlight was made in the desktop build.

### Readings and Are.na

In **Tools → Woodland Journal → Are.na**, enter your readings channel (its address on are.na) and a personal access token with write access (are.na/settings).
The dashboard then has a **Readings** button, and the page sits straight after the dashboard.
**Refresh** on Wi-Fi lists the channel and fetches up to 20 new articles at a time; choose it again for more.
A page that cannot be fetched directly is tried from the Wayback Machine and then archive.ph; if that also fails, the article stays in the list marked "Unavailable offline".
Tap an article to read it; tap its reading state, or hold the row, for Mark as finished, Try fetching again and Remove from this Kobo.
A highlight is sent a few seconds after you make it if Wi-Fi is on; otherwise it waits on the Kobo and goes with the next Refresh.
Editing a note replaces its comment; deleting a highlight on the Kobo leaves a comment already sent.
Paywalled pages, pages that draw their text with scripts, and home pages cannot be read; about four in five ordinary article links can.

Without a readings channel, turn the page on in **Tools → Woodland Journal → Feeds page** and add RSS or Atom feeds on it; notes from feed articles go to a notes channel as text blocks.
This part is new in 0.3.0. The Readings page is in daily use on the author's Kobo; the RSS feeds variant has been checked only in KOReader's desktop build.

## What you need

1. A Kobo with **KOReader** installed. If you do not have it yet, follow KOReader's own [installation guide for Kobo](https://github.com/koreader/koreader/wiki/Installation-on-Kobo-devices) first.
2. **SimpleUI** installed in KOReader ([releases](https://github.com/doctorhetfield-cmd/simpleui.koplugin/releases); 2.7.5 is the tested version).
3. A computer with Python 3.8 or later for the installer.
4. Optionally, **SimpleUI Extra** ([repository](https://github.com/omer-faruq/simpleui_ext.koplugin)) to show the dashboard as your sleep screen.

## Installing

Connect your Kobo by USB and tap **Connect** on it.
The installer needs Python 3.8 or later (built into macOS and most Linux; on Windows, from python.org).

### With a coding agent (recommended)

If you use Claude Code, Codex or a similar agent, this is the easiest and safest way. Paste:

```text
Take a look at https://github.com/harshvardhaniimi/woodland-journal, specifically INSTALL.md.
Install Woodland Journal on my Kobo by following it exactly.
Back up my Kobo first, explain each step in plain language, and ask me before anything optional.
When it is installed, tell me how to set it up and use it best.
```

The agent runs the installer, asks you to run one read-only disk check (it needs your password), asks about the optional parts, and tells you when it is safe to unplug.
[`INSTALL.md`](INSTALL.md) has the whole procedure, the first-start screens and tips for using it well.

If KOReader is not on your Kobo yet, install it first with KOReader's [guide for Kobo](https://github.com/koreader/koreader/wiki/Installation-on-Kobo-devices), or ask your agent:

```text
Help me install KOReader on my Kobo using only KOReader's official guide
(https://github.com/koreader/koreader/wiki/Installation-on-Kobo-devices) and its official release.
Back up my Kobo first and ask me before every step.
```

### By yourself

```sh
python3 install.py check      # what is on your Kobo and what would change; changes nothing
python3 install.py install    # backs up the whole Kobo, asks a few questions, installs
```

`check` prints a read-only disk check for your computer (on a Mac, `sudo fsck_msdos -n /dev/rdiskN`); run it before installing and again afterwards.
The installer:

- copies everything on the Kobo to `~/KoboBackups/<date-time>/` first and checks every file it copied (it will not skip this unless you confirm at the prompt);
- adds only `woodland.koplugin` to KOReader's plugins, plus the Alegreya fonts if they are missing and you agree;
- asks before adding the optional English–Hindi dictionary, when a download includes it; your current dictionaries stay as they are;
- moves Woodland Journal 0.1 out of SimpleUI Extra if you have it (the new plugin needs that), keeping it in the backup folder;
- never changes your books, Kobo's own database or Kobo settings.

Eject the Kobo before unplugging it.
To undo, use **Tools → Woodland Journal → Remove from home screen** on the Kobo, then `python3 install.py uninstall`, which also asks for the disk check first.
To get a file back, copy it from the backup's `kobo/` folder.
Never copy the backup's `kobo/.kobo/` folder back as a whole: it holds the Kobo's own database, and an older copy makes the Kobo reset itself and can delete books.

### First start

Woodland asks for the name to greet you with (optional), suggests a daily goal from your recent reading, asks whether to add your Goodreads profile, and offers to place the dashboard on your home screen.
You can run it again from **Tools → Woodland Journal → Set up Woodland Journal**.

## Privacy and network

Woodland Journal reads KOReader's own reading statistics, history and book metadata on the device.
It writes only its settings (in KOReader's settings, under `simpleui_woodland_*`), its Goodreads snapshot (`settings/simpleui/woodland-goodreads/`), saved readings and feed articles (`settings/simpleui/woodland-readings/`, `woodland-feeds/`), the Are.na channels, token and waiting notes (`settings/simpleui/woodland-arena/`) and, when you accept during setup, the placement of its own pages in SimpleUI's home-screen layout.
With a readings channel set, Refresh reads that channel from `api.are.na` and fetches the pages you saved from their own sites, or from `web.archive.org` or `archive.ph` when a site refuses; those two archives then see which addresses you asked for.
Your highlights and notes go to `api.are.na` and nowhere else.
With RSS feeds instead, Refresh fetches the feeds you added, from their own hosts only.
The Goodreads refresh you start yourself works like this: it fetches your shelf's public RSS feed from `www.goodreads.com` and cover images from Goodreads' image hosts, and nothing else.
It uses HTTPS whose certificate must name the Goodreads host, follows no redirects to other addresses, does not run through a proxy, and limits how much it downloads and stores.
No password or account is involved, and your profile must be public.
`SECURITY.md` describes what Woodland Journal and its installer defend against, and how to report a problem.

## Related

[Are.na Readings](https://github.com/harshvardhaniimi/arena-readings) is the Readings page as a plugin of its own, for KOReader without SimpleUI.

## Development

- `woodland.koplugin/` is the plugin; `woodland_journal/` holds its code and artwork.
- `tests/run.sh` runs the unit tests with LuaJIT (`luajit`, or TeX Live's `luajittex`).
- `harness/` drives KOReader's desktop build (macOS or Linux) headlessly against a sandbox made from a Kobo backup; see `AGENTS.md`.

## Credits and licences

Woodland Journal is free software under the GNU Affero General Public License v3 or later (`LICENSE`).
It builds on [SimpleUI](https://github.com/doctorhetfield-cmd/simpleui.koplugin) by Doctor Hetfield and began as a module for [SimpleUI Extra](https://github.com/omer-faruq/simpleui_ext.koplugin).
The XML parser is LuaXML, © 2016 Manoel Campos da Silva Filho, under the MIT licence (`woodland_journal/LICENSE_LuaXML`).
Alegreya is © 2011 The Alegreya Project Authors, under the SIL Open Font License 1.1 (`fonts/alegreya/OFL.txt`).
The robin and woodland illustrations were generated for this project with OpenAI image models.
The daily quotes are from public-domain works by Emily Dickinson, Henry David Thoreau, Francis Bacon and Louisa May Alcott.
