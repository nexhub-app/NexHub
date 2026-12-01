# NexHub v4.0.0-beta.5 (pre-release)

> All-in-one media aggregator (anime / manga / novels / video) — Source-as-Plugin · co-created community.

---

## The fifth 4.0 test build

beta.5 focuses on **source management** and further book-source engine alignment: sources can be grouped, collapsed, dragged and moved; import / export / search failures are far more visible; login credentials moved to platform secure storage; and a large batch of rule, charset and networking details are aligned with the reference semantics. Also: smoother live playback, a support page and a gentle Star reminder. 29 commits since v4.0.0-beta.4.

> - **Still built from the `feature/legado-booksource-compat` branch**, not merged into main; version v4.0.0-beta.5.
> - **Compatibility**: existing sources, bookshelves / favorites / reading progress are unaffected; book-source changes are semantic alignment, so old sources need no edits.
> - **Beta reminder**: when parsing fails, use Runtime Log → Export log file to report.

> ⚠️ **This app ships with no content sources.** It is empty on first launch. Import at least one source JSON before you can see anything. Sources are shared by the community; assess their compliance and legality yourself.

---

## ✨ What's new

### 🗂 Source management: groups, ordering, import and export

- **Source groups**: the management page and online list show one rounded card per group, collapsible with remembered state; long-press reorder inside a group, and groups with more than 100 rows are truncated behind "show all" to avoid freezing large libraries.
- **Move to group**: a new "Move to group" action on source tiles, with a group manager plus naming / assignment dialogs. Searching flattens the list into the ordinary layout (no dragging) to avoid misplacement.
- **Safer drag ordering**: only visible sources are reordered within their original slots — hidden sources no longer get pushed to the end; a source-declared custom order is merged into the initial order on load.
- **No more silent import drops**: structural errors and missing URL / name are collected into a problem list and cancel the whole batch; the import preview labels new / updated / already-present (skipped), and updates keep enabled and hidden states.
- **Flexible export**: export from either the source manager or the plugin manager — all / enabled only / selected sources. The picker supports search and select-all scoped to the current filter.
- **Visible search failures**: a failing source no longer masquerades as "no results" — a tappable banner lists each source and its failure reason (selectable text); sources that failed verification are recorded too.

### 🔐 Credentials and configuration

- **Login credentials in secure storage**: book-source login info and headers moved to platform secure storage; old plaintext is migrated and removed, with a logged plaintext fallback if secure storage is unavailable.
- **Saving no longer drops fields**: toggling enabled / hidden or editing a source preserves `cdn`, image transforms, media host rewrites and extra UA instead of silently clearing them; saving invalidates JS runtimes, discovery state and rate-limit windows according to what changed.
- **Lenient scalar parsing**: books, chapters, search items and rule models use Gson-like conversions for strings / numbers / booleans / lists / maps, so a type drift in one field no longer kills the whole source.
- **Readable crypto errors**: empty or invalid ciphertext, empty transformation, bad padding or wrong key now throw with a readable JCE-style message.

### 🧩 Book-source engine: another batch of alignment

- **Charsets**: GB18030 four-byte ranges added; UTF-16 handles BOM / big-endian and replaces invalid bytes; `java.timeFormatUTC` follows JDK formatting; unknown charsets throw explicitly instead of silently falling back to UTF-8.
- **Regex**: block / script property tables completed (including extended Han ranges), `(?x)` comments and `(?u)` checks supported, nullable possessive quantifiers rejected explicitly, and multi-range groups wrapped correctly.
- **Request construction**: the Jsoup chain keeps arbitrary methods (PUT / PATCH no longer degrade to GET), forms encode with the requested charset, bodies are truncated by UTF-8 byte limit; header names are normalised and multipart keeps binary and part-level headers.
- **Response and session**: response metadata covers status / message / timing / content type; WebView writes metadata too; `loginCheck` can replace the whole response (url / headers / message / timing); WebView enables DOM storage, mixed content and blocks images for non-scraping loads.
- **Cache and state ownership**: detail / search / chapter caches are keyed by source + address, so switching sources cannot cross-contaminate; changing the TOC URL clears the stale detail body; HTTP redirects are a distinct fact bit; rate windows prune by their own interval and discovery kinds refresh uses a single-flight guard.
- **Evaluation bindings**: `book = null` is published when there is no book context; list items and whole-page fallbacks carry source and URL-stage variables before evaluation; bindings not injected this round are reset to undefined; failed `jsLib` is no longer cached as applied and retries rebuild a clean scope.
- **Other**: `java.getCookie` entry added; `getBytes` / Base64 strict decoding and index bounds aligned; golden tests for TOC merge / dedupe; empty first pages no longer bail out; symmetric-crypto error surface and an author-fallback switch for empty recommendations (on by default).

### 📺 Smoother live playback

- A "smoothness first" profile plus HLS compatibility; edge positions are caught up and the stream reopened, with tiered watchdog thresholds — less stalling and shorter recovery after a drop.

### ❤️ Support and Star reminder

- A support page with donation cards and save-to-album; the support explanation is now page 0 of the swipeable home area, with mouse / pen dragging and arrow navigation on desktop.
- A gentle Star reminder: at most one prompt after an hour of cumulative foreground use, up to three times, with "later" and "never" options; only on an idle home page (~8s), never interrupting reading or playback. Decision snapshots go into the log.
- README splits platform support and HarmonyOS instructions into separate docs, and adds a contributor list plus Star history chart.

### 🧪 Tests & known limits

- New tests cover GB18030, regex, lenient scalars, source import ordering, config round-trip, JSONPath null and TOC dedupe; `dart analyze lib` reports 0 errors.
- A few Java capabilities remain intentional supersets or need host changes; `flutter_js` has no interrupt handle for pure-computation loops; WebView paths still need on-device verification.

---

## ⬆️ Install & upgrade

- This is a branch beta; Android / Windows / Linux / macOS / iOS / HarmonyOS artifacts ship in the same pre-release.
- The same signing key applies, so overwrite-install works. The HarmonyOS HAP remains unsigned and must be signed before sideloading.

## 📄 Disclaimer

- NexHub ships no content sources. Everything comes from sources you import yourself; verify each source's legality and safety before use. You bear the risk of using them.
