# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.06] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Singing, Karaoke night, Sing-along and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.05] - 2026-12-26

### Changed
- Tidy-up behind the scenes: the places where the app quietly carries on after a harmless hiccup (for example a picture that isn't really a picture) are now explained in the code. Nothing changes in how the app works.
- Easier-to-see scrollbars in the light look: the scrollbar handle is darker, so it stands out from the page. The dark look is unchanged.

## [1.04] - 2026-12-26

### Fixed
- A saved queue with more than one singer loads again when the app starts. Before, only a queue of one singer came back; with two or more, the queue started empty.
- Starts in PowerShell 7 as well as Windows PowerShell 5.1. Before, PowerShell 7 stopped at once because the app's built-in song and queue parts were made for Windows PowerShell only.

## [1.03] - 2026-12-25

### Changed
- **Help** now names every button: the minus 10 s and +10 s buttons (back and on 10 seconds).

## [1.02] - 2026-12-13

### Changed
- Choosing a folder now opens Windows' own Explorer-style folder window (Quick access, search, New folder and a Select Folder button) instead of the old "Browse For Folder" tree. It still opens on the folder already set, or the nearest one above it that still exists.

## [1.01] - 2026-12-04

### Changed
- Help names Show in folder.

## [1.00] - 2026-12-03
First release.

### Added
- Plays CD+G songs (MP3+G: a .cdg with its .mp3, or both in a .zip), drawing the karaoke pictures and words as a karaoke machine does.
- Plays LRC lyrics with their music, word by word when the LRC has word times, line by line when it doesn't; shows the line before and the next two, with count-in dots after a break.
- Plays MIDI karaoke (.kar, and .mid files with words) through Windows' own MIDI sound, and karaoke videos.
- Song list from your karaoke folders, with titles and artists from the file names (disc and track codes left out; Artist - Title or Title - Artist), Find with Clear, Sort, Favourites, Recently sung and Surprise me.
- Karaoke night queue: Add to queue asks who's singing (with names used before), Next up on the screen between songs, Play next or start by itself after 10 seconds, Up, Down, Remove and Clear queue; kept between runs.
- Sing screen: the words full screen on a second screen or TV.
- Get words: free timed words from LRCLIB for the songs in your own music, saved as .lrc files in a words folder of their own (music files untouched), so you can sing along with the original singers; a Sing-along tab lists them.
- Play, pause, stop, jump 10 seconds, a bar to go anywhere in the song, volume, Words sooner / Words later (remembered for each song), and keys (Space, Left, Right, ] and [, F11).
- Remembers the song list so it shows at once, reads the folders again in the background, and keeps songs from a folder that can't be reached.
- Remembers the window's size and place; light and dark looks (or follow Windows), Help and an About box.
