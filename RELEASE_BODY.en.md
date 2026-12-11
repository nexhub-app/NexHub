# NexHub v4.0.0-beta.7 (pre-release)

> All-in-one media aggregator (anime / manga / novels / video) — Source-as-Plugin · co-created community.

---

## The seventh 4.0 test build

beta.7 targets the rough edges: **discovery pages no longer go silently blank** (readable errors, self-healing caches), **TOC and search can actually stop** (leaving the page or changing keywords cancels immediately), **download pause really pauses**, **local archives and source refresh work**, and **backups are finally complete** (favorites / history / downloads / sources / feeds are included, and cloud ZIP restores directly). 63 commits since v4.0.0-beta.6.

> - **Still built from the `feature/legado-booksource-compat` branch**, not merged into main; version v4.0.0-beta.7.
> - **Compatibility**: existing sources, bookshelves / favorites / reading progress are unaffected; per-source state and discovery caches now use per-source keys and migrate automatically on first read.
> - **Beta note**: when reporting, use Settings → Advanced → Runtime Log → Export log file. Discovery errors now carry diagnostic text, so a screenshot helps too.

> ⚠️ **This app ships with no content sources.** It is empty on first launch. Import at least one source JSON before you can see anything. Sources are shared by the community; assess their compliance and legality yourself.

---

## ✨ What's new

### 🧩 Discovery pages and source stability

- **No more silent blanks**: discovery script failures show "source + first cause" directly, and whole-page failures get a dedicated error state with retry; messages carry diagnostics so you do not need the log to understand them.
- **Preset self-healing**: fixed `source` / `java` globals occasionally being undefined on first evaluation or after a restart (which blanked the whole discovery page); globals are re-checked and re-injected before every evaluation, and the embedded page bridge installs stubs before upgrading, so pages no longer throw "source is not defined".
- **Cache self-healing**: corrupt or empty discovery category caches are refetched instead of sticking on a blank page; cache hits are logged too.
- **`<useweb>` layouts**: discovery pages accept a full HTML document as layout (bookstore navigation sources), including pages without the prefix marker.
- **No-book context**: callbacks without a book identity bind `null` instead of sending an empty book shell.

### 📚 TOC and search: stoppable

- **Progressive TOC**: the detail page streams chapters as they parse instead of waiting for the whole list.
- **Stop on exit**: leaving the detail page immediately aborts in-flight TOC paging; paging stops cooperatively against the stage budget instead of polling in the background.
- **Truncation notice**: when the TOC is capped by page limit or time budget, a warning bar explains it instead of silently shortening.
- **Cancellable search**: changing keywords or leaving the search page cancels the previous round's in-flight requests.

### ⬇️ Downloads and local content

- **Pause/resume works**: pausing aborts in-flight requests and progress is no longer written back; resume continues from where it stopped.
- **Streaming writes**: network file downloads stream to `.part` and rename atomically when done, so large files no longer sit in memory; partial files are cleaned on failure.
- **Better archive entries**: local archives keep their archive identity and in-archive relative path, so moving folders no longer creates dead entries; re-importing the same path refreshes the record instead of duplicating it.
- **Refresh from source**: imported items with a source URL gain "Refresh" in import history, re-fetching and replacing in place (archive items by in-archive path).
- **Open and classify**: local single files open directly; classification is unified as name → path → MIME and covers mobi / azw3; missing local result fields fall back to the id.
- **Archive lifecycle**: extraction folders are versioned by content, failures roll back the whole folder, and cleanup keeps registered entries so a previous import is never deleted by accident.

### ☁️ Backup and restore (completed)

- **Cloud ZIP imports directly**: backup import accepts ZIP, detects the cloud structure and converts it into a restorable bundle.
- **No more partial snapshots**: cloud sync uploads whole snapshots, so restoring cannot miss data that simply had not changed recently.
- **Favorites / history / download tasks included**: these lived in file-based preferences and were never backed up; they are now packaged by category and appear in conflict previews.
- **Sources and feeds included**: imported sources, enable/hidden/discovery toggles, ordering, RSS feeds and read state, cookies and network overrides are all backed up; ticking "other" merges uncategorised data automatically.
- **Effective immediately after restore**: source library, RSS, favorites, history and download tasks reload their in-memory caches without a restart; local paths from other platforms are dropped.
- **Coverage gap fixed**: the six default categories now cover every storage box (highlights, content edits, image favorites, reading stats, media servers, subtitle memory and others previously fell through).

### 🎯 Source rule details

- **jsoup selectors**: added `:containsData` / `:containsWholeOwnText` / `:matchesWholeText` / `:matchesWholeOwnText`; `[^prefix]` and `[attr~=regex]` supported; `pre/plaintext/textarea` preserve raw whitespace; `:contains` normalises whitespace like the reference (NBSP counts, zero-width dropped).
- **Path parity**: `:header` / `:first` / `:last` / `@abs:` behave the same on the rule side and the JS side; a selector that fails to parse now matches nothing instead of everything.
- **Page detection**: regex literals such as `/page/` are no longer mistaken for the host `page` variable, removing dead paging entries.
- **Regex dialect**: mid-pattern `i` / `s` / `m` / `d` flags, `\Q..\E` quantifier order, leading `]` in character classes and similar edges.
- **Requests and timeouts**: HTTP calls gain an overall deadline across retries, send timeouts and cancellation tokens; the forwarding proxy flushes with an upper bound; timeouts no longer re-send POSTs.
- **Per-source state**: source variables, discovery options, discovery caches, cookies and page caches use one key per source instead of a single shared blob; legacy keys migrate on first read.
- **Other**: `__webview` and batch `__fetchUrls` are explicitly mutually exclusive; missing meta processors stop immediately and prefetch hits on a verification wall rethrow; built-in sources recompute video cache headers and fall back to `detailUrl` on rendered HTML.

### 📄 Docs

- Selector cheat sheets added to both language versions of the developer guide; platform support and ECH notes corrected against actual artifacts; source-author docs updated for selectors and placeholders.

### 🧪 Tests & limits

- New and updated parity tests and unit tests (70 selector cases, 23 JS semantics, 20 source-variable, 27 page-detection, backup ZIP, archive identity, sharded storage); `dart analyze lib` reports 0 errors against official dependencies.
- A few paths (archive folder moves, WebDAV source refresh) still lack end-to-end automation and need on-device checks; QuickJS pure-computation loops still cannot be interrupted.

---

## ⬆️ Install & upgrade

- This is a branch test build; Android / Windows / Linux / macOS / iOS / HarmonyOS artifacts ship in the same pre-release.
- The same signing key applies, so overwrite-install works. The HarmonyOS HAP remains unsigned and must be signed before sideloading.

## 📄 Disclaimer

- NexHub ships no content sources. Everything comes from sources you import yourself; verify each source's legality and safety before use. You bear the risk of using them.
