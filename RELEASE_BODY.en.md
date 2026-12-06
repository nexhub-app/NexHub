# NexHub v4.0.0-beta.6 (pre-release)

> All-in-one media aggregator (anime / manga / novels / video) — Source-as-Plugin · co-created community.

---

## The sixth 4.0 test build

beta.6 builds on beta.5: a **search overhaul** (multi-source result merging, ranking, paging and stall control) plus **source availability probing** (batch probe with failed-source cleanup), while the book-source engine tightens charsets, jsoup, ECDSA, replay ordering and variable semantics. 60 commits since v4.0.0-beta.5.

> - **Still built from the `feature/legado-booksource-compat` branch**, not merged into main; version v4.0.0-beta.6.
> - **Compatibility**: existing sources, bookshelves / favorites / reading progress are unaffected; engine changes are semantic alignment, so old sources need no edits.
> - **Beta note**: when reporting, attach Runtime Log → Export log file.

> ⚠️ **This app ships with no content sources.** It is empty on first launch. Import at least one source JSON before you can see anything. Sources are shared by the community; assess their compliance and legality yourself.

---

## ✨ What's new

### 🔎 Search overhaul

- **No more stalls**: multi-source search now uses a concurrency gate (4 lanes on mobile, 6 on desktop) plus 120 ms result-merge throttling, so a large source list no longer spikes CPU or memory and the list is not re-sorted for every arriving source.
- **Result merging**: entries are deduplicated across pages and sources, duplicates merge their origins (traceable to which sources returned them); ranking is tiered by work > author > tag, a hit on the selected field pins results to the top, ties fall back to origin count and merge order; a 1000-entry cap evicts by score / origin count / recency, and local entries are never evicted.
- **Book-source search paging**: book sources now take part in paging via `{{page}}` templates (previously judged non-pageable and only page 1 was fetched); when an appended page is non-empty but entirely duplicates, that source leaves the pageable set so it cannot loop on the same page.
- **Visible failures**: a failing source no longer masquerades as "no results" — the banner opens a list of source names and reasons (selectable text), and a distinct empty state covers the all-failed case.

### 🩺 Source availability probe (new)

- The source manager gained "Probe availability": enabled sources in the current category each run one real search, 4 concurrent, stoppable at any time; verdicts stay as badges on source rows and survive restarts.
- Three states: **available** (with latency) / **reachable but empty** / **unavailable** (timeout, site verification required, parse error).
- **Batch cleanup of failed sources**: failures are grouped by reason; group headers and individual rows can be selected, then disabled or deleted in one go (deletion asks for confirmation and clears probe records); sources left untested after cancelling are never disabled based on past results.
- Source rows gained a generic badge slot and a "Probe availability" menu item; results subscribe per source so batch refreshes do not rebuild the whole page.

### 🧩 Book-source engine: the last alignment pass before RC

- **Charsets**: Shift_JIS / EUC-JP / EUC-KR / CP949 codecs (pure Dart) with Java aliases; unmappable characters become `?` and bad bytes are replaced before continuing, so pages no longer turn into garbage.
- **jsoup**: `:hasText` / `:containsWholeText` / `:matchText` text pseudo-classes added and `:empty` corrected; HTML5 semicolon-less entities and `&nbsp;` follow the reference semantics; empty elements no longer emit closing tags; parsed documents gain `html/body` wrappers and stray table tags are unwrapped; DOM writes (text / tagName / removeAttr / empty / replaceWith / wrap / unwrap / clone) apply to real nodes.
- **ECDSA**: signing and verification for prime256v1 / secp384r1 / secp521r1 / secp256k1 / prime192v1 with PKCS#8 / SEC1 private keys, X.509 public keys and DER encoding; unknown curves or algorithms throw explicitly.
- **Replay order**: replay settles in script call order across ajax / WebView / interactive steps; requests issued before `initUrl` are kept and settled per the reference; the replay clock is frozen so signature-bearing sources stop generating a new request key every round and converge.
- **Variables**: source variables use the whole-string form as the authority (key-level reads/writes interoperate with the whole string), book-level big variables split at a 10000-character threshold, and the login-info Map gained `size / clear / putAll / keySet / values / entrySet` and friends.
- **Network and cache**: `get/post/head` throw on HTTP errors instead of returning an empty body; HEAD probing inherits the resolved request identity (auth headers, retry, charset); Cookie Secure / Path / expiry and session layering; script cache capped at 256 entries / 1 MiB per source with oldest-first eviction; image cache keys are isolated per book / chapter and image decoding goes through a structured byte channel.
- **Import and rules**: lenient imports with TOC / progress / cache ordering aligned; meta declarations parsed in tag order and positional pseudo-classes applied per segment; boolean fields distinguish missing from explicitly invalid; Book type only swaps media bits and grouping follows numeric semantics.

### 🖥 UI and embedded pages

- **Embedded page JS bridge**: inline icons in source content can open the site's own HTML, and scripts in that page evaluate back in the same book-source engine scope (reusing bound script globals and deterministic replay), so comment pages are no longer blank.
- **HarmonyOS embedded page layout**: fixed "desktop-sized page / flat and unselectable"; panels lay out to the component width, with height and corner radius read from the source declaration and MD3 alignment.
- **Scope hints**: comic / novel settings panels note "applies to this work only", the player explains scope on "reset this video's settings", and entry descriptions now say "Global default:".
- **Selection toolbar**: horizontal scrolling performance improved (the repaint boundary moved outside the scroll view) and the comment entry moved forward so it is visible without scrolling.
- **Unified failure display**: search and discovery failures share "load failed + source·first cause + details + retry".
- **Other**: source age rating is a colour dot before the name; home widgets deduplicate and hide adult entries under age restrictions; crash logs include the runtime log preceding the crash and mirror native crash scenes.

### 🐛 Other fixes

- On HarmonyOS, chapter parsing on the detail page now yields the main thread in batches, fixing long parses being killed for blocking; the source-list search box no longer dismisses the keyboard after typing; probe stop takes effect immediately; local item deletion distinguishes "delete record" from "delete file"; progressive TOC batches merge by chapter URL so late old batches cannot overwrite the final version; the main playlist no longer treats variant URLs as body content.

### 🧪 Tests & limits

- New tests cover search merging / concurrency gate / probing / replay order / charsets / parser parity; `dart analyze lib` reports 0 errors.
- A few charsets (Shift_JIS is treated as Windows-31J) and Java capabilities remain intentional approximations; WebView / embedded page paths need on-device verification; `flutter_js` has no interrupt handle for pure-computation loops.

---

## ⬆️ Install & upgrade

- This is a branch test build; Android / Windows / Linux / macOS / iOS / HarmonyOS artifacts ship in the same pre-release.
- The same signing key applies, so overwrite-install works. The HarmonyOS HAP remains unsigned and must be signed before sideloading.

## 📄 Disclaimer

- NexHub ships no content sources. Everything comes from sources you import yourself; verify each source's legality and safety before use. You bear the risk of using them.
