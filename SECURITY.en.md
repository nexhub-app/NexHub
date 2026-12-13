[简体中文](./SECURITY.md) | **[English](./SECURITY.en.md)**

# Security Policy

> We take security reports seriously. **Do not report vulnerabilities in a public issue** — that hands the risk to everyone before a fix exists.

---

## 1. Supported versions

| Version | Status | Accepts security reports |
| --- | --- | --- |
| `v4.0.0-beta.x` (current pre-release) | Active development | ✅ Yes, handled first |
| `v3.6.0` (latest stable) | Maintained | ✅ Yes |
| Older versions | Unmaintained | ❌ Upgrade and reproduce first |

All platform builds (Android / iOS / Windows / macOS / Linux / HarmonyOS) follow the table above. Please reproduce on the **latest release** whenever possible.

---

## 2. How to report

**Preferred: GitHub private vulnerability reporting**

1. Open this repository's **Security** tab;
2. Click **Report a vulnerability**;
3. Describe the impact and reproduction steps.

Only maintainers can see this report, which makes it safe for exploit details.

**Fallback**: if the button is unavailable, open an issue that says **only** "security issue found, need a private channel" plus a way to reach you, and a maintainer will move the conversation to a private channel. **Never post vulnerability details, a PoC, or affected endpoints in a public issue.**

### Please include

- Affected version (`Settings → About`) and platform;
- Vulnerability class and impact (data disclosure / privilege escalation / RCE / DoS …);
- Minimal reproduction steps, plus logs, screenshots, or a PoC if available;
- Whether the issue has been disclosed publicly anywhere.

### Response expectations

This project is maintained by volunteers and offers no commercial SLA, but aims for:

| Stage | Target |
| --- | --- |
| Acknowledgment and initial triage | Within 3 business days |
| Preliminary verdict (valid / invalid / need info) | Within 7 business days |
| Fix or mitigation | Within 30 days (progress shared for complex issues) |

If you hear nothing within those windows, a polite ping in an issue is fine — again, without details.

---

## 3. In scope

- Memory-safety, logic, authorization, and path-traversal bugs in app code (backup import/export, downloads, cache, log paths);
- **JS sandbox escapes**: an embedded source script breaking out of the sandbox, reaching capabilities outside it, or reading/writing arbitrary local files;
- **Credential and privacy leaks**: keys, tokens, or signing passwords in this repository; sensitive data unexpectedly landing in logs, crash reports, or backup files;
- **Networking flaws**: TLS verification bypass, incorrect certificate/SNI handling that enables MITM, misuse of proxy or DoH configuration;
- **Update and external data channels**: tampering with announcements, update checks, or feed fetching that leads to code execution or data poisoning;
- **Dependency vulnerabilities** that are actually exploitable in this project;
- **Intents / deep links / external opens** that lead to code execution or data exfiltration via deep links, external files, or WebView bridges.

## 4. Out of scope

- **Source content and legality**: sources are user-imported; the sites they point at, and the legality or copyright status of that content, are the responsibility of the source provider and the user;
- **Third-party site behavior**: the target site's own security, anti-scraping measures, or content accuracy;
- **Attacks requiring physical access, root/jailbreak, or admin rights**;
- **Social engineering**, phishing sites, or impersonated release channels (always download from this repository's Releases page);
- **Unmaintained versions**;
- Pure UI/UX issues, missing features, or typos (use a regular issue);
- Scanner output with no demonstrated impact (e.g. a version-number-derived dependency alert for a CVE that does not affect this project).

---

## 5. Known design trade-offs (not vulnerabilities, but be aware)

These are deliberate trade-offs in the current implementation. Suggestions for hardening are welcome; no need to re-report them as vulnerabilities.

1. **Local credential storage**: subscription accounts and some service credentials are stored locally on the device without strong hardware-bound encryption. On a compromised device (rooted / jailbroken / app data readable), that data's confidentiality is not guaranteed. This repository contains **no real credentials**.
2. **The JS sandbox is not a hard isolation boundary**: embedded source scripts run in a JS engine sandbox that can make network requests and parse content, but it should not be treated as a reliable defense against arbitrary malicious code. **Do not import sources of unknown origin.**
3. **Source-level network power**: to adapt to various networks, the app supports custom hosts, SNI, DNS, and proxy configuration. Imported sources can use these indirectly — enable them only for sources you trust.
4. **Backups contain personal data**: exported backups may include history, favorites, settings, and source configs. Store them safely; never upload them publicly.

---

## 6. Hardening advice for users

- Download only from **this repository's Releases page** and verify checksums/signature notes where published;
- Do not import sources of unknown origin; be wary of sources demanding unusual permissions or contacting suspicious endpoints;
- Keep the app up to date;
- Avoid signing into third-party accounts on untrusted devices;
- If something looks wrong (unexpected network activity, abnormal battery drain), keep the logs and report privately as described above.

---

## 7. Disclosure and credit

We follow **coordinated disclosure**:

1. After a report is accepted, both sides agree on a fix timeline;
2. Details may be published once a fixed release ships;
3. Reporters are credited in release notes / acknowledgements by default (anonymity available on request);
4. Please do not publish details or a PoC before the fix is released.

Thank you to everyone who helps make NexHub safer.

<p align="center">NexHub · sources as plugins · built with the community</p>
