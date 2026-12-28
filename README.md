<img src="Icon/AppIcon.png" width="96" alt="Klang Drop icon">

# Klang Drop

**Native macOS drag-and-drop player for local music and network speakers.**

Drop audio files or folders onto the app to play them on Loewe klang, Frontier Silicon speakers or standard UPnP/DLNA renderers such as Marantz and Denon/HEOS. The app prepares compatible audio formats in the background.

[Download releases](https://github.com/satsura/klang-drop/releases) · [Features](#features) · [Install](#install) · [Build and test](#build-and-test) · [Related project](https://github.com/satsura/klang-player)

**Stack:** Swift 5.10, macOS 14+, Swift Package Manager, UPnP/DLNA, HTTP, optional FFmpeg. The UI is in Russian.

## Features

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

Download the DMG from [Releases](https://github.com/satsura/klang-drop/releases). The app is not notarized. Review the source and only approve opening the app through macOS security settings if you trust the build. Allow local network access on first launch for speaker discovery.

## Build and test

Requires Swift 5.10 and Xcode command line tools. The repository includes a Swift Package Manager test target.

```sh
./build.sh          # ~/Applications/Klang Drop.app
swift test
```

For maintainers only, the release script runs tests, builds a universal DMG, tags the repository and publishes a GitHub release.

```sh
./release.sh <version>
```

## Architecture

The speaker fetches the files from a small HTTP server in the app (port 47840) and is driven
over UPnP AVTransport; Frontier Silicon speakers are woken and switched to network playback
over their fsapi. The spectrum is worked out from the file ahead of time and drawn in step with
the speaker's position, since the sound doesn't play on the Mac.

Built on the core of [Klang Player](https://github.com/satsura/klang-player).

## Compatibility and limitations

- Transcoded audio is served from the Mac, so the Mac and app need to remain available during playback.
- FFmpeg is optional for the formats listed above, but is required for the additional formats and instant start.
- Speaker support depends on the device's advertised capabilities and network connectivity.

## License

[MIT](LICENSE)
