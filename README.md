<p align="center">
  <img src="images/icon.png" width="128" height="128" alt="Tracks app icon">
</p>

<h1 align="center">Tracks</h1>

<p align="center">
  <strong>Keep track. Find more.</strong>
</p>

Tracks is a music player for iPhone and Mac that keeps every song you play in it, radio
included, and turns that history into charts, mixes and stations. It plays Apple Music, the
files you own and your own music servers, scrobbles to Last.fm if you connect an account, and
syncs your history through your private iCloud database. There's no Tracks account and no
analytics.

The iPhone app comes with CarPlay, widgets, Control Center controls, Siri and Shortcuts, and
an App Clip that lets passengers add songs over SharePlay. The Mac app adds a menu bar extra, a
Mini Player and its own Settings window. An Android app in [`Android/`](Android/README.md)
shares the same Rust engine and also runs on Google TV.

For your own music there's [Trackside](#trackside), a server you run at home that Tracks pairs
with. It brings your library to every device, at home and away, and can add streaming services
and the speakers in your house.

## Screenshots

<p align="center">
  <img src="images/screenshot-ios-play.png" width="200" alt="Play on iPhone: the crate of mixes with Tracks Radio in front, and suggested songs">
  <img src="images/screenshot-ios-summary.png" width="200" alt="Summary on iPhone: listening time for the month with a bar for each day">
  <img src="images/screenshot-ios-charts.png" width="200" alt="Charts on iPhone: this week's plays, day by day">
  <img src="images/screenshot-ios-artist.png" width="200" alt="An artist page with plays over time and top songs">
</p>

<p align="center">
  <img src="images/screenshot-mac-listen-now.png" width="820" alt="Tracks on the Mac: Listen Now, with the crate of mixes and suggested songs">
</p>

<p align="center">
  <img src="images/screenshot-mac-summary.png" width="820" alt="Tracks on the Mac: the Summary dashboard">
</p>

All screenshots use the built-in sample data.

## Features

What each platform has, and what it still lacks against the others, is tracked in
[docs/platforms](docs/platforms/README.md).

### Play

- Apple Music inside Tracks: your library, the catalog, live radio and your stations. Songs
  keep counting with the app in the background.
- Your own files (FLAC, ALAC, MP3, AAC, WAV and AIFF) and any Subsonic-compatible server, such
  as Navidrome, Gonic or Trackside, with downloads for offline listening.
- Sources: each one has its own name in Settings › Sources. Once you have two, a filter at the
  top of Play and Library narrows to one, and Play From picks which copy plays when a song is
  in several.
- The crate: this hour's mix, Tracks Radio and the rest of the day's mixes to flip through.
  Mixes come from your own history: what you play at each time of day, On Repeat, New Finds,
  All-Time Favorites, Deep Cuts, Radio Finds, Rediscover and a year ago this week.
- Tracks Radio, an endless station you can tune, picked a song at a time from what you love
  and new songs like it. Suggested Songs and Artists, moods, genres and New from Your Artists.
- Now Playing with your play count for the song, a ring that fills until the song is kept,
  Up Next, AirPlay, a sleep timer and a choice of moving backgrounds. Tap the cover and it
  turns over to your history with the song.
- Your Devices: see what Tracks is playing on your other iPhone or Mac, control it, and move
  the music between them over the local network.
- SharePlay: passengers add songs to Up Next from their iPhones, invited in Messages or by
  scanning a code. Without Tracks, they join through its App Clip.
- CarPlay, Siri ("Play music in Tracks"), and Louder at Speed, which raises the volume with
  your speed in the car (off by default).

### History and insights

- Every song played in Tracks, on demand or on a radio station. Apple doesn't count songs
  heard on a station as plays; Tracks keeps each one and can add them to a "Heard on Radio"
  playlist. Songs played in other apps aren't kept.
- Your Last.fm history from any app, brought in from Settings.
- Listening time for the week, month, year or all time, compared with the same point last
  time, with a bar for every day.
- Top songs, artists and albums with how far each moved, a 24-hour listening clock, a weekday
  chart, streaks, first listens and short written highlights. The Mac adds a week-by-hour heat
  map.
- A page for every artist, album and song with plays over time, rank, and first and last
  heard, and search across everything you've played.

### On the Mac

- A sidebar window with a player bar, Up Next and Your History beside the page, a full player,
  a Mini Player, a dashboard Summary and a sortable history table.
- A menu bar extra with the song playing, controls, today's listening and your last few songs.

### Widgets and shortcuts

- Home Screen, Lock Screen and Mac desktop widgets: Listening, Last Played, Top Songs and
  Today.
- Controls for Control Center, the Lock Screen and the Action button that start Tracks Radio or
  a mix, or identify the song playing nearby.
- Siri, Spotlight and Shortcuts actions to play music, search and ask for your top artist.

### Android

The Android app is written in Kotlin with Jetpack Compose and Material 3 Expressive, on the
same Rust engine. It plays the music on the phone and from Trackside and Subsonic servers,
keeps every song you play in it, builds the same charts, mixes and Tracks Radio, scrobbles to
Last.fm and imports your Last.fm history. It supports Android Auto, and on Google TV it shows
its own interface for playing from Trackside. See [Android/README.md](Android/README.md).

## Trackside

[Trackside](https://github.com/slukedev/trackside) is the self-hosted music server made for
Tracks. You run it on a Mac, a Linux machine or a NAS, usually with Docker. It indexes the
music you own without changing your files, keeps a nightly backup of its own data, and has a
web dashboard. Everyone in the house gets their own account. Apps that speak Subsonic or
OpenSubsonic can use it too.

Trackside is new and still at version 0.x.

With Trackside, Tracks can:

- Stream and download your library on iPhone, Mac and Android, at home and away. Tracks tries
  each of the server's addresses (home network, Tailscale, the internet) and uses the one that
  answers. Passwords and keys never go over plain `http://` outside your own network.
- Sync your history, settings and playlists through your own server instead of iCloud, chosen
  in Settings › Sync. Tracks on Android signed in to the same server syncs with it.
- Search, browse and play streaming services such as Spotify and Tidal, when
  [Music Assistant](https://github.com/slukedev/trackside/blob/main/docs/ops/music-assistant.md)
  runs beside Trackside. Their songs play on your device through Trackside's relay, lossless
  on Wi-Fi or at a lighter quality on cellular.
- Play on the speakers in your home through Music Assistant. They show up in Play On, with a
  full player for volume, power and grouping.
- Connect a Google TV: the TV shows a code and a QR code, and you approve it from Tracks on
  your phone under Connect a TV.
- Get songs and albums you don't have, if the server's admin turns acquisition on.

### Setting up Trackside

The [Trackside README](https://github.com/slukedev/trackside#quick-start) has the full steps
and the [install guide](https://github.com/slukedev/trackside/blob/main/docs/ops/install.md)
covers other ways to run it. In short, with Docker and Compose installed:

```sh
mkdir trackside && cd trackside
curl -fsSLO https://raw.githubusercontent.com/slukedev/trackside/main/packaging/compose.yaml
curl -fsSLO https://raw.githubusercontent.com/slukedev/trackside/main/packaging/compose.build.yaml
echo "MUSIC_DIR=/path/to/your/music" > .env
echo "COMPOSE_FILE=compose.yaml:compose.build.yaml" >> .env
curl -fsSL https://raw.githubusercontent.com/slukedev/trackside/main/packaging/scripts/update-from-main.sh | sh
docker compose logs trackside
```

There's no release yet, so this builds Trackside from source on your machine. The first build
takes 7 to 15 minutes and needs about 12 GB of free disk. The log then shows a one-time setup
token. Open `http://<server address>:4747/setup`, enter the token and create your account.

### Pairing Tracks with Trackside

1. In Tracks, open Settings › Sources, choose Add Source, then Server.
2. Enter the server's address, such as `http://192.168.1.20:4747`.
3. Sign in with your Trackside password, or pair with a code. For a code, open My Account in
   the Trackside dashboard and choose Show Code under Pair a Device. On iPhone, tap Scan
   Pairing Code and scan it. On a Mac, type the code shown under it.

Your library appears as the server scans it. To listen away from home, the simplest route is
Tailscale on the server and your phone; the
[remote access guide](https://github.com/slukedev/trackside/blob/main/docs/ops/remote-access.md)
covers the other options. Tracks learns new server addresses on its own, so adding one later
doesn't need a new pairing.

## Privacy

- There's no Tracks account and the apps collect no analytics.
- Your history is stored on your device and in your private iCloud database, or on your own
  Trackside server if you choose Trackside for sync. The developer can't read it.
- Last.fm is contacted only if you connect an account. Its session key is kept in the
  Keychain.
- Your devices talk to each other on the local network, encrypted. SharePlay by code can pass
  messages through a relay that can't read them.

The full policy is in [PRIVACY.md](PRIVACY.md). Report security problems privately, as
described in [SECURITY.md](SECURITY.md).

## Building

### Requirements

|               |                                                                       |
| ------------- | --------------------------------------------------------------------- |
| Xcode         | 27 or later                                                           |
| Run on        | iOS 27 or later, macOS 27 or later (Apple silicon)                    |
| Rust          | [rustup](https://rustup.rs); the toolchain in `Engine/rust-toolchain.toml` installs itself |
| XcodeGen      | `brew install xcodegen`                                               |
| For devices   | An Apple Developer account                                            |
| For listening | An Apple Music subscription, for Apple Music and the radio features   |

The simulator and an unsigned Mac build need no developer account.

### Getting started

```sh
git clone https://github.com/slukedev/tracks.git
cd tracks
Engine/build-apple.sh
xcodegen generate
open Tracks.xcodeproj
```

`Engine/build-apple.sh` builds the Rust engine for iPhone, the Simulator and the Mac, and
writes the `TracksEngine` Swift package that TracksCore links. Run it again after changing
anything in `Engine/`; when nothing changed it finishes in a second or two. Set
`CARGO_TARGET_DIR` to build somewhere other than `Engine/target`.

The Xcode project is generated from [`project.yml`](project.yml) and isn't committed. Run
`xcodegen generate` again whenever you pull, or add, move or rename a file.

Choose the Tracks (iOS) scheme and an iPhone simulator, then run. If Xcode reports a signing
problem, set your own team as described in [Building for a device](#building-for-a-device).

### Demo data

The simulator has no Apple Music account, so there's nothing to keep. To see every screen
with realistic data, add `-TracksDemoData YES` under Product › Scheme › Edit Scheme › Run ›
Arguments Passed On Launch. Tracks then fills an in-memory store with invented listening
history. Nothing it shows is saved, synced or scrobbled, and Release builds ignore the
argument.

Debug builds understand more launch arguments for opening a given screen, listed in
[`LaunchScene.swift`](Apps/Shared/App/LaunchScene.swift). `./Tools/screenshots.sh` uses them
for the App Store screenshots.

### Building for a device

A device build, and any Mac build you intend to run, has to be signed with your own team.

1. Copy the template and set your team and bundle identifier:

    ```sh
    cp Config/Local.example.xcconfig Config/Local.xcconfig
    ```

    ```
    DEVELOPMENT_TEAM = ABCDE12345
    TRACKS_BUNDLE_ID = com.example.Tracks
    ```

    The template also points the iOS entitlements at the ones without CarPlay, since CarPlay
    needs Apple's approval for each developer:

    ```
    TRACKS_IOS_ENTITLEMENTS = Apps/iOS/Resources/Tracks.entitlements
    ```

    The App Clip names its parent app literally, so also change the identifier in
    `Apps/Clip/Resources/TracksClip.entitlements` to match yours.

    `Local.xcconfig` is gitignored and overrides the defaults in
    [`Config/Tracks.xcconfig`](Config/Tracks.xcconfig). Leave the tracked file alone.

2. In the Apple Developer portal, create an Explicit App ID for your bundle identifier and
   tick MusicKit under App Services. Developer tokens are then issued automatically.

3. The App Group and iCloud container come from your bundle identifier:

    |                  | iOS                     | macOS                         |
    | ---------------- | ----------------------- | ----------------------------- |
    | App Group        | `group.<bundle id>`     | `<team id>.group.<bundle id>` |
    | iCloud container | `iCloud.<bundle id>`    | `iCloud.<bundle id>`          |
    | Key-value store  | `<team id>.<bundle id>` | `<team id>.<bundle id>`       |

    Automatic signing registers them on the first signed build. The widget extensions use
    `<bundle id>.Widgets`. The history syncs through the iCloud container and settings through
    the key-value store, so both apps share one bundle identifier.

4. Build:

    ```sh
    ./build.sh mac     # signed Mac build, then checks the entitlements landed
    ```

    For an iPhone, choose the Tracks (iOS) scheme and your device in Xcode.

> [!IMPORTANT]
> Sign the Mac app if you want to use it. An unsigned build has no App Group entitlement, so
> Tracks falls back to an in-memory store and keeps nothing, while looking normal.
> `./build.sh mac` fails if the App Group or iCloud entitlement is missing from the built app.

If you see `developerTokenRequestFailed`, MusicKit couldn't get a developer token. Check that
the App ID is Explicit, that MusicKit is ticked for it, and that the build is signed with
that team.

### Last.fm

Scrobbling is optional. Without it, Tracks builds and runs normally and says that no Last.fm
application is configured.

1. Register an application at [last.fm/api/account/create](https://www.last.fm/api/account/create).
2. Copy the template and fill in the API key and shared secret:

    ```sh
    cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
    ```

    ```
    TRACKS_LASTFM_API_KEY = your-api-key
    TRACKS_LASTFM_SECRET = your-shared-secret
    ```

3. Rebuild, open Settings and connect your account.

`Secrets.xcconfig` is gitignored. Never put these values in a tracked file.

### SharePlay by code

Passengers join SharePlay by scanning a code. A guest connects to the host's iPhone in one of
two ways, whichever answers first:

- Nearby: Bonjour over Wi-Fi, peer-to-peer included, so it works in a car with no network.
  It needs Local Network permission on both iPhones.
- The relay: a Supabase project's Realtime channel, for the App Clip (Apple keeps Bonjour from
  App Clips) and anyone who can't connect nearby. Messages are sealed with AES-GCM under a key
  derived from the code, so the relay passes along boxes it can't open.

To use the relay, add the project's host and publishable key to `Config/Secrets.xcconfig`
(see `Secrets.example.xcconfig`). Without them, joining by code works nearby only. The live
relay test in TracksCore runs when `TRACKS_RELAY_HOST` and `TRACKS_RELAY_KEY` are set in the
environment.

The code holds a `tracks://` link until the App Clip is live, so only iPhones with Tracks can
join. To let anyone join:

1. Create the App Clip's App ID, `<bundle id>.Clip`. Automatic signing does this on the first
   device build of the Tracks (iOS) scheme in Xcode, which embeds TracksClip (iOS). Do it
   there once before an Xcode Cloud build, because Xcode Cloud can't register a new
   identifier.
2. Upload a build to App Store Connect and set up the default App Clip experience on the
   app's version page, with a header image, the subtitle "Add songs to what's playing" and
   the action Open. Its link is `https://appclip.apple.com/id?p=<bundle id>.Clip`.
3. To try it before release, add a Local Experience on your iPhone (Settings › Developer ›
   Local Experiences) for that link and the App Clip's bundle ID, and install through
   TestFlight.
4. Once it's live, set `TRACKS_APP_CLIP_LIVE = YES` in `Config/Tracks.xcconfig`. The code then
   holds the App Clip link, which opens Tracks where it's installed and the App Clip where it
   isn't.

In the simulator, open the App Clip with a code by passing `-TracksClipURL <link>`, or show
sample sessions with `-TracksClipDemo joined` (also `joining`, `reconnecting`, `ended`,
`nocode`).

### Android

The Android app needs JDK 21, the Android SDK and NDK, and `cargo-ndk`
(`cargo install cargo-ndk`). [Android/README.md](Android/README.md) lists the exact versions.

```sh
Engine/build-android.sh
cd Android
./gradlew :app:assembleDebug
```

`Engine/build-android.sh` builds the engine for each Android ABI and for your computer, and
writes its Kotlin bindings. Run it again after any change in `Engine/`.

## Testing

```sh
cd TracksCore && swift test
```

More than 2,000 [Swift Testing](https://developer.apple.com/documentation/testing) tests cover the
TracksCore package. Many use values captured from real devices, such as queue entry IDs and
notification payloads, so a test fails if Apple changes its behavior. `swift test` runs them
on the Mac. `./build.sh test` runs them on the Mac and in the iOS Simulator, and
`./build.sh ci` runs what CI runs: the tests on both, then unsigned builds of both apps.

The Rust engine has its own tests:

```sh
cd Engine && cargo test --workspace
```

And the Android app, after `Engine/build-android.sh`:

```sh
cd Android && ./gradlew :app:testDebugUnitTest
```

## Contributing

Contributions are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) for setup, conventions and
the pull request checklist, and [docs/PlatformNotes.md](docs/PlatformNotes.md) before changing
anything that talks to Apple Music. The engine's design is in
[Engine/README.md](Engine/README.md). This project follows the
[Contributor Covenant](CODE_OF_CONDUCT.md), and what changed in each release is in
[CHANGELOG.md](CHANGELOG.md).

## License

Tracks is available under the [GNU General Public License v3.0](LICENSE).

Apple Music, iPhone and Mac are trademarks of Apple Inc. Tracks is not affiliated with or
endorsed by Apple or Last.fm.
