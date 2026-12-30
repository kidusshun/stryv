# Stryv for macOS

The native Swift/SwiftUI version of Stryv for macOS 14 and later. It tracks activity in the
menu bar, shows reports in a separate dashboard, blocks websites and plays focus music.

## What it does

- **Shows your day.** Open the dashboard from the menu bar to browse the daily calendar
  and see how much time went to each category. Open an app or website to see its sessions
  and available window titles. Close the dashboard to return to menu bar-only operation.
- **Categorizes activity.** Settings includes editable starter categories and rules. The first
  enabled rule that matches wins. Start a timed intent session from the dashboard or menu bar
  to change how matching activity is categorized until the session ends. A silent notification
  appears when its time runs out.
- **Includes your iPhone's Screen Time.** Turn it on under Settings → iPhone. The calendar
  can then count all devices, only the Mac, or only the iPhone. iPhone use gets its own lane
  on the timeline. With all devices, time on both at once counts once, as iPhone time. See
  [iPhone Screen Time](#iphone-screen-time).
- **Blocks distracting websites for a set time.** You choose sites and a duration: type
  anything from `2m`, `45 min` or `1h 30m` to `1:30`, or tap a preset (1 minute to 24 hours).
  Once a block starts there is no stop button. Quitting Stryv, deleting the app, or
  restarting the Mac doesn't end it. You can only add sites to a running block.
- **Shows a Stryv screen over blocked sites.** When the browser tab you last used is on a
  blocked site, a panel covers the page with the time left and a "Close this tab" button.
  It stays over the browser window while another app is in front, stacked just above that
  window, and leaves the browser's own bars clear. In Zen's compact mode, the sidebar can
  slide open at the window edge while the blocked screen stays in place. Stryv reads the
  browser window through macOS Accessibility, so it works without a browser extension.
- **Plays focus music in the menu bar.** YouTube's embed player (from `youtube-nocookie.com`,
  which keeps working while `youtube.com` is blocked) runs in an invisible window. Stryv's own
  controls drive it: play/pause, previous/next, seek, and a volume level that's remembered and
  re-applied on every track. An Audio/Video switch moves the player into the popover without
  interrupting playback. Audio mode fetches the smallest picture (144p) to save data; the sound
  quality stays the same. Stryv caches each playlist's track list from its YouTube page and
  plays it as an explicit queue, which works even where YouTube's playlist embed refuses a
  list, and while youtube.com is blocked. You can pick any track, and a playlist picks up at the
  track that played last. A single video or Short works too, and repeats until
  you stop it. Everything must be Public or Unlisted.
- **Plays Spotify too.** Paste a playlist, album, song, podcast or episode link. Stryv's controls then drive the
  installed Spotify app, which opens in the background and plays full songs with the account
  signed in there. macOS asks once whether Stryv may control Spotify. Names and lengths for the
  first 100 tracks come from Spotify's public embed page; longer and private playlists still
  play. A single song repeats until you choose something else. Video mode is for YouTube only.
  Podcasts can play at 0.5× to 3.5×; Spotify doesn't offer that for music. Stryv presses the
  speed button in Spotify's own window with Accessibility, which only works when Stryv opened
  Spotify. If you opened it yourself, the speed menu offers to restart it.
- **Quotes on the blocked screen.** A shuffled deck (`QuoteDeck.focus` in `StryvCore`) deals a
  new quote each time the screen appears, then rotates every 20 seconds. Every quote shows
  once before any repeats.

## How it works

Activity tracking runs in the menu bar app and uses workspace and Accessibility events.
The local SQLite database lives at `~/Library/Application Support/Stryv/Tracking/activity.sqlite3`.
While Stryv runs, the newest visits can sit in the `-wal` file next to it, so copy the two together.
Stryv stores app and window names and website domains. The dashboard is created and queries
that data when opened, and doesn't refresh while it's closed or covered. Tracking silently waits if Accessibility is unavailable.

After five minutes without input, Stryv records a break that starts at the last input. Locking the
screen starts one right away. Video or a call that keeps the display awake in the front app counts as
activity. Breaks appear as gaps on the timeline and aren't part of screen time.

Time in front of the blocked-site screen isn't recorded, including during an intent session.

For browsers Stryv recognizes, private windows leave a gap in activity history. Stryv checks
browser accessibility cues before collecting a visit. Zen and Firefox expose the history command
even with the toolbar hidden. If Stryv cannot identify a window as regular browsing, it skips the
visit. Tracking resumes with regular activity.

Ardia draws its own interface, so Stryv asks it for the front window's page and incognito state
with Apple events instead. macOS asks once whether Stryv may control Ardia. Without that, Ardia
isn't tracked and the blocked screen doesn't cover it. You can change the answer under System
Settings → Privacy & Security → Automation.

### iPhone Screen Time

There's no iPhone app, and no paid developer account is needed. With **Share Across Devices**
on in Screen Time on both devices, iCloud copies the iPhone's app use to the Mac. It lands in
Biome, at `~/Library/Biome/streams/restricted/App.InFocus/remote/<device>/`, as SEGB files.
Each file holds protobuf events of an app gaining or losing focus. Biome's `sync/sync.db`
names each device.

`PhoneSync` checks every 5 minutes while syncing is on, and when the dashboard opens. It
reads only the files that are new or changed since the last import, and the file before
them, where an app still open at its end closes in the next. Biome fills files of a fixed
size in place and doesn't keep their dates current, so Stryv spots new records by a checksum
of each file's record list. `SEGBFile` and `PhoneAppFocus` in `StryvCore` turn the files into closed app sessions. Home Screen time
and stretches over 4 hours are left out. Each session is saved in `activity_sessions` with
the device's id in `device_id`, which is null for Mac visits. Its id comes from the device,
app and start, so reading a file again updates a session instead of adding a copy. A session
keeps the category it was given, so a visit you moved stays moved. Idle trimming only
touches Mac visits. Intent sessions only apply to the Mac.

Turning it on adds rules for common iPhone apps after your own rules. Biome only records
bundle ids. Names come from a built-in table, the same app installed on the Mac, or the App
Store's public lookup (`itunes.apple.com/lookup`, sending the bundle id and region; this can
be turned off). Failing those, the name is guessed from the bundle id.

Limits: macOS protects Biome, so Stryv needs **Full Disk Access**. Data arrives whenever
iCloud syncs it, sometimes hours later. Apple keeps about four weeks. Stryv keeps what it has
imported. The format isn't documented by Apple, so a macOS update could change it.
Websites visited on the iPhone aren't available, only the browser app. Format details are
from [ccl-segb](https://github.com/cclgroupltd/ccl-segb) and
[nichtlegacy/screentime](https://github.com/nichtlegacy/screentime).

The existing blocking helper has a separate role:

```
Stryv.app (menu bar, runs as you)
   │  XPC: only "status" and "start/extend block". There is no "stop".
   ▼
com.stryv.blockd (root LaunchDaemon, installed once with your admin password)
   ├─ saves the block in /Library/Application Support/Stryv/block-state.json
   ├─ writes a managed section into /etc/hosts and flushes the DNS cache
   └─ removes the section only when the end time passes
```

The daemon is **event-driven**: it sleeps until one of these happens.

| Event | Source | Reaction |
|---|---|---|
| Daemon launch (boot, crash restart) | launchd (`RunAtLoad`, `KeepAlive`) | reload state, re-apply hosts |
| Start/extend a block | XPC from the app | save, write hosts, set the end timer |
| End time | one wall-clock timer (fires on wake if the Mac slept through it) | remove hosts entries |
| `/etc/hosts` edited | kqueue file watch | put the managed section back |
| System clock changed | `com.apple.system.clock_set` | extend the block by any forward jump |
| Wake from sleep | IOKit power notification | re-check everything |
| Anything missed | 5-minute safety-net timer | re-check everything |

Clock tampering is detected by comparing the wall clock with `CLOCK_MONOTONIC`, which keeps
counting during sleep and can't be set. Both readings are saved, so the check also works
across daemon restarts within the same boot.

After any change the daemon posts the Darwin notification `com.stryv.block.changed`. The app
refreshes then, so neither side polls.

What it doesn't stop: an admin can unload the daemon and edit `/etc/hosts` by hand. See
[../docs/blocker-tamper-hardening.md](../docs/blocker-tamper-hardening.md) for the options.

## Layout

| Path | What |
|---|---|
| `project.yml` | XcodeGen project definition (the `.xcodeproj` is generated, not committed) |
| `StryvCore/` | Shared logic: activity classification, iPhone Screen Time parsing, block engine, domain rules, XPC protocol, YouTube and Spotify links |
| `StryvBlockd/` | Root daemon: XPC listener and event sources |
| `Stryv/` | The app: dashboard, activity tracker, menu bar popover, daemon client and installer, browser overlay, focus music |
| `StryvCoreTests/` | Swift Testing tests for the engine (temporary files and fake clocks, no root) |
| `Benchmarks/` | Speed and resource scenarios that run the app's own code |
| `Scripts/` | Build, test, benchmark, development daemon, uninstall |

## Build and run

Requirements: Xcode, XcodeGen (`brew install xcodegen`), and the "Apple Development" signing
identity for team `PUWH8RNHCN`. The daemon only accepts XPC calls from `com.stryv.mac`
signed by that team.

```sh
macos/Scripts/build.sh --install   # build Release, copy to /Applications, launch
macos/Scripts/test.sh              # unit tests
macos/Scripts/benchmark.py         # speed, CPU, memory and disk use on a copy of your database
```

Pass `--base <another checkout>/macos` to `benchmark.py` to compare two versions side by side.

The first time, open the menu bar icon and click **Install…** (admin password). For the
blocked-site screen, click **Allow** and turn on Stryv under System Settings → Privacy &
Security → Accessibility. Turn on **Open at login** so the overlay and menu bar come back
after a restart (the block itself doesn't need the app).

To work in Xcode: `cd macos && xcodegen generate && open Stryv.xcodeproj`.

### Developing without touching /etc/hosts

```sh
macos/Scripts/dev-daemon.sh start   # daemon as your user, using a fake hosts file
macos/Scripts/dev-daemon.sh app     # launch the Debug app connected to it
macos/Scripts/dev-daemon.sh hosts   # inspect the fake hosts file
macos/Scripts/dev-daemon.sh stop
```

Debug-only environment variables: `STRYV_SHOW_POPOVER=1` opens the popover on launch, and
`STRYV_SNAPSHOT_PATH=/path.png` also saves a PNG of it.

For a dashboard review with synthetic data, run the Debug app with
`STRYV_DASHBOARD_DEMO=1`. This mode has no live tracking, blocker connection or YouTube
player. Use `STRYV_DASHBOARD_PAGE=today|categories|rules` to select the opening page, or
`STRYV_DASHBOARD_SNAPSHOT=/path/shot.png` to capture the calendar, settings and usage details.

### Logs and uninstall

```sh
log stream --predicate 'subsystem == "com.stryv.blockd"'
sudo macos/Scripts/uninstall-daemon.sh   # refuses while a block is running
```

Bump `StryvConstants.daemonVersion` whenever the daemon changes. The app then offers to
reinstall it, which keeps any running block.
