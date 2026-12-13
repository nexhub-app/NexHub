# NexHub v4.0.0-beta.8 (pre-release)

> All-in-one media aggregator (anime / manga / novels / video) — Source-as-Plugin · co-created community.

---

## The eighth 4.0 test build

beta.8 is a major upgrade to the **RSS experience**: updates are checked in the background, notifications arrive one per article and open straight into it, articles swipe between each other, and long titles no longer get truncated. It also continues to improve **source compatibility and hardening** (SOCKS proxies, request headers, secure-storage downgrade fix, and more). 24 commits since v4.0.0-beta.7.

> - **Still built from the `feature/legado-booksource-compat` branch**, not merged into main; version v4.0.0-beta.8.
> - **Compatibility**: no breaking data changes — existing sources, bookshelves / favorites / reading progress need no edits or re-import; the same signing key applies, so overwrite-install works.
> - **Beta note**: when reporting, use Settings → Advanced → Runtime Log → Export log file; include your device model and scenario to help pinpoint issues.

> ⚠️ **This app ships with no content sources.** It is empty on first launch. Import at least one source JSON before you can see anything. Sources are shared by the community; assess their compliance and legality yourself.

---

## ✨ What's new

### 📰 RSS: truly backgrounded, per-article notifications

- **Background auto-check (Android / HarmonyOS)**: feed updates are no longer checked only while the app is open. Android uses a system periodic task (15 min minimum); HarmonyOS uses a deferred task (subject to system quota), so checks still wake up in the background or after the process is reclaimed. A new "Background check" row in settings shows the system's effective interval and last result, with a retry if registration fails.
- **Notifications list actual articles**: no more "N new items" — article titles are listed directly; tapping opens that article (falls back to history if not cached). Privacy "hide notification content" still shows only a neutral message. More than 10 items in one batch collapse into "and N more".
- **One notification per article**: each article gets its own notification; tap the one you want. Notification IDs are stable per article, so repeated checks never produce duplicates.
- **Feed title fallback**: when a title is empty or just the URL, the last path segment is used as a readable title; a failed RSSHub fetch no longer leaves a long URL in the list.
- **RSSHub route subscriptions**: addresses starting with `rsshub://` are expanded with your configured RSSHub instance (preview shown as you type); switching instances migrates existing subscriptions over.

### 🔧 Source compatibility and parsing hardening

- **SOCKS proxies for sources**: a source declaring `socks4://` / `socks5://` now actually connects through the proxy (including auth and remote DNS), with no silent fallback to direct. Also fixes SOCKS5 in global network settings and per-source overrides.
- **Page host callbacks**: `@webjs` rules can synchronously call `java.ajax` / `get` / `post`; spontaneous `prompt` dialogs no longer stall headless rendering.
- **Font anti-scraping**: glyph keys now use outline coordinate strings, so the same glyph maps across different encodings.
- **Request headers**: silent rendering, direct fetch, verification pages and video sniffing now share the anti-hotlink / site / route header aggregation — fixing "list loads but player is blank".
- **Rule engine**: XPath predicates no longer silently match everything when unevaluable; Base64, cookie normalization, date formatting and explicit EC curve parameters align with host semantics; file operations join replay settlement instead of spinning until the budget runs out.
- **Probe keyword check**: when a source declares a search keyword, "Check availability" verifies results actually contain it.

### 🔐 Stability and security

- **Secure-storage downgrade is no longer permanent**: previously a single failed read/write (e.g. plugin not ready at startup) made credentials fall back to plaintext for the whole session. It now retries on the next access and returns to the encrypted path once secure storage recovers, clearing the plaintext copy.
- **Community files**: added a code of conduct, contribution guide and security policy (both languages), with GitHub private vulnerability reporting as the security channel.

---

## ⬆️ Install & upgrade

- This is a branch test build; Android / Windows / Linux / macOS / iOS / HarmonyOS artifacts ship in the same pre-release.
- The same signing key applies, so overwrite-install works. The HarmonyOS HAP remains unsigned and must be signed before sideloading.

## 📄 Known limitations

- A few paths (archive folder moves, WebDAV source refresh) still lack end-to-end automation and need on-device checks; pure-JS infinite loops still cannot be interrupted.
- Some parsing / compatibility changes have passed code-level parity checks; on-device and real-proxy acceptance still depends on actual use.

## 📄 Disclaimer

- NexHub ships no content sources. Everything comes from sources you import yourself; verify each source's legality and safety before use. You bear the risk of using them.
