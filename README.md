# Islet: a Dynamic Island for the Mac

A native SwiftUI + AppKit menu bar app that turns the notch into a live, interactive island. At rest it waits just inside the notch, whose size it reads from macOS; activities and the open island grow out of it and return to it. On displays without a notch it draws a matching black island at the top of the screen.

## Features
| | |
|---|---|
| **Now Playing** | Works with any app that reports Now Playing info: Music, Spotify, Safari, Chrome, Brave, Podcasts and more. Shows cover art, a scrubbable progress bar, previous / play-pause / next controls and an equaliser tinted with the artwork colour. While music plays, the collapsed island shows the cover art and the equaliser. |
| **Calendar** | Week strip plus your next events (EventKit). |
| **File shelf** | Drag files onto the notch to park them, then drag them back out. Double-click to open. Supports AirDrop, Reveal in Finder and Copy Path. |
| **Clipboard history** | Your last 30 text clips. Click one to copy it again. Content marked as a password or private is never stored. |
| **Timer** | Preset and custom countdowns. The time stays beside the notch while it runs. |
| **Mirror** | Camera preview. The camera turns off when the island closes. |
| **Scores** | Live NBA, Premier League, La Liga and Champions League scores. Star a team and its live game sits beside the notch with the match time (several games take turns, 30 s each), with alerts for goals (and who scored), breaks and final scores. The Scores tab opens on your teams, with every game a click away. Off until turned on in Settings. |
| **Live activities** | Volume, charging and low battery, camera or microphone in use, and Bluetooth devices connecting or disconnecting (AirPods, Beats, keyboards…). |
| **Behaviour** | Opens on hover (adjustable delay) or click, on the tab used last, collapses when the pointer leaves, has a pin to keep it open, haptics, island size fine-tuning (±2 pt, never smaller than the notch), Reduce Motion support, launch at login and a Settings window. |

## Install
1. Download the `.dmg` from the [latest release](https://github.com/ojuko-hash/Islet---Dynamic-Island-app-for-Mac/releases/latest), open it and drag Islet to Applications.
2. Open Islet. Because it isn't notarized by Apple, macOS blocks it the first time: click Done, then go to System Settings > Privacy & Security, scroll down to the message about Islet and click Open Anyway.

Needs macOS 14 or later, on Apple Silicon or Intel. To avoid the warning, build it yourself as below.

## Build & run
Requires macOS 14+ and the Xcode Command Line Tools (not Xcode itself; `Scripts/sdk.sh` picks an SDK that works without it).

```bash
./build.sh --run              # build ./build/Islet.app and launch it
./build.sh --install --run    # copy to /Applications and launch
```

The capsule icon in the menu bar opens Settings, shows or hides the island, and quits the app.

`Scripts/test.sh` runs the self-tests and renders every state of the island. It uses a copy of the app with its own settings, so yours aren't touched. The scores test reads the live feeds, so it needs a connection.

## Notes
- The app is ad-hoc signed. macOS may ask again for Calendar, Bluetooth and Camera permission after each rebuild.
- Since macOS 15.4, Now Playing data is only available to Apple-signed processes. Islet loads a small helper library (`Helper/IsletMediaHelper.m`) into `/usr/bin/perl` to read it. That includes the cover art players supply, such as YouTube Music's cover in Brave, Chrome or Safari. It waits for change notifications rather than polling. If the helper can't load, Islet falls back to an osascript bridge, which can't read browser cover art.
- If a player provides no cover art, Islet shows the app's icon.
- On Macs without a notch, the island hides while a full-screen app is showing so it doesn't cover tabs or toolbars.
- On notched Macs, the island hides while a browser plays a video in full screen, and stays hidden if you pause. It recognises this from window positions and from the browser asking macOS to keep the display awake, so it needs no permission. It checks once a second, only while a browser is full screen.
- Brightness alerts use the private DisplayServices framework, because macOS has no public one. If an update removes it, they stop appearing. macOS's own brightness display still shows. Keyboard-backlight changes aren't covered.
- Scores come from ESPN's unofficial, undocumented scoreboard feed (Apple Sports has no public API), so they may stop working if it changes. It is asked for whole leagues, never starred teams, without cookies: every 15 s while a starred team plays, every 20 s while the Scores tab is open during a game, otherwise not until the next start time (or 3 hours). With no starred teams it is asked only while the tab is open.
- Camera and microphone activity uses public device properties and needs no permission. macOS doesn't say publicly which app is using them.
- At rest the only repeating check is the clipboard's change counter (every 1.5 s, paused during sleep), because macOS has no clipboard-changed event.

## License
Copyright (C) 2026 Ojuko Oluwabamise

Islet is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It comes with no warranty. See [LICENSE](LICENSE).

Islet is an independent project, not affiliated with or endorsed by Apple, ESPN, Brave, or any league or club. Names and logos belong to their owners; team logos are loaded from ESPN when needed and aren't part of this repository.
