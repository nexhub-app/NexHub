[简体中文](./CONTRIBUTING.md) | **[English](./CONTRIBUTING.en.md)**

# Contributing to NexHub

> Thanks for helping out. This guide covers three things: **what you can contribute**, **the non-negotiable rules**, and **how to self-check before submitting**.

NexHub is open source under [Apache-2.0](LICENSE) and follows the usual open-source workflow: discuss first, then code, then submit in small steps.

---

## 1. Understand the design premise first

NexHub is built around **"sources as plugins"**: the app is only the engine (UI, reader, player, networking, resolver dispatch). **Where content comes from is decided by a source the user imports.**

Three non-negotiable premises follow:

1. **The app bundles no sources.** A fresh install is empty; content appears only after you import a source.
2. **Parsing logic lives only in source configs** (JSON with declarative selectors and/or embedded scripts) — never in the app's Dart code.
3. **The repo names no sites.** The public repository does not name specific sites and does not contain any source file that points at one.

If your change conflicts with any of the above, open a Discussion / Issue first instead of sending a PR.

These are not suggestions but preconditions for every implementation approach. Before touching the engine layer (networking, resolver dispatch, reader/player internals), open an Issue to align on the design boundary.

---

## 2. What you can contribute

| Type | Description | Entry point |
| --- | --- | --- |
| Bug report | Crashes, layout breakage, broken features | [Bug report](.github/ISSUE_TEMPLATE/bug_report.yml) |
| Feature request | Explain the problem you want solved | [Feature request](.github/ISSUE_TEMPLATE/feature_request.yml) |
| Documentation | Fixes and additions to guides | Direct PR |
| Translation | Chinese/English UI strings and docs | Direct PR |
| Code | Engine, reader, player, feeds, platform support | Issue first, then PR |
| Sources | Write, fix, or share a source | See below |

### Source contributions

Sources are what keep this project alive, but they are **not kept in this repo**:

- `plugins/builtin/` keeps only a `.gitkeep` placeholder; `*.json` sources are excluded via `.gitignore` and are **never merged here**;
- Sources are maintained by the community in separate repositories / share pages; when a site changes, only the source file changes and the app stays untouched;
- So: if a source fails to parse, report it to that source's author. Do not send a PR that hardcodes a site's parsing into the app.

See the source-authoring tutorial in the [Developer Guide](docs/developer-guide.en.md) and the online bilingual tutorial at <https://nexhub-app.github.io/website/>.

---

## 3. Non-negotiable rules

The following are **rejected without review**:

1. **No source files.** Files containing site URLs, selectors, or scripts under `plugins/**/*.json` must never be committed.

   > Note: `.gitignore` already catches these. If such a file shows up in your PR, it means the ignore rule was bypassed (or force-added) — please drop it.
2. **No site-specific parsing in app code.** No "site X only" Dart branches, regexes, or URL constants. Parsing capability is extended only through source configs.
3. **No specific site names** in code, comments, docs, or commit messages.
4. **No references to third-party implementations you referenced** (project names, repo URLs, author names). Implement features independently; upstream attribution belongs in [NOTICE](NOTICE) and the in-app acknowledgements screen.
5. **No secrets.** No keys, tokens, cookies, signing passwords, or personal account data — signing configs and store credentials stay local.
6. **No hardcoded user-facing copy.** All user-visible strings go through `lib/l10n/app_zh.arb` / `app_en.arb` (both languages kept in sync), not string literals in Dart.
7. **No paywall bypassing, cracking, hotlinking, or harvesting others' credentials.**
8. **Do not break existing platforms.** Shared-code changes must keep building against both the official Flutter SDK and the OpenHarmony fork (see "Cross-platform discipline").

---

## 4. Setup and workflow

### Requirements

- Flutter **3.47.0** (Dart 3.x);
- The native toolchains for your target platforms;
- `flutter doctor` with no blocking errors.

### Workflow

```bash
git clone https://github.com/nexhub-app/NexHub.git
cd NexHub
git checkout -b fix/short-description    # branch off main
flutter pub get
# ...make changes...
flutter analyze                   # must be 0 errors
git add lib/features/player/xxx.dart   # only your files, never git add -A
git commit -m "fix(player): fix audio/video desync after speed change"
```

- **Branches**: one PR does one thing. Use `feat/…`, `fix/…`, `docs/…`, `refactor/…`.
- **Commit granularity**: the smallest unit that builds and makes sense. Avoid a trail of `wip` commits; avoid mixing ten changes into one.
- **Never `git add -A`**: working trees here often contain local sources, build output, and personal config.
- **Never run `dart format` across the repo**: the existing tree is not format-clean, so a whole-repo run buries real changes in noise. Format only the lines you touched.

### Cross-platform discipline

- The main `pubspec.yaml` carries **official dependencies only**. OpenHarmony-specific deps and forks live in the `pubspec_overrides.ohos.yaml` template and are injected by `tool/ohos/prepare_ohos.sh`.
- OpenHarmony-only APIs (`Ohos*` types, `ohos:` arguments) **must not appear in shared code** — use runtime checks or a fallback layer.
- Platform detection goes through `PlatformService`; do not add a second platform enum.
- **Check `pubspec.lock` before committing**: it must not contain `source: path` dependencies outside the repo, or CI will fail elsewhere. Vendor unpublished local packages into `third_party/`.

---

## 5. Code conventions

- **State management**: Provider, following the existing layering (`lib/core` for capabilities, `lib/features` for product areas). No networking or storage logic inside widgets.
- **Reuse existing services** (networking, source repository, history, downloads, player) instead of building a parallel one.
- **Comments** explain *why*, not *what*, and never mention a site or a referenced implementation.
- **Copy**: add user-visible strings in the order "state → l10n key (zh + en) → implementation → build check".
- **UI**: use the existing design constants (`AppTokens`, `AppStatusColors`) instead of scattered magic numbers; follow the existing bottom-sheet conventions (scrollable, height-capped).
- **Failure handling**: network and parsing paths must fail gracefully (message + retry), never swallow errors silently.

---

## 6. Commits and pull requests

### Commit messages

Format: `type(scope): short summary`, body in Chinese (matching the existing history) explaining **what** changed and **why**.

- `type`: `feat` / `fix` / `refactor` / `perf` / `docs` / `style` / `test` / `build` / `chore`
- `scope`: module name, e.g. `player`, `comic`, `novel`, `video`, `rss`, `bangumi`, `shuyuan`, `local`, `settings`, `ohos`, `android`, `l10n`, `network`

```
fix(comic): keep reading progress after chapter switch in webtoon mode
docs(guide): add OpenHarmony signing steps
```

### PR checklist

- [ ] One concern only — no unrelated formatting or renames
- [ ] `flutter analyze` reports no errors
- [ ] No new/modified `plugins/**/*.json`, no source files
- [ ] No site names, referenced implementation names, internal codenames, or credentials
- [ ] New user-facing strings go through l10n (zh + en)
- [ ] `pubspec.lock` has no out-of-repo path dependencies
- [ ] Doc changes come in pairs (`xxx.md` + `xxx.en.md`)
- [ ] Shared-code changes build against both dependency sets
- [ ] PR description states: symptom / cause / fix / how you verified it (screenshots or logs welcome)

Please keep PR descriptions factual and direct. Reviews may point out problems bluntly; the reasoning will be explained.

---

## 7. What we will not accept

- Hardcoding a site into app code, or adding bundled/preloaded sources;
- Paywall bypassing, cracking, hotlinking, or credential harvesting;
- Forced commercialization that conflicts with the project (ads, built-in promotion, closed-source telemetry);
- Whole-repo reformatting, unrelated renames, or mass "cleanup" diffs;
- Commits touching only generated directories (`lib/generated/`) or build artifacts;
- Large unannounced refactors (open an Issue to align first).

---

## 8. Code of Conduct

By participating you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately per the [Security Policy](SECURITY.md) — never in a public issue.

<p align="center">NexHub · sources as plugins · built with the community</p>
