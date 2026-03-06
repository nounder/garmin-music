# Garmin Music over MTP

This setup uses `libmtp` to talk to a Garmin watch over MTP on macOS.

The working upload target on this Garmin is `/Music`.

## Zig build

The repo now builds as a standalone Zig project. `libusb` and `libmtp` are fetched and pinned in [`build.zig.zon`](./build.zig.zon), and [`build.zig`](./build.zig) compiles their C sources directly instead of depending on Homebrew's prebuilt libraries.

Build the CLI:

```bash
zig build
```

Run it:

```bash
zig build run
zig build run -- doctor
zig build run -- tracks
```

## Installed tooling

`libmtp` is already installed on this machine.

If you need to reinstall it:

```bash
brew install libmtp
```

## Commands

Verify the watch is visible over MTP:

```bash
./garmin-music doctor
```

See the full on-device folder tree:

```bash
./garmin-music tree
```

See the music subtree only:

```bash
./garmin-music music
```

See the uploaded music file IDs. These IDs can be used directly in playlists:

```bash
./garmin-music tracks
```

Upload one or more files into the Garmin `Music` folder:

```bash
./garmin-music upload ~/Music/song1.mp3 ~/Music/song2.m4a
```

Upload a file but force a different on-watch filename:

```bash
./garmin-music upload --as run-mix.mp3 ~/Downloads/mix.mp3
```

## Direct `libmtp` commands

These are the raw commands the script wraps:

```bash
/opt/homebrew/bin/mtp-filetree
/opt/homebrew/bin/mtp-sendfile ~/Music/song.mp3 /Music
```

Important detail: `mtp-sendfile` takes the destination folder, not a full remote pathname. If you want a custom remote filename, copy or rename the local file first, or use `./garmin-music upload --as ...`.

## Playlists

Direct playlist writes over raw MTP playlist objects were tested against this `fēnix 7S` and the watch rejected them. The useful finding is that the watch's own `GarminDevice.xml` advertises `MEDIA_PLAYLIST` as `.M3U` and `.M3U8` files under `Music/`, and Garmin Express appears to generate plain UTF-8 playlist files rather than abstract MTP playlist objects.

What does work locally:

```bash
./garmin-music playlist list-files
```

Write or replace a playlist file in `/Music` using the on-device track filenames:

```bash
./garmin-music playlist write-file "Run Mix" 16777307 16777308
./garmin-music playlist write-file "Run Mix" "song-on-watch.mp3" "other-song.m4a"
```

Delete a playlist file by ID or name:

```bash
./garmin-music playlist delete-file "Run Mix"
./garmin-music playlist delete-file 12345
```

These file-based playlists are generated to match the reverse-engineered Express shape:
- filename in `/Music` with `.M3U8`
- UTF-8 data
- track entries joined by `CRLF`
- no `#EXTM3U` header

The older raw MTP playlist-object commands are still available for reference:

```bash
./garmin-music playlist list
./garmin-music playlist show 12345
./garmin-music playlist show "Run Mix"
```

These still depend on the device exposing native playlist objects, which this watch has not done reliably in testing.

## Notes

- Garmin is exposed over MTP here, not as a normal mounted drive.
- I verified the watch is visible as `Garmin Fenix 7s` over `libmtp`.
- The unverified `Android File Transfer for Linux` app triggered a Gatekeeper warning and was removed.
- This `fēnix 7S` accepted direct music file uploads but rejected playlist creation over raw MTP in testing.
