<p align="center">
  <img src="assets/Ubuntu-Server-Wi-Fi-USB.png" alt="Ubuntu Server Wi-Fi USB icon" width="128">
</p>

# Ubuntu Server Wi-Fi USB

Make an Ubuntu Server install stick that joins your Wi-Fi by itself, for laptops and PCs with no network cable.

![Version](https://img.shields.io/badge/version-v1.05-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Ubuntu-Server-Wi-Fi-USB)

## ✨ Features

Ubuntu Server Wi-Fi USB is a PowerShell/WPF tool that makes an Ubuntu Server install USB stick which already knows your Wi-Fi. Out of the box, the Ubuntu Server installer only offers Wi-Fi once it has installed its Wi-Fi software, and a server installed with no network has no Wi-Fi software at all, so a laptop with no network port ends up offline. This stick fixes both.

- **The installer joins your Wi-Fi by itself**: early on it switches Wi-Fi on, installs the Wi-Fi software straight off the stick and finds the laptop's Wi-Fi card.
- **The finished server stays on Wi-Fi**: it gets the Wi-Fi software and your Wi-Fi settings before the first restart, with **SSH** switched on so you can log in from your PC.
- **Every usual question is still asked** except the network one: disk, name, password and so on. The stick looks after the network, so the installer stays on your Wi-Fi. Nothing on the laptop is wiped until you choose the disk in the installer.
- **Download the newest Ubuntu Server LTS** from releases.ubuntu.com, checked against Ubuntu's own checksum, or use an ISO you have (24.04 or newer).
- **Wi-Fi saved on this PC**: pick a network Windows remembers and its name and password are filled in. Hidden networks too.
- **Safe with your disks**: only USB sticks are listed (never the disk Windows starts from), the stick is checked again just before it's wiped, and you're asked first.
- **Only change the Wi-Fi** on a stick it made before: new password or new house, no wiping, no admin.
- **Eject the stick** when it's done: safely removes it, like Safely Remove Hardware, so you can take it straight out.
- **English (UK) or (US)** language, keyboard and time zone. The stick sets the keyboard itself (the installer's keyboard screen is skipped); the language is the installer's first answer.
- **Turn off IPv6** (optional, off by default): the new server runs IPv4 only. No IPv6 address on the cable or the Wi-Fi (`link-local: [ ipv4 ]`, `accept-ra: false`), and IPv6 switched off in `/etc/sysctl.d/60-disable-ipv6.conf`.
- **Light or dark**: Light, Dark or the same as Windows.

## 🖼️ Screenshots

![Ubuntu Server Wi-Fi USB main window](docs/screenshots/main-window.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- Admin rights to wipe the stick (Windows asks once each time you make one).
- An Ubuntu Server ISO, 24.04 or newer (the first version whose installer reads its settings from the stick), and a USB stick of 4 GB or more.
- The laptop or PC must start in UEFI mode (nearly every one from 2012 on). Secure Boot can stay on.

## 📦 Installation

1. Download `Ubuntu-Server-Wi-Fi-USB-v1.05.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Ubuntu Server Wi-Fi USB.cmd** in the unzipped folder. It makes an **Ubuntu Server Wi-Fi USB** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Ubuntu Server Wi-Fi USB.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Ubuntu Server Wi-Fi USB v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Ubuntu Server Wi-Fi USB.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start Ubuntu Server Wi-Fi USB.
2. **Ubuntu Server**: choose your ISO, or press **Download the newest**.
3. **Your Wi-Fi**: type the network name and password, or pick a network under **Saved on this PC**.
4. **USB stick**: plug one in and choose it (press **Look again** if it isn't listed).
5. Press **Make the USB** and say yes to Windows' admin question. It takes a few minutes. When it's done, press **Eject the stick** and take it out.
6. On the laptop: switch on pressing the boot menu key (F9 on HP, F12 on Dell and Lenovo), choose the stick, then **Try or Install Ubuntu Server**. The installer joins your Wi-Fi by itself; answer its questions as usual. On the disk screen, wait about 20 seconds before pressing **Done**: the installer may still be checking the disks, and pressing Done too soon can crash it.
7. At **Reboot Now**, take the stick out. The server joins your Wi-Fi every time it starts. Log in from your PC with `ssh yourname@servername`.

### What goes on the stick

On top of Ubuntu itself:

| File | What it does |
| --- | --- |
| `autoinstall.yaml` | Read by the Ubuntu installer. Keeps every usual question except network (`interactive-sections` lists them; the installer's network screen would drop the Wi-Fi), sets the network to your Wi-Fi, and gives first answers for SSH, language and keyboard. |
| `usb-wifi/find-wifi.sh` | Runs first: finds the Wi-Fi card's name (like `wlp2s0`), as Ubuntu sets up Wi-Fi by the card's real name. |
| `usb-wifi/finish.sh` | Runs last: makes sure the new server has `wpasupplicant` (from the stick, no internet needed) and your Wi-Fi in `/etc/netplan`, and marks network cable sockets optional so the server doesn't wait 2 minutes at every start for an unplugged cable. |
| `usb-wifi/60-wifi.yaml` | The Wi-Fi settings `finish.sh` gives the new server if the installer didn't. |
| `usb-wifi/no-ipv6` | Only there when **Turn off IPv6** is ticked: tells `finish.sh` to switch IPv6 off on the new server. |

Your Wi-Fi password is in `autoinstall.yaml` and `60-wifi.yaml` on the stick, so wipe or remake the stick before you lend it to anyone.

## ⚙️ Configuration

**Where settings live:** `%APPDATA%\Ubuntu Server Wi-Fi USB\settings.json` (the ISO, the Wi-Fi name and your choices, never the Wi-Fi password) and a log. Help explains every option.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Ubuntu is a trademark of Canonical Ltd. This tool isn't made or endorsed by Canonical.

Created by Jason Rhodes, built with Claude (Anthropic).
