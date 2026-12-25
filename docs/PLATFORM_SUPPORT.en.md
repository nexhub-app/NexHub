# Platform Support & HarmonyOS Notes

[简体中文](./PLATFORM_SUPPORT.md) | [English](./PLATFORM_SUPPORT.en.md) · [Back to README](../README.en.md)

---

## 1. Platform status

| Platform | Status | How to get it |
| --- | --- | --- |
| Android | ✅ Fully supported | APK from the Releases page |
| Windows | ✅ Fully supported | zip / installer from the Releases page |
| Linux | ✅ Fully supported | tar.gz / deb / AppImage from the Releases page |
| macOS | ✅ Fully supported | zip / dmg from the Releases page |
| iOS | ✅ Supported (unsigned IPA) | IPA from the Releases page (self-sign & sideload) |
| **HarmonyOS / OpenHarmony (arm64 device)** | ✅ Fully supported | Unsigned HAP from the Releases page (sign it yourself and sideload) |

---

## 2. 📱 HarmonyOS notes

The HarmonyOS (HarmonyOS / OpenHarmony, arm64 device) build is officially supported. Just like the Android / desktop builds, it is a **full "Source-as-Plugin" client**.

**Available on HarmonyOS**:

- Full source parsing & reading chain (including JS-scripted sources, native QuickJS bridge);
- Video playback (libmpv engine, same lineage as Android: playback speed / audio tracks / subtitles / anti-leech headers) with on-screen danmaku;
- Picture-in-picture (system floating window with control panel), system notifications, saving images into the system gallery (system confirmation dialog, permission-free), clipboard image paste;
- Offline TTS reading for novels (system CoreSpeechKit engine with speech rate / sleep timer / background playback) and self-hosted online HTTP TTS;
- Volume-key page turning in the reader (native key channel, long-press to repeat);
- Screen casting (native mDNS discovery), Material You dynamic color (live wallpaper-seed following), ECH acceleration (engine bundled in the HAP);
- Local persistence for favorites / download tasks / history (standalone file storage — survives force-kill);
- Bangumi login & sync (authorization completed in an in-app WebView);
- In-app updates (opens the browser on the Releases page for the new HAP).

**Installation**: sideloading on HarmonyOS requires signing on the device itself. Two paths: (1) install the QSStore installer app, then install and update NexHub from within it (recommended — the computer is only needed once, to sign the installer); (2) download `NexHub-ohos-arm64-unsigned.hap` from the Releases page and sign it with a desktop tool (Auto-Installer / HoKit) or DevEco Studio before installing. Release artifacts are consistently unsigned; signing is left to the user. Full steps, update notes and troubleshooting: [HarmonyOS install & update guide](./OHOS_INSTALL_GUIDE.md).

---

## 3. HarmonyOS: remaining platform differences

| Feature | Status on HarmonyOS | Workaround / notes |
| --- | --- | --- |
| Local folder import | Directory picking unavailable | Use "import files" to pick files one by one |
| Custom download directory / custom screenshot directory | System Downloads folder supported | Phones cannot pick arbitrary folders; choose between the app-private folder and system Downloads (`Download/<bundleName>`, visible in Files) |
| Plugin export / backup export | No directory picker | Saved through the system "Save as" / share sheet |
| Podcast background notification | Unavailable | In-app playback unaffected |
| Emulator (x64) | Video playback unsupported | The playback engine ships arm64-only; the ECH engine covers all three ABIs (x86_64 included) and works on x64 emulators; x64 debug builds bundle QuickJS / WebView native libs |

> These differences keep converging as system capabilities and upstream ports progress; fixes are noted in future release notes.
