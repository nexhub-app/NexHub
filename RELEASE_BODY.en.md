# NexHub v4.0.0-beta.9 (pre-release)

> All-in-one media aggregator (anime / manga / novels / video) — Source-as-Plugin · co-created community.

---

## The ninth 4.0 test build

beta.9 keeps refining **source compatibility**: a large batch of alignments across parsing rules, variable chains, network requests and crypto semantics (mostly edge cases that only a few sources hit), plus **local auto-backup**, **RSS auto-fetch full text with inline display**, and a **novel first-line indent toggle**. 25 commits since v4.0.0-beta.8.

> - **Still built from the `feature/legado-booksource-compat` branch**, not merged into main; version v4.0.0-beta.9.
> - **Compatibility**: no breaking data changes — RSS subscriptions and player settings now use separate file storage with automatic migration on first launch; old source JSON needs no re-import; the same signing key applies, so overwrite-install works.
> - **Beta note**: when reporting, use Settings → Advanced → Runtime Log → Export log file; include your device model and scenario to help pinpoint issues.

> ⚠️ **This app ships with no content sources.** It is empty on first launch. Import at least one source JSON before you can see anything. Sources are shared by the community; assess their compliance and legality yourself.

---

## ✨ What's new

### 💾 Backup and sync

- **Local auto-backup**: backs up all data to the app directory at a configurable interval, keeping only the most recent copies with automatic retry on failure. The import/export page lets you toggle it, set the interval and retention, back up now, and restore from a local backup list (with per-item deletion and a confirmation).
- **Simpler cloud-sync page**: "Backup content" is now a single card with direct checkboxes; redundant switches and status cards are gone. The highlight-notes switch defaults on, so returning users are not silently disabled.
- **Auto-sync actually triggers**: previously, if you had never uploaded, a missing baseline time meant auto-sync never fired. It now treats that as due immediately; a failed upload retries in 5 minutes instead of waiting a full cycle.

### 📰 RSS feeds

- **Auto-fetch full text, and see it**: new articles are auto-fetched after detection and displayed inline as soon as they arrive, instead of showing only a summary. The same applies when opening from a notification or when detection finds a new article.
- **List follows updates**: the feed list refreshes automatically when new articles are detected — no manual pull-to-refresh. Fetching runs only in the main isolate, so unread counts and notifications are not slowed down.
- **Safer fetching**: unattended fetches only allow ordinary web addresses and reject localhost / internal networks; fetches you trigger manually are unaffected.

### 📖 Novel reading

- **First-line indent toggle**: two-space paragraph indent, adjustable both in the reader and in global reading settings, applied to local imports and online sources alike. TTS and side-by-side translation strip the indent so sentences do not pause at the start.
- **Traditional/Simplified conversion fix**: enabling it no longer drops the chapter-title style.

### 🧩 Source compatibility and parsing (the bulk of this release)

- **Mirror switching takes full effect**: after switching mirrors, the player page, download sniffing, relative covers / video, login cookies, verification pages, web favorites and detail addresses all follow the active mirror instead of silently pointing at the default domain.
- **Variable chains aligned**: variable reads/writes and write-backs in list rules, details, login checks and discovery scripts follow the reference; dynamic image headers and cover/illustration decoding scripts can now read persisted source variables.
- **Concurrency and order**: concurrent TOC output now follows input order instead of completion order; duplicate review content is kept by sequence.
- **Network and sessions**: cookies from intermediate redirect hops are stored per hop (no more broken login / anti-bot sessions), cookie merging timing is corrected; source-header proxies and Content-Type now take part in request construction.
- **Encoding and filenames**: text without a charset is auto-detected as Big5 / GBK; filenames are percent-decoded, support more charsets, and strip URL option strings before extraction.
- **Rules / JSONPath / crypto**: JSONPath gains filter grouping, path comparison, set membership and regex, reverse slicing and null checks; a batch of Java semantics and tolerance details in XPath, Jsoup, Gson, SymmetricCrypto and Cipher are aligned.
- **Data storage**: RSS subscriptions and player settings move to separate file storage with automatic migration; these categories are also added to backups so exports no longer miss them.

### 🔧 Other

- Added a batch of parity assertions and unit tests (90+ across source-parsing rounds, 116 RSS, 57 backup, etc.); `dart analyze lib` reports 0 errors against the official dependency set.

---

## ⬆️ Install & upgrade

- This is a branch test build; Android / Windows / Linux / macOS / iOS / HarmonyOS artifacts ship in the same pre-release.
- The same signing key applies, so overwrite-install works. The HarmonyOS HAP remains unsigned and must be signed before sideloading.

## 📄 Known limitations

- Most parsing alignments come from static comparison; on-device and real-source acceptance still depends on actual use; some new tests need `flutter test` on your machine.
- Verify cross-device behavior of auto-backup and cloud sync on a small scale before relying on them.

## 📄 Disclaimer

- NexHub ships no content sources. Everything comes from sources you import yourself; verify each source's legality and safety before use. You bear the risk of using them.
