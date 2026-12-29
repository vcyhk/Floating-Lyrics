# Floating Lyrics for the Mac

Needs macOS 12 or later and the Spotify desktop app.

## Build it

1. Download this project with **Code > Download ZIP** on its GitHub page, and open the ZIP.
2. Open Terminal, type `cd ` (with the space), drag the `mac` folder onto the Terminal window and press Return.
3. Run:

   ```bash
   bash build.sh
   ```

If Apple's command line tools are missing, macOS offers to install them (free, and a large download).
Accept, wait until it is done, then run the command again.

The app opens by itself when the build is done. To keep it, drag **Floating Lyrics** from this folder to Applications.

## First start

Play a song in Spotify. macOS asks once whether Floating Lyrics may control Spotify: allow it.
It only asks Spotify which song is playing and how far along it is.

If you chose Don't Allow, switch it on in System Settings > Privacy & Security > Automation.

## Use it

- **Move:** drag it. **Resize:** drag an edge or a corner. A thin frame shows while the pointer is over it.
- **Text size:** pinch on the trackpad, or turn a mouse wheel over the lyrics.
- **Everything else:** right-click the lyrics, or click the music note at the top of the screen.

## If something goes wrong

- **The build stops with errors:** open an issue on GitHub with everything Terminal printed.
- **It keeps waiting for permission after a rebuild:** macOS sees a rebuilt app as a new one. Run this, then open the app again:

  ```bash
  tccutil reset AppleEvents local.floating-lyrics
  ```

- **Check the lyrics and window logic:** `bash build.sh check`

Title, artist, album and length of the current song are sent to https://lrclib.net to find the lyrics.
