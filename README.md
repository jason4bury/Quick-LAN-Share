<p align="center">
  <img src="assets/Quick-LAN-Share.png" alt="Quick LAN Share icon" width="128">
</p>

# Quick LAN Share

Share a folder with the phones, tablets and computers on your home network: they open a web page and download from it.

![Version](https://img.shields.io/badge/version-v1.02-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Quick-LAN-Share)

## ✨ Features

Quick LAN Share is a PowerShell/WPF tool that shares folders from your PC as a simple web page on your home network, so any phone, tablet or computer on the same home network can open or download the files. Nothing is installed on the other device and nothing goes through the internet.

- **Scan and go**: press Start sharing and scan the QR code with a phone's camera, or type the address shown into the web browser on a computer.
- **A page for any browser**, laid out for phones: the shared folders and everything in them, a find box, sort by name, newest or biggest, picture tiles, and open or download any file. Videos and music play in the browser and can be skipped through. It follows the phone's light or dark setting.
- **Safe by design**: read-only (nothing on the PC can be changed from the page), only devices on your home network get an answer, hidden and system files are left out, and links can't reach anything outside the shared folders. An optional PIN keeps other people on the Wi-Fi out.
- **Stops when you want**: Stop sharing, close the app, or let it stop by itself after 15 minutes to 4 hours.
- **Help getting through**: shows whether Windows treats your network as Private, and adds a firewall rule for the port when it's needed (Windows asks for permission once).
- **Activity**: which device opened the page and what it downloaded.
- **Light, dark or the same as Windows**, slim scroll bars, Help (F1) and About.

## 🖼️ Screenshots

![Quick LAN Share main window](docs/screenshots/main-window.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- Phones, tablets or computers on the same home network as the PC, with a web browser.

## 📦 Installation

1. Download `Quick-LAN-Share-v1.02.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Quick LAN Share.cmd** in the unzipped folder. It makes a **Quick LAN Share** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed, except a firewall rule if you press **Let devices through the firewall**. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Quick LAN Share.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Quick LAN Share v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Quick LAN Share.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

`tools\Make-Icon.ps1 -Colour '#RRGGBB'` redraws the icon in the app's colour.

## 🚀 Usage

1. Start Quick LAN Share (the shortcut, the Start menu, or **Quick LAN Share.cmd**).
2. **Add folder...** for each folder you want to share. **Name on the page** changes what the other devices see it called.
3. Tick **Ask for a PIN on the other device** if other people use your Wi-Fi.
4. Press **Start sharing** and scan the QR code with a phone's camera, or type the address shown into the web browser on a computer. Tap or click a file to open it, or **Download** to save it.
5. Press **Stop sharing** when you're done (closing the app stops it too).

If Windows asks whether Windows PowerShell can use the network, tick **Private networks** and press **Allow**. If the other device still can't open the page, see **Help**. If a security program such as ESET runs your firewall instead of Windows, add a rule in it that allows incoming TCP on the port shown under Options (8090 to start with).

## ⚙️ Configuration

**Where settings live:** everything Quick LAN Share stores is in `%APPDATA%\Quick LAN Share\`. It stays on your PC and is never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch it.

- `settings.json`: the shared folders, the port (8090 to start with), the PIN and the options.
- `activity.log`: what was downloaded, when and by which device.
- `Quick LAN Share.log`: when sharing started and stopped, and anything that went wrong.

**Settings** has this app's own look (Light, Dark or the same as Windows).

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes. The QR code encoder follows Project Nayuki's QR Code generator library (MIT): see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

Created by Jason Rhodes, built with Claude (Anthropic).
