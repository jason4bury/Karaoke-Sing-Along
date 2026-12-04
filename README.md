<p align="center">
  <img src="assets/Karaoke-Sing-Along.png" alt="Karaoke Sing-Along icon" width="128">
</p>

# Karaoke Sing-Along

Sing along to your karaoke files: CD+G (MP3+G), LRC lyrics with their music, MIDI karaoke and karaoke videos, or to your own music with free timed words from LRCLIB, with a singers queue and a full-screen sing screen.

![Version](https://img.shields.io/badge/version-v1.01-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Karaoke-Sing-Along)

## ✨ Features

Karaoke Sing-Along is a PowerShell/WPF tool for a karaoke night at home: it plays the karaoke files you already have, or your own music with sing-along words from Get words, and shows the words big and clear, lighting up in bright yellow as they're sung.

- **CD+G / MP3+G**: the words and pictures from karaoke discs, as a `.cdg` beside its `.mp3`, or both inside a `.zip`. Drawn the way a karaoke machine draws them.
- **LRC lyrics with music**: an `.mp3`, `.m4a`, `.wav`, `.wma` or `.flac` with a `.lrc` of the same name. LRC files with word-by-word times light up word by word; plain ones line by line. The line before and the next two lines are shown too, with count-in dots after an instrumental break.
- **MIDI karaoke**: `.kar` files, and `.mid` files with words in them, played through Windows' own MIDI sound.
- **Karaoke videos**: `.mp4`, `.m4v`, `.mkv`, `.avi`, `.wmv` and `.mov`.
- **Sing along with your own music**: **Get words...** finds the timed words for the songs in your music folder, free from [LRCLIB](https://lrclib.net) (no account or key). It reads each song's artist and title from its tags (or its file name, or `Artist\Album` folders), checks the length matches, and saves the words as `.lrc` files in a **words folder of their own** (`Music\Karaoke Words` unless you pick another), never beside your music; your music files are only read. They show in the **Sing-along** tab with a SING badge and play with the original singers. Songs it already has words for are skipped, songs LRCLIB hasn't got are skipped for 30 days, and moved music is found again.
- **Your song list**: add your karaoke folders (subfolders are read too) and it lists every song by title and artist, from names like `SF001-01 - Artist - Title` (disc and track codes are left out; **Names** handles `Title - Artist` too). **Find** with **Clear**, sort by artist, title, most sung or type, **Favourites**, **Recently sung**, **Sing-along** and **Surprise me**.
- **Karaoke night queue**: **Add to queue...** asks who's singing (names used before are a click away). When a song ends the screen shows who's next; **Play next** starts them, or tick **Start the next song by itself**. Up, Down, Remove and Clear queue; the queue is kept if you close the app.
- **Sing screen**: the words full screen on a second screen or TV, so the singer sees only the words.
- Play, pause, stop, jump 10 seconds either way or anywhere with the bar, and volume. **Words sooner** and **Words later** nudge the words 0.2 seconds at a time if they light up too late or too early, remembered for each song. Keys: **Space**, **Left**, **Right**, **]** and **[**, **F11**.
- Big libraries are fine: the list is remembered, so it's there at once while the folders are read again in the background, and songs on a NAS that's switched off stay listed.
- Remembers the window's size and place; light and dark looks (or follow Windows), Help and an About box.

## 🖼️ Screenshots

![Karaoke Sing-Along main window](docs/screenshots/main-window.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- Your own karaoke files, or your own music for Get words (which needs the internet). MP3, M4A, WAV, WMA, FLAC and MP4 play out of the box; some other kinds (such as OGG) need a free codec from the Microsoft Store.

## 📦 Installation

1. Download `Karaoke-Sing-Along-v1.01.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Karaoke Sing-Along.cmd** in the unzipped folder. It makes a **Karaoke Sing-Along** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Karaoke Sing-Along.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Karaoke Sing-Along v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Karaoke Sing-Along.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start Karaoke Sing-Along (the shortcut, the Start menu, or **Karaoke Sing-Along.cmd**).
2. Press **Add folder...** (bottom left) and pick the folder with your karaoke files. Add more folders the same way; **Remove folder** takes one off the list without touching the files.
3. Pick a song and press **Sing now** (or double-click it). **Play** pauses and carries on, the bar goes to any part of the song, and the slider sets the volume.
4. No karaoke files? Press **Get words...** (top right), keep the suggested words folder or pick another, then pick your music folder. When it's done, the **Sing-along** tab lists the songs it found words for.
5. For a karaoke night, pick a song and press **Add to queue...** for each singer, then **Play next**. **Sing screen** puts the words full screen on the TV.

Keys: **Space** play or pause, **Left** and **Right** jump 10 seconds, **]** and **[** move the words sooner or later, **F11** opens or closes the sing screen, **Esc** closes it.

## ⚙️ Configuration

**Where settings live:** everything Karaoke Sing-Along stores is in `%APPDATA%\Karaoke Sing-Along\`. It stays on your PC and is never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch it.

- `settings.json`: your karaoke folders, the words folder and music folder for Get words, how files are named, the volume, singers' names, the look and the window.
- `library.json`: the songs found last time, so the list is there at once.
- `songs.json`: favourites, how often and when each song was sung, and any Words sooner / later setting.
- `queue.json`: the karaoke night queue.
- `words-not-found.txt`: songs Get words found no words for, so it doesn't ask again for 30 days (delete it to ask again sooner).
- `Karaoke Sing-Along.log`: what was played and anything that went wrong.

Songs inside zips are unpacked to `%TEMP%\Karaoke Sing-Along\` while they play, and tidied away when the app closes. The words Get words saves are ordinary `.lrc` files in the words folder you chose, each with an `[audio:...]` line saying which music file it belongs to.

Only **Get words** uses the internet: it sends each song's artist and title to lrclib.net and nothing else. The rest of Karaoke Sing-Along works offline.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
