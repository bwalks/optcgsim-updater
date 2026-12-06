# OPTCGSim Updater

A small macOS menu-bar app that tells you when a new [OPTCG Sim](https://optcgsim.com/) release is out and installs it with one click.

The Mac build of the sim doesn't update itself, so every release means downloading an ~800 MB zip, running the bundled `OPEN_ME_FIRST.applescript`, and dragging the app into Applications. This app watches for new releases and, when you click **Install Update**, does all of that for you.

<p align="center"><img src="Icon/icon_1024.png" width="160" alt="App icon"></p>

> Unofficial. Not affiliated with OPTCG Sim, Bandai, or the One Piece Card Game.

## Features

- **Background checks** – checks optcgsim.com every hour (configurable: 15 min – 6 h), on wake, and at launch. Starts automatically at login. Checks never download the sim; they only tell you a new version is out.
- **Update available notification** – you get one notification per new version, and the menu-bar icon fills in.
- **Installs only when you ask** – click **Install Update** in the status window or the menu-bar menu. The updater then:
  1. downloads the zip,
  2. unzips it and runs the bundled `OPEN_ME_FIRST.applescript` (clears the download quarantine so macOS lets the sim run),
  3. moves your current `/Applications/OPTCGSim.app` to a backup and puts the new one in its place.
- **Plays nice while you're in a game** – if OPTCGSim is open when you start an install, you get a notification and the install waits until you quit the sim.
- **Status window** – open it from the menu-bar icon (or by launching the app again) to see:
  - installed vs. latest version and last check time
  - live download progress
  - a link to the latest patch notes
  - a history of every version found, downloaded, and installed
- **Tells you when checks break** – if checks keep failing for a day (for example, the site changed its download link), you get a notification instead of silently missing updates.
- **Keeps itself current** – once a day it checks this repo's releases and lets you know when a newer version of the updater is out.
- **Skipped versions** – if you never install a version and a newer one comes out, the old one is marked *Skipped* in the history.
- **Your decks are safe** – the sim keeps decks and settings in `~/Library/Application Support/Batsu`, outside the app bundle, so replacing the app doesn't touch them.

## How it detects new versions

The Mac download link on optcgsim.com keeps the same URL; the file behind it is replaced for each release. The zip's top-level folder is named after the version (e.g. `1.45b_Mac/`), so the updater reads just the zip's directory (~70 KB, via HTTP range requests) to learn the version, without downloading the whole file. It re-reads the website on every check in case the link changes.

## Install

1. Download `OPTCGSim-Updater-1.2.0.zip` from the [latest release](../../releases/latest) and unzip it.
2. Move **OPTCGSim Updater.app** to `/Applications`.
3. The app isn't notarized, so clear the quarantine flag once before opening it:
   ```bash
   xattr -dr com.apple.quarantine "/Applications/OPTCGSim Updater.app"
   ```
4. Open it. Allow notifications when asked.

On first run it assumes the OPTCGSim already in `/Applications` is the latest version. Use **Reinstall latest** in the status window if it isn't.

The first time it replaces the sim, macOS may ask you to allow **App Management** for the updater (System Settings → Privacy & Security → App Management).

## Build from source

Requires macOS 14+ and the Xcode command-line tools.

```bash
./build.sh             # builds build/OPTCGSim Updater.app
./build.sh --install   # builds, copies to /Applications, and launches it
```

The icon is drawn by `Icon/make_icon.swift`; regenerate it with `swift Icon/make_icon.swift Icon/icon_1024.png` and rebuild `Icon/AppIcon.icns` with `iconutil`.

## Files it uses

| Path | Purpose |
| --- | --- |
| `~/Library/Application Support/OPTCGSimUpdater/state.json` | Installed version, settings, history |
| `~/Library/Application Support/OPTCGSimUpdater/updater.log` | Activity log (**Show log** in the window) |
| `~/Library/Application Support/OPTCGSimUpdater/backups/` | The previous OPTCGSim.app (one copy kept) |

## Uninstall

Quit it from the menu-bar icon, turn off **Run at login** first if you like, then delete `/Applications/OPTCGSim Updater.app` and `~/Library/Application Support/OPTCGSimUpdater`.
