<div align="center">

# MTerm

**Fast SSH client for Android, Windows & iOS, built with Flutter**<br>
Terminal, SFTP, port forwarding, snippets, one-tap 3X-UI / Marzban commands and fingerprint lock.

[![Latest release](https://img.shields.io/github/v/release/mojix4/mterm-releases?label=latest&color=2ea44f)](https://github.com/mojix4/mterm-releases/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/mojix4/mterm-releases/total?color=blue)](https://github.com/mojix4/mterm-releases/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-yellow.svg)](LICENSE)

### [⬇️ Download MTerm](https://github.com/mojix4/mterm-releases/releases/latest) · [🌐 Website](https://mojix4.github.io/mterm-releases/)

</div>

---

## About

MTerm is a pocket SSH terminal for managing your own Linux servers, especially VPSes running panels such as 3X-UI or Marzban. Add a server once and connect with one tap. No account, no middle server: the app connects straight from your device to your server.

This is the source code. Ready-to-install builds (Android APK, Windows ZIP, unsigned iOS IPA) are published to **[mojix4/mterm-releases](https://github.com/mojix4/mterm-releases/releases/latest)**, which also has the full feature list and install steps.

**Highlights**
- Full xterm-256color terminal, multiple sessions, customizable key bar and smart text selection
- Password or SSH key login, Quick Connect, saved servers, Keychain, jump host, SOCKS5 proxy
- SFTP file manager with built-in editor, port forwarding (local, remote, SOCKS5)
- Server tools: live status, processes, services, Docker, Cron, domains & SSL, one-tap security check
- Ready-made commands for server admin, 3X-UI, Marzban, Kariz and BackPack; your own snippets
- PIN / fingerprint lock, host key verification, encrypted backup, 9 languages, light / dark theme

## فارسی

<div dir="rtl">

ترمینال SSH سبک و سریع برای اندروید، ویندوز و iOS، شبیه Termius: اتصال یک‌لمسی، مدیریت فایل (SFTP)، Port forwarding، دستورات آمادهٔ 3X-UI و Marzban، ابزارهای سرور و قفل با اثر انگشت.

این ریپو کد برنامه است. فایل‌های نصب (APK اندروید، زیپ ویندوز و IPA آیفون) در **[mojix4/mterm-releases](https://github.com/mojix4/mterm-releases/releases/latest)** منتشر می‌شوند.

</div>

## Build

```bash
flutter pub get
flutter test --exclude-tags golden
flutter build apk --release        # or: flutter build windows / flutter build ios --no-codesign
```

Pushes to `main` are built by GitHub Actions; a new release is published to mterm-releases when the `version:` in `pubspec.yaml` is new.

## Credits / اعتبار

ابزارهای سرور MTerm (داکر، کرون، دامنه و SSL، تاریخچه و بخشی از بررسی امنیتی) با الهام از
[ZentraDeck](https://github.com/CyberRhythm/ZentraDeck) دوباره با Dart نوشته شده‌اند و بعضی از دستورها و بررسی‌های آن را به کار می‌برند.

MTerm's server tools (Docker, Cron, Domains & SSL, History and parts of the security check) re-implement in Dart
command flows and checks from [ZentraDeck](https://github.com/CyberRhythm/ZentraDeck),
MIT License, Copyright (c) 2026 Amir Hamrang (CyberRhythm). The full license text is in the app under Settings > About > Licenses.

## License

[MIT](LICENSE) © 2026 mojix4
