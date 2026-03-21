# Garmin Music over MTP

Garmin watches with music support (like the fēnix 7S) expose storage over MTP, not as a mounted disk. On macOS there's no native MTP support, so you can't just drag files in Finder. Garmin Express handles syncing but doesn't support arbitrary file uploads or playlist management.

This is a standalone Zig CLI that talks directly to the watch over MTP using vendored `libusb` and `libmtp`, with no runtime dependencies. It can upload music files and manage file-based playlists on the device's `/Music` folder.

## Build

Dependencies are pinned in [`build.zig.zon`](./build.zig.zon), and [`build.zig`](./build.zig) builds vendored `libusb` and `libmtp` directly.

```bash
zig build
```

The binary is then available at:

```bash
./zig-out/bin/garmin-music
```

You can also run through Zig:

```bash
zig build run -- doctor
```

## Commands

Verify the watch is visible over MTP:

```bash
./zig-out/bin/garmin-music doctor
```

List uploaded music file IDs from `/Music`:

```bash
./zig-out/bin/garmin-music tracks
```

Upload one or more files into `/Music`:

```bash
./zig-out/bin/garmin-music upload ~/Music/song1.mp3 ~/Music/song2.m4a
```

Upload and add to a playlist in one step (creates the playlist if it doesn't exist, appends if it does):

```bash
./zig-out/bin/garmin-music upload -p "Run Mix" ~/Music/song1.mp3 ~/Music/song2.m4a
```

List playlist files in `/Music`:

```bash
./zig-out/bin/garmin-music playlist list
```

Write or replace a playlist file in `/Music` using on-device track IDs or filenames:

```bash
./zig-out/bin/garmin-music playlist write "Run Mix" 16777307 16777308
./zig-out/bin/garmin-music playlist write "Run Mix" "song-on-watch.mp3" "other-song.m4a"
```

Delete a playlist file by ID or name:

```bash
./zig-out/bin/garmin-music playlist delete "Run Mix"
./zig-out/bin/garmin-music playlist delete 12345
```

## Playlist Model

Raw MTP playlist objects do not work on this watch. The working path is file-based playlists in `/Music`:

- filename with `.M3U8`
- UTF-8 payload
- entries joined by `CRLF`
- no `#EXTM3U` header

## Notes

- Garmin is exposed over MTP, not as a mounted disk.
- `findMusicFolder()` prefers `default_music_folder` from `libmtp`, then falls back to a normal folder lookup.
- This repo intentionally keeps only the Zig implementation and removes the older shell/C helper experiments.
