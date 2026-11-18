<img src="Icon/AppIcon.png" width="128" alt="">

# Klang Drop

Drop music files on the window and they play on a network speaker. That's it.

A small macOS app for **Loewe klang** and other Frontier Silicon speakers, and standard UPnP/DLNA
renderers such as Marantz/Denon (HEOS) receivers. The UI is in Russian.

## What it does

- **Drop and play.** Files or whole folders: on the window, on the Dock icon, or Finder's
  "Open With". Tracks line up by folder, disc and track number.
- **Converts what the speaker can't play, by itself.**
  - What the speaker plays as it is goes untouched: MP3 and AAC, FLAC on a FLAC speaker.
  - Everything else becomes **AAC 320** (Loewe) or **FLAC** (Marantz): WAV, ALAC, AIFF, OGG,
    Opus, APE, WMA…
  - AAC is levelled to the same loudness (EBU R128), one gain per album.
- **Starts at once.** A track that isn't ready yet starts as a live MP3 stream in about half a
  second; the rest of the queue is prepared in the background, several tracks at a time, and
  handed to the speaker ahead, so tracks switch without a gap.
- **CUE images.** An album as one FLAC with a `.cue` plays as its tracks (UTF-8 or Windows-1251).
- **Covers** from the files, the folder, or iTunes / Deezer when the album has none.
- **Lyrics** from LRCLIB and NetEase, timed line by line.
- **The look:** the cover blurred over the window, its colour for the accents, a spectrum
  visualizer in step with the speaker, a smooth progress bar.
- **A floating card** (⌘⇧M): the window folds into a small card that stays above everything.
- **The stage** (⌘⇧F): the track on a whole screen (a TV or a second monitor): a huge cover,
  the lyrics, the visualizer.
- Media keys and "Now Playing" in Control Center drive the speaker. Shuffle, volume,
  switching speakers on the fly (the music continues on the new one).

## Requirements

- macOS 14 or later
- [ffmpeg](https://ffmpeg.org) (`brew install ffmpeg`) for the instant start, OGG/Opus/APE/WMA,
  CUE images and FLAC for lossless speakers. Without it, FLAC/WAV/ALAC/AIFF/MP3/AAC still play.

## Install

Download the DMG from [Releases](https://github.com/satsura/klang-drop/releases). The app is not
notarized: on first launch right-click it and choose Open. Allow access to the local network when
asked, or the speakers can't be found.

## Build

```sh
./build.sh          # ~/Applications/Klang Drop.app
swift test
./release.sh 1.0.0  # universal DMG and a GitHub release
```

## How it works

The speaker fetches the files from a small HTTP server in the app (port 47840) and is driven
over UPnP AVTransport; Frontier Silicon speakers are woken and switched to network playback
over their fsapi. The spectrum is worked out from the file ahead of time and drawn in step with
the speaker's position, since the sound doesn't play on the Mac.

Built on the core of [Klang Player](https://github.com/satsura/klang-player).

## License

MIT
