# Floating Lyrics

Live, synced lyrics for the song playing in Spotify, floating over your desktop or in a normal window. For Windows and Mac.

![Platforms: Windows 10, Windows 11 and macOS 12 or later](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011%20%7C%20macOS%2012%2B-3D5A80)
[![License: MIT](https://img.shields.io/badge/license-MIT-4C8C6B)](LICENSE)

![The floating widget showing five lyric lines and sliding to the next one as the song plays](docs/images/demo.png)

- **Follows the song.** Pause, skip or jump, and the lyrics keep up.
- **No Spotify login or API key.** It reads the current song from the Spotify desktop app on your computer.
- **Floating or normal window.** Keep the lyrics on top of everything, or in a window like any other.
- **Your look.** Font, size, colors, outline, shadow, background, border and corners, with a live preview.
- **As many lines as you want.** Show up to 5 earlier and 10 upcoming lines.

## Themes

Start from one of six themes and change whatever you like.

![The six themes: Classic, Text only, Karaoke, Paper, Neon and Forest](docs/images/themes.png)

## Settings and window mode

<p>
  <img src="docs/images/settings.png" height="380" alt="The settings window with a live preview above the outline and shadow options">
  <img src="docs/images/window.png" height="380" alt="Window mode, with the current line large in the middle and other lines above and below">
</p>

<sub>Pictures show the Windows version with made-up lyrics.</sub>

## Install on Windows

You need Windows 10 (version 1809) or later and the Spotify desktop app. There is nothing else to install.

1. On this page, choose **Code > Download ZIP**.
2. Right-click the ZIP, choose **Properties**, tick **Unblock** and press **OK**. Without this, Windows refuses to run downloaded scripts.
3. Extract the ZIP and open the `windows` folder.
4. Double-click `start-lyrics.cmd` and play a song.

## Install on a Mac

You need macOS 12 or later and the Spotify desktop app. The app is built on your own Mac with Apple's free command line tools:

```bash
cd mac
bash build.sh
```

The [Mac guide](mac/README.md) has the full steps and the permission macOS asks for.

## Use

| To | Do this |
|---|---|
| Move or resize | Drag the lyrics, or drag an edge or a corner |
| Change the text size | Turn the mouse wheel over the lyrics (or pinch on a Mac trackpad) |
| Open settings, switch mode or quit | Right-click the lyrics |
| Fix lyrics that run early or late | Right-click and choose **Show lyrics 0.25 s earlier** or **later** |

## How it works

1. The Spotify app tells the system which song is playing and how far in it is. On Windows this comes from the system's media controls, on a Mac from Spotify's AppleScript support.
2. [LRCLIB](https://lrclib.net), a free community lyrics library, returns the lyrics with a start time for each line.
3. Ten times a second, the widget works out the current position and shows the line that belongs to it.

## Privacy

The title, artist, album and length of the current song are sent to LRCLIB to find the lyrics. Nothing else leaves your computer, and your settings stay on it.

## Good to know

- **"No synced lyrics for this song"** means LRCLIB has no timed lyrics that match. You can add them there.
- **Only the desktop app works.** Spotify in a browser tab or on your phone isn't picked up.
- **Lyrics are timed per line,** not per word.

## Project layout

| Folder | Contents |
|---|---|
| [`windows`](windows) | The Windows widget: PowerShell and WPF, no build step |
| [`mac`](mac) | The Mac app: Swift, AppKit and SwiftUI, with a build script |
| [`docs/images`](docs/images) | Pictures for this page |

## License

[MIT](LICENSE). Lyrics belong to their owners and are not part of this project.

Floating Lyrics is not affiliated with Spotify or LRCLIB.
