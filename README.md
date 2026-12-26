# Fonoteca

A fast, local-first music player for Android, Windows and Linux. Your files stay where they are:
on the device, on a memory card or on a NAS.

![Library, now playing and clean-up](docs/screens.png)

## What it does

- Plays MP3, FLAC, AAC/M4A, ALAC, Ogg Vorbis, Opus, WAV, AIFF, WMA, APE, WavPack, DSD and more, without gaps between songs.
- Reads music from folders and from a NAS over SMB (Windows sharing) or WebDAV. NAS songs stream, or can be saved to the device.
- Has a ten band equalizer with 13 built-in sound profiles, and room for your own.
- Browses by album, artist, song, genre, year, composer and folder. Songs sort in 12 ways and filter by format, decade, place, lossless, hi-res, favourites and never played.
- Finds and repairs messy tags: garbled characters, "(Official Video)" clutter, missing titles and track numbers, and different spellings of one artist. You see every change first, and can undo it later.
- Fills in missing covers, years, genres and titles from [MusicBrainz](https://musicbrainz.org) and the [Cover Art Archive](https://coverartarchive.org). Only names and song lengths are sent. It can be turned off.
- Shows lyrics that follow the song: from its tags, from an `.lrc` or `.txt` file next to it, or from [LRCLIB](https://lrclib.net). Fetched lyrics stay available offline.
- Keeps fixes in its own library unless you turn on writing to files (MP3, FLAC, M4A, Ogg, Opus).

## Building

Needs Flutter 3.50.4.

    flutter pub get
    flutter build apk --release        # Android
    flutter build linux --release      # needs libgtk-3-dev libmpv-dev libsecret-1-dev ninja-build
    flutter build windows --release    # needs Visual Studio with C++, and Rust

The Linux app needs `libmpv2` installed to run. Every push to `main` builds all three on GitHub Actions;
a tag such as `v0.1.0` publishes a release for Linux and Windows.

To publish an Android version, replace the lines in `android/whats-new.md` and push to `main`.
GitHub Actions tests, signs and releases it as `android-<number of commits>`, and the app offers the update.
This needs the repository secrets `ANDROID_KEYSTORE_BASE64` and `ANDROID_KEYSTORE_PASSWORD`.

## Tests

    flutter test

Tag tests need `ffmpeg`, playback tests need `libmpv`. For the NAS tests see `test/nas/README.md`.

## Where things are

| Folder | Holds |
| --- | --- |
| `lib/tags` | Reading and rewriting tags, format by format |
| `lib/library` | Database, scanner, sorting, and `store.dart`, which ties everything together |
| `lib/sources` | SMB and WebDAV access, and the local stream server for the audio engine |
| `lib/player` | Queue, gapless playback and system media controls |
| `lib/lyrics` | Reading, finding and keeping lyrics |
| `lib/meta` | Tag repair and online matching |
| `lib/ui` | Screens |
