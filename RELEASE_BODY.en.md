# NexHub v4.0.0-beta.10 (pre-release)

> All-in-one media aggregator (anime / manga / novels / video) — Source-as-Plugin · co-created community.

---

## The tenth 4.0 test build

beta.10 ships 39 commits since v4.0.0-beta.9 and **is now merged into main**, so later builds come from main. The focus is still **source compatibility**: this round fills in details that only a few sources hit — selectors, script call order, network cookies, login and import, and body illustrations — while fixing **TOC parsing stalls** and **image loading in JSON text sources**. On the reader side, both the novel and manga readers gain "follow system brightness", and the repo adds a "NexHub vs Legado" feature comparison doc.

> - **Branch status**: the source-compatibility branch is merged into main; from v4.0.0-beta.10 onward the app is no longer kept on a side branch.
> - **Compatibility**: no breaking data changes; old source JSON needs no re-import; the same signing key applies, so overwrite-install works.
> - **Beta note**: when reporting, use Settings → Advanced → Runtime Log → Export log file; include your device model and scenario to help pinpoint issues.

> ⚠️ **This app ships with no content sources.** It is empty on first launch. Import at least one source JSON before you can see anything. Sources are shared by the community; assess their compliance and legality yourself.

---

## ✨ What's new

### 📖 Novel and manga reading

- **Follow system brightness**: a new "Follow system brightness" switch in settings (available both in the in-reader sheet and in global reading settings). When on, the reader uses the system screen brightness (including auto-brightness) directly instead of its own brightness slider; it is off by default, so behavior is unchanged unless you enable it.

### 🚀 Faster, steadier TOC and details

- **TOC no longer stalls**: fixes TOC rules calling `parentNode()` throwing an error and freezing the detail page; very long pages (hundreds of thousands of characters) keep their ancestor context, so "parent node unavailable" no longer happens.
- **Scrollable even with many chapters**: the parsed page DOM is cached and reused per element, with child text computed lazily; the TOC parses in batches — every 8 chapters or when a frame runs past its budget, it yields so the UI can paint one frame and then continues.
- **One fewer request for details**: the first detail open shares a single request with the TOC top-up fetch instead of fetching twice.

### 🖼 Body text and images

- **Images now load for JSON text sources**: `book.setUseReplaceRule(false)` in scripts no longer throws; image URLs containing escaped slashes `\/` are no longer assembled into host-less addresses.
- **More accurate illustration parsing**: multi-line illustrations no longer leak tag fragments into the text; illustration option strings accept whitespace before the comma; multiple images on the same URL each take their own options in order; rebuilt image blocks keep the raw options; empty bodies in volume chapters are no longer treated as parse failures.
- **Body pagination**: rendered-fallback bodies follow the "next page" link and run whole-chapter post-processing.

### 🧩 Source compatibility and parsing (the bulk of this release)

- **Selectors**: CSS `:has()` multi-step relative selectors, comma groups deduplicated in document order, `data()` including comments, attribute selector comparison rules, `:empty`, Java regex syntax; XPath union deduplication and document order, `text()` taking only direct text, positional predicates like `last()` and relative-path predicates, quoted literals left untouched; JSONPath missing-field comparison, empty-result rescan, reverse slicing and more; root-level text falls back to the whole tree.
- **Scripts and variables**: `java.put/get` settle in script call order so they no longer read "future" values; speculative-round writes are rolled back; nested script variables stay isolated; JS returning the strings `"null"` / `"undefined"` is no longer swallowed as empty; whole-chapter `@js:` `replaceRegex` can span lines; `java.url` / `java.headerMap` / `java.initUrl()` work during URL evaluation and in `bodyJs`; adds `java.lang.System.getProperties` and `Properties.compute`.
- **Network and cookies**: retry and 401 / 412 paths also store cookies hop by hop and attribute them to the final URL, rebuilding the Cookie header on each retry; an empty source-declared UA is kept, empty login headers can override, an empty Content-Type counts as undeclared, nested header values serialize as text; the default UA is resolved live; GB18030 responses decode the four-byte range and GBK decodes leniently.
- **Images and request headers**: image options like `url, {json}` with whitespace are recognized for headers / WebView too; image request headers now include the default UA / Accept / Accept-Language, which also applies to direct video and audio playback.
- **Login and discovery**: login info is auto-filled from UI defaults, row actions rebuild the form, `upLoginData(null)` resets, title scripts read saved login values; discovery categories keep titles with leading/trailing spaces verbatim as keys, segments without `::` are title-only, writing empty into `infoMap` throws, and globals leaked by discovery scripts are cleaned up.
- **Import**: supports `{"sourceUrls": [...]}` subscription-wrapper import (also in the source library page's import and availability probe); supports full multi-source XML import, line-by-line tolerant NDJSON, and merging concurrent results in manifest order; a `ruleBookInfo` that is a JSON string no longer overwrites the whole detail rule.
- **WebView and interaction bridge**: bridge retries settle in script call order; `sleep` waits pass through the bridge; identical WebView calls are keyed separately; POST Content-Type and the rendered request-header snapshot for WebView prefetch are filled in.
- **Tests**: 35 new test files and 69 test files changed in total (around 8,000 lines of assertions); `dart analyze lib` reports 0 errors.

### 📚 Docs

- **New "NexHub vs Legado" feature comparison**: a user-side comparison, a developer capability table, what NexHub does better, and where each side trades off — at `docs/NEXHUB_VS_LEGADO.md`, linked from the README docs navigation.

---

## ⬆️ Install & upgrade

- Android / Windows / Linux / macOS / iOS / HarmonyOS artifacts ship in the same pre-release.
- The same signing key applies, so overwrite-install works. The HarmonyOS HAP remains unsigned and must be signed before sideloading.

## 📄 Known limitations

- Most parsing fixes come from static comparison; real-source acceptance still depends on actual use.
- With "Follow system brightness" on, the reader no longer adjusts brightness itself — use the system brightness in dark rooms, or turn the switch off.

## 📄 Disclaimer

- NexHub ships no content sources. Everything comes from sources you import yourself; verify each source's legality and safety before use. You bear the risk of using them.
