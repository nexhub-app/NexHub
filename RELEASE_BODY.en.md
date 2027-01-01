# NexHub v4.0.0-beta.11 (pre-release)

> All-in-one media aggregator (anime / manga / novels / video) — Source-as-Plugin · co-created community.

---

## 🎊 Happy New Year 2027

Happy New Year! Another year has slipped by with all of you. Through 2026 we kept reworking sources, readers, the player and the interface — and so many of you took the time to test, report and push us to care about the details. Thank you for sticking around. In 2027 we hope NexHub gets out of your way a little more so you can get to the next chapter sooner; and may the stories you follow all get the endings they deserve, with no shows going on hiatus. Here's to another year of tinkering together.

---

## The eleventh 4.0 test build (the first build of 2027)

beta.11 ships 68 commits since v4.0.0-beta.10. The headline is a **full Material 3 Expressive UI upgrade** (pill and rounded shapes, segmented cards, spring motion; the home page becomes customizable widgets, plus an optional floating bottom bar). Appearance gains a **shell style** (solid / frosted glass / liquid glass) and **background styles** (solid / flowing / custom image), with adjustable top-bar glass; the **translation pipeline** gets a major upgrade; the player improves landscape orientation and landscape panels; desktop gains **custom keyboard shortcuts**; and fixes land for source announcements re-appearing after "don't show again" and old devices stuck in landscape.

> - **Compatibility**: no breaking data changes; old source JSON needs no re-import; settings are migrated automatically (old saves adapt to new defaults); the same signing key applies, so overwrite-install works.
> - **Beta note**: when reporting, use Settings → Advanced → Runtime Log → Export log file; include your device model and scenario to help pinpoint issues.

> ⚠️ **This app ships with no content sources.** It is empty on first launch. Import at least one source JSON before you can see anything. Sources are shared by the community; assess their compliance and legality yourself.

---

## ✨ What's new

### 🎨 UI upgrade: Material 3 Expressive

- **A fresh look**: a scene-aware Expressive theme and shared components (pill filter chips, rounded cards, lists, sheets, inputs), with segmented settings cards and spring transitions.
- **Customizable home page**: the home page is rebuilt from widgets you can toggle and reorder — recent reading, overview, active days, reading pace, reading trend and tools — with three stats modules stacked and a redesigned toolbar.
- **Optional floating bottom bar**: a new "Floating bottom bar" switch under Appearance → Basic appearance puts the bar in a rounded capsule above the content; it tucks away as you scroll down, springs back as you scroll up, and returns at the top or when switching tabs. Off by default.
- **Consistent across pages**: settings and sub-pages, reader and player sheets, RSS / media server / onboarding controls and browse entries all adopt the Expressive style; home, detail and source-manager tabs keep their familiar look, the online-list tab gets an underline style, and home and source-manager tabs join the frosted top bar.

### 🪟 Appearance and personalization

- **Shell style**: solid (default) / frosted glass (translucent blur) / liquid glass (refractive glass, falling back to solid where unsupported).
- **Background styles**: solid (follows Material You color), flowing (theme-color ambient glow) or a custom image; the image supports dimming, blur and "extract color" to seed the theme color ahead of Material You.
- **Fine glass tuning**: blur strength and opacity for the bottom / side bars; the top bar gets an always-on switch, its own opacity and its own blur strength (0–40); adjusting the top bar in solid mode switches it to frosted automatically.
- **Real top-bar blur**: the decorative tint is gone and content blurs through the top bar as it scrolls beneath; pushed pages such as Settings also show the background image.

### 🌐 Translation pipeline upgrade

- **Cheaper and steadier**: prompt prefix caching (a constant system prompt plus stability-ordered request content); token budget trimming, dual caps per chunk and pass-through for symbol-only segments.
- **Better whole-book understanding**: pre-scan splits out a book overview, chapter digests and a style guide; glossary entries gain reading / gender / type, with temporary terms and false positives filtered; Japanese ruby hints are injected and cleaned afterwards; chapter titles are translated separately.
- **More accurate and resilient**: refined-draft dedupe, adjacent-paragraph repetition guard, binary-search recovery for review failures, revision quote guard, local review word-boundary matching; request error handling understands richer rate-limit signals and fixes double calls after a circuit breaker opens and missing Chinese translation appendices on export.

### 🎬 Video player

- **Follow-video orientation fixed**: old saves that stored "lock landscape" migrate to follow-video automatically; orientation is decided only once the video is really ready, showing landscape first while the size is unknown; HarmonyOS landscape orientation dispatch and occasional channel timeouts are fixed.
- **Landscape panels slide in from the right**: speed opens as a vertical list above the control bar with an expand animation; subtitle / danmaku settings headers scroll with the content; episode selection becomes a list with horizontally scrolling source tabs.
- **Details**: the buffering spinner is concentric with the center play button; bottom sheets can be dragged taller or shorter via a short handle and remember the height.

### 📖 Novel and manga reading

- **Draggable sheet height**: reader setting sheets gain a short drag handle at the top; drag up or down to resize, remembered per screen.
- **Refreshed reader controls**: sheets, chips and buttons follow the Expressive style; chapter-list scrolling uses spring bounce and action buttons keep a fixed size.
- **Shortcuts (desktop)**: Settings → Playback & Reading → Shortcuts lets you customize player (7 actions), manga (10) and novel (5, with new keyboard page-turn / chapter / menu keys) bindings, with recording, conflict detection and per-item or full reset.

### 🔍 Search, lists and detail pages

- **Smoother search page**: source selection becomes a dropdown next to categories, and the category row scrolls horizontally; a new "Search condition display" setting switches between following scroll and auto-hide/show (collapses on scroll down, reveals on scroll up).
- **Consistent sizing**: the list page drops its width cap and fills the viewport; covers share one size and reserve the row's tallest title; the search box becomes a filled pill matching adjacent buttons.
- **Detail page**: metadata and tag groups show category labels and align with pills.
- **Small fixes**: extra gap at the top of the global RSS page, the home stats card touching phone edges, the top bar covering the first settings item, and the missing provider import on the cloud-sync settings page.

### 🧩 Source manager and source announcements

- **No more lag in the source manager**: per-row subscriptions plus lazily built group segments mean only the row that changed rebuilds; the toggle frame drops from about 221 ms to about 6.5 ms and the first-page build drops from 100 rows to about 11 (measured with 100 sources).
- **Low-spec group cards**: the background slab is inset to the card width, restoring side margins.
- **Source announcements**: "Don't show again" no longer re-appears after a restart; the documented behavior is a pop-up when entering or switching to a source (once per session; "Don't show again" skips persistently per source + updated time, and an updated source reminds again).

### 🛠 Other

- 19 new test files, 31 test files changed in total; `dart analyze lib` reports 0 errors.
- Windows prebuilt media-library archives and patch scripts are added; HarmonyOS patch packages are synced to the latest dependency versions.
- A HarmonyOS-only PiP argument that slipped into shared code during the UI iteration is reverted, restoring official-SDK builds.

---

## ⬆️ Install & upgrade

- Android / Windows / Linux / macOS / iOS / HarmonyOS artifacts ship in the same pre-release.
- The same signing key applies, so overwrite-install works. The HarmonyOS HAP remains unsigned and must be signed before sideloading.

## 📄 Known limitations

- Some visual effects (spring transitions, liquid glass, scroll hide/show) and background images may cost extra on low-end devices; turn them off or switch back to solid / plain color anytime in Settings.
- The auto-hide search conditions may feel slightly janky when scrolling results fast; switch back to "follow scroll" in Settings.

## 📄 Disclaimer

- NexHub ships no content sources. Everything comes from sources you import yourself; verify each source's legality and safety before use. You bear the risk of using them.
