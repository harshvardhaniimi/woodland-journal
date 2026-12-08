# Woodland Journal — notes for agents and contributors

Woodland Journal is a KOReader plugin (`woodland.koplugin`) that registers two home-screen modules with SimpleUI through `Registry.register`: `woodland_journal` (the dashboard) and `woodland_goodreads` (the optional Goodreads shelf page).
It does not modify SimpleUI, SimpleUI Extra or KOReader.

## Installing on a reader's Kobo

If a reader asked you to install Woodland Journal on their Kobo, follow `INSTALL.md` in this repository, step by step.
Use `install.py` for every change to the Kobo, never run `sudo` yourself, and ask the reader before every step marked **ask**.

## Layout

- `woodland.koplugin/main.lua` registers the modules on every plugin init (SimpleUI rebuilds its registry on each file-manager/reader switch), runs first-run setup and adds Tools → Woodland Journal.
- `woodland.koplugin/woodland_journal/` holds everything else; all internal `require` paths start with `woodland_journal/` so they cannot collide with the 0.1 copy (`woodland/…`) inside SimpleUI Extra.
- `settings.lua` owns every setting (`simpleui_woodland_*` in KOReader's settings); `layout.lua` is the only code that edits SimpleUI's layout, and only Woodland's own module ids; `setup.lua` is first-run setup.
- `goodreads.lua` fetches and stores shelves and shrinks oversized covers; `module_goodreads.lua` and `goodreads_scene.lua` draw the shelf and book pages.
- `readings.lua` reads the reader's Are.na readings channel and fetches each saved link (directly, then the Wayback Machine, then archive.ph); `readable.lua` extracts the article from a page; `module_readings.lua` and `readings_scene.lua` are the Readings page, shown by `module_feeds.lua` when a readings channel is set.
- `feeds.lua` keeps the reader's RSS and Atom feeds and saves articles as HTML files; `module_feeds.lua` and `feeds_scene.lua` draw the Feeds page (`woodland_feeds`, registered only when turned on).
- `arena.lua` queues highlights from readings and feed articles and sends them to Are.na; `sync.lua` joins it to the reader (`onAnnotationsModified` in `main.lua`) and sends from a background worker; `net.lua` is the checked HTTPS both use; `files.lua` writes their JSON files.
- `scene.lua` describes the dashboard in 1000-unit-wide coordinates; `widget.lua` draws scenes; `data.lua` reads KOReader and SimpleUI data; `model.lua` is pure.

## Rules for contributors testing on their own Kobo

When installing for a reader, use `install.py` as described above; these rules are for development work on your own device, where you may copy files by hand.
They come from a real incident: writes onto a silently damaged FAT filesystem destroyed data, and replacing Nickel's database triggered a destructive first-time setup.

- Back up first: `python3 install.py backup`, or at least `.adds/koreader` (and the library folder if anything there will change), with checksums.
- Before writing, run a read-only filesystem check and stop on anything beyond the normal "dirty" flag of a mounted volume: `sudo fsck_msdos -n /dev/rdiskN` on macOS, `sudo fsck.fat -n /dev/sdXN` on Linux. It needs the user's password, so ask them to run it. Never run a repairing check (`-y`) yourself.
- Never replace, move or edit `.kobo/KoboReader.sqlite` or other Nickel files.
- Write only Woodland's own files, compare every written file byte for byte with its source, and eject the Kobo cleanly.
- On macOS, copy with `cp -X` or `COPYFILE_DISABLE=1`; the Finder still creates `._*` files on FAT. They are harmless next to Lua files, but must be removed from dictionary and font folders.
- Do not rename files inside a directory that a filesystem check flagged.
- Ask before any optional change to a reader's device (fonts, dictionaries, sleep screen, home-screen layout).

## Privacy

Never commit a reader's data: libraries, `history.lua`, `settings.reader.lua`, statistics databases, Goodreads snapshots or covers, screenshots of a real library, or device serial numbers (`.kobo/version` starts with one).
`.gitignore` covers the usual paths; check `git status` before every commit.
Tests use the synthetic feed in `tests/fixtures/`; harness sandboxes are built outside the repository from a backup.
No code may send anything anywhere except: the user-started Goodreads refresh, whose addresses are allow-listed in `goodreads.lua` (`allowedUrl`); the user-started feeds refresh, which may reach only the hosts of the reader's own feeds (`feeds.lua`, `allowedUrl`); the user-started readings refresh, which lists the reader's channel at `api.are.na` and fetches the links saved there from their own https hosts, `web.archive.org` or `archive.ph` (`readings.lua`); and Are.na notes, which go only to `https://api.are.na/v3/blocks…` and `/v3/comments…` (`arena.lua`).
The access token is sent only to `api.are.na`.
All three use HTTPS whose certificate must name the host (`certificateMatches`), with no redirects off their allow-lists and no proxy.
Never commit or print a reader's Are.na token (`settings/simpleui/woodland-arena/arena.json`).
`SECURITY.md` lists what the code defends against and its limits; keep it true when you change the network, parsing, installer or layout code.

## Testing

- Unit tests: `sh tests/run.sh` (LuaJIT: `luajit`, or TeX Live's `luajittex --luaonly`).
- Desktop harness: download KOReader's macOS nightly (`gh release download ota -R koreader/koreader -p 'koreader-macos-11.0-arm64-*.7z'`, unpack with `bsdtar -xf`), build a sandbox from a Kobo backup (a folder made by `install.py backup`) with `harness/setup_sandbox.sh [--with-extra] [--keep-legacy] <backup> <sandbox>`, then `harness/run.sh <KOReader.app> <sandbox> harness/<plan>.lua <out> harness/fixtures.lua` (it writes only into folders `setup_sandbox.sh` made; set `TZ` to the Kobo's time zone).
  Environment switches: `WOODLAND_DEVICE` (a row of `harness/devices.tsv`), `WOODLAND_GOODREADS_PROFILE` (a number, or `none`), `WOODLAND_TEST_SETUP=1` (run first-run setup), `WOODLAND_SETUP_PATH=accept|decline`.
- `harness/run.sh` also accepts the folder unpacked from KOReader's Linux release (`koreader-linux-x86_64-*.tar.xz`) in place of `KOReader.app`.
- Plans: `plan_readings` (the Readings page, its tabs and menu, an article, a highlight queued as a comment; needs a saved queue in the sandbox), `plan_feeds` (the Feeds page, an article, a highlight reaching the Are.na queue; needs saved feeds in the sandbox), `plan_scenarios` (every dashboard state and quote), `plan_home` (taps), `plan_no_goodreads`, `plan_goodreads_pages` (every shelf page), `plan_setup`, `plan_sleep` (needs SimpleUI Extra's sleep-screen patch).
- All screens: `harness/matrix.sh <KOReader.app> <backup> <out> [goodreads-profile]` writes `summary.txt`. Audit lines other than "ELLIPSIS (by design)" are findings to fix.

## Conventions

- Lua files start with `-- SPDX-License-Identifier: AGPL-3.0-or-later` and a comment saying what the file is for; match the surrounding style (the Goodreads files are compact, the rest spaced).
- Markdown: one sentence per line.
- Text on the dashboard stays black for crisp e-ink; colour is for fills, rings and art, and must also read in greys.
