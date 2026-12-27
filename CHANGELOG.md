# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.07] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Options, Making the stick, On the laptop and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.06] - 2026-12-26

### Changed
- Easier-to-see scrollbars in the light look: the scrollbar handle is darker, so it stands out from the page. The dark look is unchanged.

## [1.05] - 2026-12-26

### Fixed
- If Windows can't list the saved Wi-Fi networks, the app now writes why in its log instead of saying nothing.

### Changed
- Tidied the code: the few places where the app deliberately lets a small problem pass (for example when Windows has no light/dark setting to read) now say why. Nothing you see changes.

## [1.04] - 2026-12-26

### Changed
- **Download the newest**: if releases.ubuntu.com doesn't answer within 15 seconds, or the ISO download gets nothing at all for 60 seconds, the app stops waiting and says so, instead of waiting for ever. A slow download still finishes.

## [1.03] - 2026-12-25

### Changed
- **Help** now names every button: Choose ISO... and Look again.

## [1.02] - 2026-12-25

### Changed
- **Help** has a Language, keyboard and time zone part: what each of the three choices sets, that the installer no longer asks about the keyboard, and that the language and SSH can still be changed on the installer's screens.

## [1.01] - 2026-12-20

### Fixed
- The install no longer waits for ever after the last question: the stick now sets the keyboard and the package mirror itself (`keyboard` and `apt` left out of interactive-sections), as the installer left both 'not configured' after their screens and would not start.
- The install no longer sits forever on Installing system after the last question: the stick now leaves the installer's OEM step to run at the normal time (`oem` added to interactive-sections).

### Added
- A tip in the done steps, the Help and the README: on the installer's disk screen, wait about 20 seconds before pressing Done (pressing it while the installer is still checking the disks can crash it).
- Eject the stick button on the done message, after Make the USB and Only change the Wi-Fi: safely removes the stick (like Safely Remove Hardware, no admin) and says when it's safe to take out.

### Changed
- The installer no longer asks about the keyboard: the stick sets it from the Language choice. The third Language option is now called "Language: let me choose (US keyboard)".

## [1.00] - 2026-12-19
First release.

### Added
- Makes an Ubuntu Server (24.04 or newer) install USB stick from an ISO: FAT32, starts on UEFI PCs with Secure Boot on.
- Adds an autoinstall.yaml so the installer switches Wi-Fi on, installs the Wi-Fi software from the stick and joins your Wi-Fi by itself, while still asking every usual question except the network one (the installer's network screen would drop the Wi-Fi).
- Makes sure the finished server has the Wi-Fi software and your Wi-Fi settings, so it joins your Wi-Fi after the restart, and marks network cable sockets optional so it doesn't wait 2 minutes at start-up for an unplugged cable. SSH switched on (can be unticked).
- Download the newest Ubuntu Server LTS from releases.ubuntu.com, checked against Ubuntu's checksum.
- Fills in the name and password of a Wi-Fi network saved on this PC. Hidden networks.
- Only lists USB sticks (never the disk Windows starts from), checks the stick again before wiping, one admin prompt.
- Only change the Wi-Fi on a stick it made before (no wiping, no admin).
- English (UK) or (US) language, keyboard and time zone as the installer's first answers.
- Turn off IPv6 on the new server (optional, off by default): IPv4 only on the cable and the Wi-Fi, and IPv6 switched off in the system.
- Help (F1), Look again (F5), Light/Dark/same as Windows.
