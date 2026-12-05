# Synced Lyrics

Flutter desktop app for turning an MP3 and a plain lyrics file into a synced [LRC](https://en.wikipedia.org/wiki/LRC_(file_format)) file. You play the song, click each line as it is sung, and the app writes the timestamps.

## Open a song

**Open MP3** looks for lyrics in this order, next to the audio file:

1. A same-name `.lrc` file. Each line is shown with its time, and Verify is available immediately. The `.txt` file is not required.
2. A same-name `.txt` file, one lyric line per row. Times are empty until you use Learn.
3. An ID3 custom tag named `LYRICS` inside the MP3, when neither file is present.

If none of those exist, the song is not loaded.

Text files may be UTF-8 (with or without a BOM) or UTF-16.

## Learn

Learn plays the track from the start. Click a line when the singer starts it. That click stores the playback time.

The list stays still for the first three lines. From the fourth line on, each new click scrolls up by one row.

The `.lrc` file is written in the same folder as the MP3 when the track reaches the end. If that file already exists, Learn asks before replacing it. Stop before the end leaves the file unchanged. Timings already marked stay on screen.

## Verify

Verify plays the track and highlights the current line. Click a line to jump to its time. While playback is paused or stopped, that click also starts Verify from there.

Hover a timestamp to highlight it, then click to edit it (`01:23.40`). Enter saves the time back to the `.lrc` file. Escape cancels. An invalid time is discarded when the field loses focus.

**Apply offset** shifts every timed line by a number of centiseconds. `-50` moves every line half a second earlier. The change is written to the `.lrc` file.

## MP3 tag

**Embed LRC** stores the current synced lyrics in the MP3 ID3 custom tag named `LYRICS`.

**Export LYRICS** reads that tag and writes the matching `.lrc` file beside the MP3. If the file already exists, the app asks before replacing it.

## Run

Desktop app for Windows and Linux.

Windows:

```bash
flutter pub get
flutter run -d windows
flutter build windows
```

The executable is `build\windows\x64\runner\Release\lyricsupdate.exe`.

Linux needs the Flutter desktop build tools, GTK, and mpv:

```bash
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev libmpv-dev mpv
flutter pub get
flutter run -d linux
flutter build linux
```

The bundle is `build/linux/x64/release/bundle/`. The first Linux build downloads the tag library used by Embed LRC and Export LYRICS.
