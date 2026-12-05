# Performance

Session Watch runs all day next to the work it watches. It must never be the reason a Mac lags.

## Budget

| State | CPU (average over 60 s) | Spikes | Memory (RSS) |
|---|---|---|---|
| Idle: no chat working, buddy asleep | < 1 % with the screen pet hidden, < 2 % with it shown | a poll under 0.2 s of one core every 15 s | < 150 MB |
| Active: chats working, buddy walking | < 8 % | a poll under 0.5 s every 15 s | < 150 MB |
| Displays asleep / screen locked | < 0.5 % | as idle | < 150 MB |

A spike is the monitor poll (every `pollSeconds`, 15 s by default) or the system reading (every 5 s).
Anything that takes seconds of CPU (sizing caches, walking every transcript) must not run on a timer
that nobody is looking at.

## How to measure

The installed app's process is `ClaudeWatch` inside `/Applications/Session Watch.app`.

```sh
pid=$(pgrep -f "Session Watch.app/Contents/MacOS/ClaudeWatch")

# CPU % and RSS (KB) every 2 s for a minute; ps's %cpu is a decaying average, so look at the run, not one line.
for i in $(seq 30); do ps -o %cpu=,rss= -p $pid; sleep 2; done |
  awk '{c+=$1; r+=$2; if ($1>m) m=$1} END {printf "avg cpu %.1f%%  max %.1f%%  avg rss %.0f MB\n", c/NR, m, r/NR/1024}'

# Where the time goes: 5 s of stacks. Read "Sort by top of stack" and each thread's total
# (Main Thread = drawing, claude-watch.monitor = the poll, claude-watch.system = system readings).
sample $pid 5 -file /tmp/sw-sample.txt
```

Measure idle (buddy asleep, nothing working) and active (a chat working) separately, with the pet on
and off (Settings, Buddy). Don't measure right after launch: the first poll reads every new transcript.

## What it costs and why

### Monitor poll (`Monitor.poll`, every 15 s, utility queue)

- **Finding transcripts** (`TranscriptLocator`): every CLI config dir's `projects/` holds thousands of
  transcripts and subagent logs. Listing every folder took 1-5 s and ran every 60 s (and whenever a
  chat's transcript wasn't found yet). Folder listings are now kept by the folder's mtime
  (`DirectoryListings`): an unchanged folder costs one `stat`. A projects dir with no changed folder
  reuses its map; only chats copied between config dirs are compared again (by transcript mtime).
  Paths are built as strings: `URL.appendingPathComponent` asks the disk whether each name is a folder.
- **Reading transcripts** (`TranscriptScanner`): incremental. Each file keeps the byte offset it was
  read to (`FileScanState.offset`, saved in `scan-cache.json`); a poll reads only the bytes appended
  since. Unchanged files cost one `stat`. Lines are split with `memchr`.
- **Terminal chats** (`TerminalSessionIndex`): the newest title, cwd and first prompt come from the
  first 64 KB and last 256 KB of a transcript, read again whenever it grows. Only lines that can still
  change the answer are JSON-parsed (a byte search picks them), about 10x cheaper.
- **Desktop chat records** (`SessionIndex`): re-parsed only when their mtime changes; `stat` only.
- **Processes** (`ClaudeProcesses`, `Runners`): reading a process's arguments (`KERN_PROCARGS2`) is
  costly, and it used to be done for every process the user runs (hundreds) several times a poll. Now
  only processes whose executable name starts with "claude" are read.

### System readings (`SystemWatch.tick`, every 5 s)

- Free disk space asks CacheDelete for purgeable space (IOKit/XPC round trips, ~0.1-0.3 s): read once
  a minute (`Throttled`) and right after a clean.
- Clean-up sizes (`DiskCleaner.measure`) walk DerivedData and the npm/Homebrew caches and run
  `simctl` (several seconds): hourly, or when the System panel / the phone's system view opens and
  they are over 10 minutes old (`wantCleanable`).
- The app list (`ProcessScan`) stays at 5 s, but only `proc_pid_rusage` runs for every process each
  time. A process's path, name and responsible process are read once per process (by pid and start
  time, again after 2 minutes in case it exec'd: `ProcIdentityCache`), and each running app's bundle
  and name once per pid (`NSRunningApplication.bundleURL` is an XPC call to LaunchServices).
- Naming the Claude windows (every 30 s) runs profile discovery, which used to spawn `osadecompile`
  for every launcher applet (~50 ms of CPU each, half a dozen of them, outside the app's own CPU).
  Each script's answer is kept until its mtime changes (`LauncherScriptCache`).
- The reading is pushed into SwiftUI (which redraws every view watching `WatchModel`) only while one
  of the app's windows is open, or when the level changes.

### Buddy (main thread)

The buddy is drawn with Core Graphics (`CGBuddyCanvas`, `BuddyFrameView`), not SwiftUI. A SwiftUI
`TimelineView` + `Canvas` cost the main thread ~3-5 ms a frame even for a 112-point drawing: a view
graph update, an `NSHostingView` layout and constraint pass, then a RenderBox/Metal render. Now a
frame marks one layer-backed view for display and draws a few paths into its backing store.
`BuddyArt` draws on a `BuddyCanvas`, so the iPhone banner keeps using `GraphicsContext` and the
Mac's pet, Dock tile (`NSDockTile.display`) and menu bar item (an `NSImage` drawing handler instead of an
`ImageRenderer` per frame) share the same art.

- The pixel critter is four fills of prebuilt paths (`BuddyArt.PixelCells`), not ~150 cell fills.
- Text ("z", "!") is laid out once and cached (`CTLine`); colors and gradients are resolved once.
- Nothing per frame writes SwiftUI state: `PetWalk.facingLeft` changes only on a turn (every write
  to a `@Published` re-evaluates the pet's whole view, bubble and context menu included).
- Walking moves the panel with `setFrameOrigin`; `setFrame(_:display: true)` laid out and redrew it.

Pacing (`BuddyPacing`):

- Screen pet: 30 fps while something happens, 6 fps asleep; stopped while its window is covered,
  hidden, the displays sleep or another user is in front (`ScreenState`).
- Its window moves at 30 fps only while it walks or eases back home; standing still nothing ticks
  (drags are caught by `NSWindow.didMoveNotification`).
- Dock tile 12 fps, menu bar 8 fps; both 4 fps asleep and stopped while the displays sleep. Their
  timers have a tolerance so macOS can batch the wake-ups.

### Bridge (phone)

- The snapshot is encoded (twice: once to compare, once to send) only when a phone or the relay is
  connected; with nobody connected `publish(snapshot:)` returns at once and a phone that connects gets
  a fresh one.
- The chat feed (1 s) and desktop draft reading (2 s) only do work for a chat a phone has open.

## Rules for new code

- Nothing on a timer may walk a directory tree or read whole files. Cache by mtime/size, read only
  what was appended, and keep the cache across polls.
- Prefer `stat` (`FileStat`) to `FileManager.attributesOfItem`, path strings to
  `URL.appendingPathComponent` in loops over many files, and `memchr`/`memmem` to byte loops.
- Filter cheaply before parsing JSON or reading process arguments.
- Animations and timers stop when nothing is visible and slow down when nothing changes.
- No SwiftUI for anything redrawn several times a second: draw it with Core Graphics in a plain
  `NSView`. Never write a `@Published` value on a timer unless it actually changed.
- Don't spawn processes on a timer; cache what they answer by the input file's mtime.
- Costly readings that nobody is looking at go hourly, with an on-demand refresh when a view opens.
- Measure before and after (above) and put the numbers in the commit message.

## Measurements

MacBook Pro (Mac16,1, 120 Hz), ~3,100 main transcripts and ~2,800 subagent logs across 5 config dirs,
~1,000 desktop chat records, ~770 user processes.

Before (installed 0.5.0, 60 s): CPU 18-25 % at rest with spikes to 82-90 %, average 26 %; RSS ~54 MB.
`sample` showed the monitor thread busy for the full 5 s in `TranscriptScanner.locate`, the system
queue busy ~60 % of the time (reading every process's arguments, CacheDelete for free disk) and the main
thread ~33 % drawing the pet.

Per operation (debug build, best of 3; release is faster):

| Operation | Before | After |
|---|---|---|
| Locate all transcripts | 0.9-1.5 s | ~40 ms (unchanged folders) |
| List Claude processes + runners | 25-55 ms (all ~770 processes' args) | 1-5 ms |
| Free disk reading | 0.1-0.3 s every 5 s | same, once a minute |
| Clean-up sizes | ~7 s every 10 min | hourly / on view |
| Transcript meta, 30 largest | ~1 s | ~0.1 s |
| Steady-state transcript scan | | ~4 ms |
| Terminal chats (5 dirs) | | ~15 ms, ~130 ms when re-listed (every 30 s) |

Expected after (estimate; measure the installed build with the steps above): idle ~1-2 % with the pet
shown asleep (6 of the previous ~120 frames a second), well under 1 % with it hidden or the displays
asleep; polls of tens of milliseconds instead of seconds.

### Second pass (0.6.0 → this branch)

Installed 0.6.0, pixel buddy shown and walking (agents working), 30 s: CPU 13-15 % (top 10-29 %), of
which the main thread 8.7 % and the rest ~4.5 %. `sample` (20 s): the main thread busy ~17 % of the
time in Core Animation commits, `NSHostingView.layout`/`updateConstraints` and
`BuddyPet.step`/`BuddyView.body` (the TimelineView pet, ~150 fills per pixel-critter frame, the pet view
re-evaluated on every step by `facingLeft` writes); the system queue in `ProcessScan.sample` (path and
responsible pid for every process) and `NSRunningApplication.bundleURL` (LaunchServices XPC) every
5 s; six `osadecompile` children every 30 s from profile discovery.

Side-by-side debug build (`CLAUDE_WATCH_DATA_FOLDER=claude-watch-perfbench SW_NO_BRIDGE=1`, mood forced
with `SW_BUDDY_MOOD`, pixel style, main window closed), main thread busy share from `sample` (10 s):

| State | Before | After |
|---|---|---|
| Pet asleep (6 fps) | 4.2 % | 0.4 % |
| Pet walking (30 fps + window moves) | 8.3 % | 3.2 % |
| Pet walking + Dock tile + menu bar | 8.5 % | 5.6 % |

Whole process (`ps` CPU time over 60 s, debug): pet hidden 0.82 % → 0.63 %; pet asleep 2.7 % → 1.05 %.
Release builds are cheaper still; the walking pet also costs WindowServer for each window move,
which no in-process measurement shows.

