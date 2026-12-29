# Black & White.app

A double-clickable macOS app that starts the native Black & White builds (`native/bw-native`,
the original code lifted to run on Apple Silicon): the 1.00 build for an unpatched copy of
the game, and the Fan Patch 1.42 build for a patched one. This is the released app: it holds
none of the game's worlds, creatures, sounds, music, movies or text, and no program file of
the game, and it does nothing until the player adds their own copy of the game. For each
version it carries only patches, `Contents/Resources/ProgramKit/*.bwpatch` for 1.00 and
`Contents/Resources/ProgramKit-142/*.bwpatch` for Fan Patch 1.42 (`program_patch.py` makes
them from a program file of a copy of the game and the build's), and the code translated
from the game's program. A `--release` build checks that no program file of the game is in
the app (`no_program_files.py`). The top-level README lists what is in the download.

## The short way (playing)

1. Put `Black & White.app` (and `Black & White Settings.app`, if you want it) in Applications.
2. Open it. The first start shows **Add Your Disc**: choose the `.iso` image of your Black &
   White disc, a folder that is a copy of the disc, or the folder the game is installed in.
   The app reads what you chose, checks the game's files against `game-manifest.json`, and
   builds its game folder under `~/Library/Application Support/Black & White`. What you chose
   is only read and is not needed again. Set-up takes under a minute and about 3 GB.
3. Press **Play Black & White**. Every later start goes straight to the game.

Supported: a complete copy of the game in English — the original disc as sold, or a copy
patched to 1.10, 1.20 or the Fan Patch 1.42. Copies of 1.00, 1.20 and Fan Patch 1.42 have been
tried (see "Checked on this Mac" below); 1.10 has not. Another language edition is not
supported: the voice-over files are checked against the English ones, so a copy in another
language should be refused (this has not been tried). The program files are made at set-up
("generated" elsewhere in this file means this). For 1.00 they come from the player's copy: the
four libraries as they are (from the disc's installer, or the installed folder), and
`runblack.exe` either as it is, when it is already the build's, or made from the disc's form
with a patch. An installed copy without `lhlogr.dll` (the game's installer puts that file in
the Windows system folder) is asked for the disc instead. The app carries one patch per
pressing and program file that differs from the build's
(`<file>.<first 12 hex digits of the pressing's sha256 of it>.bwpatch`: the
`runblack.exe` of every pressing, and `lhlogr.dll` of the European disc, whose copy carries a
build stamp of its own in 17 bytes) and uses the one made for the player's file. A pressing it
does not know yet is refused with that code, which the player is asked to report. To add a
pressing, put its program files (from its disc's `data1.cab`, `Program Files` and `Plugins`,
and `LHLogR.dll` loose on the disc) in a folder of their own under `native/app/pressings/` (or
the folder `BW_PRESSINGS_DIR` names), and build the app again; files that are already the
build's are skipped, and `program_patch.py name <file>` prints a file's code. The English (US)
and European discs have been checked. The European disc names its long file names only in its
Joliet directory and calls one installer group `TextScript - English` (the US disc's is
`TextScript - USA`, given in the manifest as `src_alt`); the front door reads both. For
Fan Patch 1.42 they come from the player's copy the same way: the libraries as they are (a
copy updated to 1.20 and a Fan Patch copy hold the same three), `runblack.exe` as it is when
it is already the build's (the current Fan Patch's) or made with the patch for a 1.20 copy's
or the older Fan Patch's, and `LHLogR.dll` as it is when it is the Fan Patch's or made with
the patch for the discs' (a copy updated to 1.20 has none in its game folder: the front door
says so, and a copy of the disc's file laid in the folder will do). A form it does not know is
refused with its code, as for 1.00; to add one, put the file in a folder of its own under
`native/app/pressings-142/` (or the folder `BW_PRESSINGS_DIR_142` names) and build again. The
game content
is checked file by file (the files a patch changes are accepted in any of their
known forms). An unpatched copy plays the 1.00 build; a patched one plays the Fan Patch 1.42
build (the 1.42 program is the patched program a 1.10/1.20 copy is updated to). The patches also
add files no disc has, which `game-manifest-142.json` marks `"from": "patch"`. The 1.42 program
stops as it starts without two of them, `Scripts/InfoScriptPatch2.txt` and
`Scripts/InfoScriptMultiplayer2.txt`: a patched copy without either is refused by name, and a
game folder set up without them counts as not set up, so the set-up window opens and asks for the
patched copy again. An optional file in a form the app does not know (`ScriptLibraryD.dll`, a debug
library, for one) is left out of the game folder. A copy that
is incomplete or not the game is refused with a plain message and nothing is set up.
Creature Isle, the expansion, is not supported yet: its discs and folders are refused with
a plain message (a folder with the expansion installed in it sets up the base game it
holds). Requirements: Apple silicon, macOS 27 (this build), about 3 GB free. It has been
tried on one Mac only (an M2 Pro with 16 GB on macOS 27.2); macOS 27.0 and 27.1 are untried,
and parts of the app were built for 27.2.

## Building it

```
python3 native/app/build-app.py --release --out <folder>   # the copy for other Macs
python3 native/app/build-app.py --install                  # this Mac (keeps using its own game files)
```

`--release` names no game folder or disc copy of the building Mac in `defaults.conf`, so the
app's first start is always the add-your-disc step. Without it, the app uses the folders
`stage-game.py` or `import-game.py` already made on this Mac. The first start needs no
Terminal and no tools of the Mac's own: the disc importer runs inside the app (the compiled
front door, `frontdoor/`, with `unshield` bundled). `import-game.py` remains as the same
import from Terminal (it needs `unshield`, which it does not install: `brew install unshield`),
and `tests/frontdoor.sh` exercises the in-app one.

Then open `~/Applications/Black & White.app` from Finder, Launchpad or the Dock. A start takes
the mouse and keyboard for the game, as the foreground runs of `bw_native` do.

The screen, resolution, frame limit and sound are chosen in `~/Applications/Black & White Settings.app`
(built and installed beside the game; see "The Settings app" below) before the game is started, not by
editing a hidden file. While you play, the Screen and Resolution choices are in the game's own Options
screen as well, with a Sound switch and a Master Volume of the port's (Esc, then the Options tab; see
"In the game" below).

### A release for other people

Build it from clean checkouts in a folder of its own, so that `BUILD-INFO.txt` says "clean" and
nothing of this working tree is in it:

1. Clone the committed `bw-native` and `swarc` trees side by side in a folder of their own. A clean clone
   also needs what the working tree gets from its neighbours:
   - `parity/core/parity_core.h` beside the clones (the committed copy of this repository's
     `native/parity/core`; `bw-native` includes it from `../parity/core`);
   - the three pinned dependency clones its build expects (`softfloat`, `zydis`, `coremath`, at the commits
     SwARc's CMake file names) as `swarc/out/build/release/_deps/<name>-src`, because the build never
     downloads anything;
   - the lifted sources (`generated*`, untracked), linked in from this repository and listed in each
     clone's `.git/info/exclude`.
2. Configure each build in its own folder (`-G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo`, `/usr/bin/clang`,
   `-DBW_VERSION=100` or `142`) with `-DBW_NO_REPO_DIR=ON` (the program then compiles in no folder of its
   checkout; the launcher passes the program file, the game folder and the disc itself), and build
   `bw_native` and `bw_native_142`. The two builds can run side by side; each lifted-code file needs up to a
   gigabyte while it compiles, so keep an eye on the Mac's memory.
3. `python3 native/app/build-app.py --release --out <folder> --build-dir <1.00 build> --build-dir-142 <1.42 build>
   --bw-tree <bw-native clone> --swarc-tree <swarc clone> --ffmpeg-dir <folder with the five libraries of an
   LGPL-only FFmpeg 8.1.x build>`. A release strips the debug map from the project's programs and libraries
   (it names the folder of every file they were made from), refuses a GPL-built FFmpeg or a GPL library, and
   refuses to finish if any file in either app still names the home folder, this repository or the
   checkouts; `tests/release-paths.py` and `tests/release-licences.py` check those checks.
4. Zip the two apps with `release/READ-ME-FIRST.txt` and a `Licenses` folder holding the licence texts of
   exactly the libraries that are bundled, a README and `SOURCE-OFFER.txt` (the last release's zip has such a folder; remove the
   folder of any library no longer bundled).
   Zip with `zip -qryX`, unzip the result somewhere else and start the unzipped app:
   `APP=<unzipped app> SETTINGS_SEED=<a settings.conf with GAME_DIR, DISC_DIR and GAME_VERSION>
   native/app/check-start.sh` (every phase uses scratch support and log folders).
5. Make the two files the Updates section of the Settings app looks for, from the finished zip, and upload both
   beside it when the release is created (without them the Settings app says no update information is
   published): `python3 native/app/make-update-manifest.py <zip> --out <folder>` writes `update.json` and
   `update.json.sig` and has the Settings app inside the zip check them (see "Updates" under The Settings app).
   It needs the signing key, `~/.bw-port/update-signing-key`, which is outside every repository, and the apps
   need their release number (`RELEASE-VERSION`) and `update-public-key.txt`, which `--release` insists on.

## First start on macOS (Gatekeeper)

The app is signed ad hoc (`codesign -s -` in `build-app.py`); it is not notarised. An app
built on this Mac carries no quarantine mark and opens normally. A downloaded one may be
refused by Gatekeeper on its first launch. Open System Settings → Privacy & Security, scroll
down and click **Open Anyway**, then **Open** (Apple's "Safely open apps on your Mac"). Or
clear the quarantine mark first:

```
xattr -dr com.apple.quarantine "$HOME/Applications/Black & White.app"
```

Use the real path of the app if it is somewhere else.

## Why the game files are copied (`stage-game.py`)

macOS keeps `~/Desktop`, `~/Documents`, `~/Downloads` and other drives private from each app until
the user lets it in. An app whose main program is a shell script cannot even be asked: the system log
shows the request attributed to `/bin/bash` and answered with "auth_value absent", and every read ends
as "Operation not permitted". A game folder on the Desktop, which reads fine from Terminal, is therefore
unreadable when the app is started from Finder. (Seen on this Mac, 2026-11-08: the first start
through `open` stopped at the check of `runblack.exe`.)

`stage-game.py` copies the game folder and the disc copy to
`~/Library/Application Support/Black & White/` (`Game`, `Disc`, `Disc.volume`), which any app may read.
On the same APFS volume the copies are clones: they share the originals' disk blocks until a file
changes, so the 1.3 GB cost about 1 MiB of disk and took a fraction of a second. It checks that the
copy has the same number of files and bytes, refuses to overwrite a different earlier copy without
`--replace`, and, if the folders were on another volume, would need a full copy and refuses when that
would leave under 15 GiB free.

`stage-game.py` copies an install folder and a disc folder that are already on disk. To start from the
disc image instead, use `import-game.py` (next section).

If the game folder the app is set up to use is under one of those private folders anyway, the start stops with
a message that says so, instead of a misleading "no runblack.exe".

## Importing from the disc image (`import-game.py`)

```
python3 native/app/import-game.py --iso ~/Downloads/BNW.iso        # into ~/Library/Application Support/Black & White
python3 native/app/import-game.py --iso BNW.iso --dest <folder>     # or somewhere else
python3 native/app/import-game.py --iso BNW.iso --replace           # again, replacing an earlier import
python3 native/app/import-game.py --check "<folder>/Game"           # check a game folder; changes nothing
```

The image is your own copy of the game (an ISO 9660 image); an installed copy of an English
version can be used instead (`--folder`), as can a folder that is a copy of the disc (`--disc`).
The script reads the image without mounting it, puts the disc's files in `Disc` (read-only, with `Disc.volume`), unpacks
the installer's cabinets with `unshield` (`brew install unshield`; it is not installed for you) and builds `Game`
as `game-manifest.json` says. The manifest lists, for each of the game folder's 1,063 content files, where it comes
from on the disc, its size and its SHA-256 (paths and hashes only, no game data), and every file is checked as
it is made; the five program files are copied from the folder `--program-dir` names, which the app makes at that
moment from the player's copy (see "The short way" above): a file that is already the build's as it is, the others
with the app's patches. If a content file is missing or is not one of its known forms, nothing is put in place and the
script says which. The folder is the install layout that the installer makes, plus the music an install leaves
out. `make-game-manifest.py` writes the manifest from a folder known to work and the other versions' folders.

Checked on this Mac (2026-11-11): the in-app importer set the game up from a retail-style disc
folder with no program file on it, from the disc image, and from installed 1.20 and Fan Patch 1.42
folders; each result checked out at 1,068 of 1,068 files (1,063 content + 5 generated program
files), and the 1.20 and 1.42 setups started and played the intro.

Checked on this Mac (2026-11-11, for the 0.3.0 release): the release app's importer set the
game up from the disc image (recorded as Black & White 1.00) and from an installed Fan Patch
1.42 folder (recorded as Fan Patch 1.42); the launcher's dry run started `bw_native` for the
first and `bw_native_142` for the second, and the bundled `bw_native_142` ran from inside the
app and played the intro with no `FATAL` line. A Creature Isle disc copy was refused and the
base game already set up was left as it was.

Checked on this Mac (2026-11-24, for the 0.4.0 release, with the program files made from the player's copy): the
release app's front door set the game up from the US disc image and from the European disc image (both recorded as
Black & White 1.00), from the installed 1.00 folder, from the Fan Patch 1.42 folder, from an installed 1.20 folder with
the US or the European disc's `LHLogR.dll` laid in it, and from a folder holding the older Fan Patch's `runblack.exe`
(the last three recorded as Fan Patch 1.42). Each result checked out against the manifest (`--check`: 1,068 of 1,068)
and its five program files were byte for byte the build's. A plain installed 1.20 folder (no `LHLogR.dll`) was refused
with the ways on, a Fan Patch folder whose `runblack.exe` had one byte changed was refused with its code, and a folder
that is not a copy of the disc was refused; none left anything behind. The release build's check found no program file
of the game in the app (52 files against 20 originals), and the same check on the unpacked download found none and
failed, as it should, on planted copies.

Checked on this Mac (2026-11-09): an import of the image into a scratch folder took 5 seconds and all 1,068
files matched the manifest. The result was identical, file for file, to the staged copy that the parity runs
use, except two textures (`Data/Textures/PlayersSymbols.raw` and `PlayersSymbolsa.raw`, which the game seems to
write to) and two leftovers of earlier runs (`MemoryLeaks.txt`, `Profiles/`); the disc copy and `Disc.volume`
were identical to the earlier ones, byte for byte.

## Build it (`build-app.py`)

```
python3 native/app/build-app.py            # writes native/app/out/Black & White.app and Black & White Settings.app
python3 native/app/build-app.py --install  # and copies both to ~/Applications (not while either is running)
python3 native/app/build-app.py --force    # build although a build (ninja or cmake) is running
```

Options: `--build-dir` (default `native/bw-native/build/release`), `--out`, `--game-dir` and
`--disc-dir` (the folders written into the app as its defaults; without them the copies made by
`stage-game.py`, or, if there are none, the repository's `native/run/game` and `native/run/cd`).
`--build-dir-142` (default `native/bw-native/build-142`) names the Fan Patch 1.42 build folder.
The Creature Isle build (`--build-dir-ci`) is bundled only with `BW_INCLUDE_CI=1`; it is not
part of a release yet, and the front door refuses the expansion with or without it.

The script:

1. refuses to start with under 12 GiB free (and warns under 15 GiB); refuses while a build is
   running (unless `--force`); and refuses if `bw_native` changes during a pause of a second and a half
   before it is read, so a program that is still being linked is not packed;
2. copies `bw_native` and every non-system library it needs (SDL3, ffmpeg and what ffmpeg pulls in,
   the recompiled-code libraries, shader tools; 25 at the time of writing) into the bundle and points
   each one at the bundled copies (`install_name_tool`, `@rpath`). With `--ffmpeg-dir` (or `BW_FFMPEG_DIR`)
   the five ffmpeg libraries come from that folder, and `--release` refuses an ffmpeg built under the
   GPL or with a GPL library (x264, x265), because the game programs are not GPL. The program itself is
   never re-linked, because the lifted game needs the low 4 GiB of address space that its `__PAGEZERO` reserves;
3. signs everything ad hoc (`codesign -s -`), which is what a locally built app needs on Apple Silicon;
4. writes `Contents/Resources/BUILD-INFO.txt` (build time, source revisions with a note when they had
   uncommitted changes, the SHA-256 and write time of `bw_native` as built, the write time of the
   newest library built in this repository, the library count, and a note when a source file of either
   tree (code and CMake files, not tests, tools or notes) was written after the newest part of the
   build) and `defaults.conf` (the game folder and the disc copy; no program is pinned there —
   the program a start insists on follows the version the player's set-up recorded);
5. checks the result: `codesign --verify --deep --strict`, every dependency is a system library or a
   bundled `@rpath` one, the run paths are exactly the intended ones, and the bundled
   `bw_native --help` starts and exits 0;
6. builds `Black & White Settings.app` beside it from `settings/BlackWhiteSettings.swift` (`swiftc`, system
   frameworks only), signs it ad hoc and checks it the same way, running its own checks
   (`--selftest`) from inside the finished bundle. The same program is also put in the game's
   `Contents/Helpers` before the game app is sealed, and the check of the game app runs it from there
   (`--game-menu`), because the game's own Options screen runs it (below): the game then has its Screen and
   Resolution rows wherever the game app is put, with or without the Settings app beside it.

The apps are built in a hidden folder and renamed when complete, so a failed build never replaces a
working app. It does not build `bw_native`; build that first, and build the app again to pick up a newer one.

## Controls on a Mac

Black & White is played with the mouse. On macOS:

- **Right button:** Control-click and Option-click are sent to the game as the right mouse button (the
  modifier chosen at press is kept through release; the system two-finger click also arrives as the
  right button).
- **Zoom:** Scrolling up and down with two fingers on the trackpad (or the wheel of a mouse) is the game's
  wheel, in whole notches (SDL's accumulated step), and it only zooms. Sliding the fingers sideways does
  nothing. A pinch gesture is the wheel too, one notch per one-eighth of a doubling in scale.

Details: `native/NOT-ORIGINAL.md` ("Mouse buttons and the trackpad"). `BW_TRACE_INPUT=1` logs input.

## Frame rate

With a person at the window the game shows at most 60 pictures a second. To change that, put
`FPS_CAP=n` in `settings.conf` (`0` means no limit). A `settings.conf` made by an earlier build does not
list the key: add the line yourself. (The same limit is the environment variable `BW_FPS_CAP`; automated
runs started with `BW_BACKGROUND=1` have none unless one is set.) The cap limits how often the game
draws, not how fast it plays: the game's turns run at about ten a second from the clock. See
`native/NOT-ORIGINAL.md` ("Frame rate").

On this Mac, with no cap, a hidden window, and the heaviest known Land 4 scene: about **108–128
pictures a second** at logical **1280×800** (classic); the **1440p** and **4k** picture presets (below)
measured about **114–128** and **112–127** in the same conditions. Those numbers are from automated runs,
not yet from a person playing in a foreground window.

## How to quit

Closing the window, Cmd-Q, choosing Quit from the Dock, or Alt+F4 all reach the game as a close
request (`WM_SYSCOMMAND` / `SC_CLOSE`), as on Windows. The game's handler sets its terminate flag;
the main loop acts on it during play, not during logos, movies, loading, or while the Land 1 opening
cinematic still holds control.

During those moments the game ignores the request, as the original does. On the first request a
timer starts: if the game is still running after `QUIT_GRACE_MS` milliseconds (`settings.conf`; default
15000; `0` means never) the app ends it, with status 0. When the game can stop, it ends itself about
1.1 s after the request (the check is in `native/NOT-ORIGINAL.md`). The environment variable is
`BW_QUIT_GRACE_MS`.

## What a start does (`launcher.sh`, the bundle's main executable)

1. Reads `defaults.conf` from the bundle, then `settings.conf` from
   `~/Library/Application Support/Black & White/` (created with every setting explained on the first
   start). The files are parsed as plain `KEY=value` lines with a fixed list of keys and are never run
   as shell, so nothing in them can execute.
2. Checks that the game folder has the four lifted libraries' originals, that the disc copy and its
   `.volume` label file exist, that macOS lets the app open them, and that the game program of the
   version the set-up recorded (`GAME_VERSION` in `settings.conf`) can be found with its pinned
   SHA-256: for the base versions `bw_native` or `bw_native_142` is started with the generated
   `runblack.exe` of the matching build, taken from the game folder (an `EXE` in the settings
   must match as well). Anything missing stops the start with a dialog saying what and where.
3. Writes the screen size into the game's registry file (`data/bw/registry.txt`), creating the file in
   the runtime's own format if it does not exist and otherwise changing only the picture width and height lines
   (`screenw`, `screenh`).
4. Opens a log in `~/Library/Logs/Black & White/native-<date>-<time>.log` (newest ten kept) and starts
   `bw_native` with its output going there. If the run ends and the log contains a `FATAL` line, a
   dialog offers to show the log.

Settings (all optional; the Settings app writes the first eight): `SCREEN_MODE`
(`window` the default or `desktop`; `exclusive` is still read), `RESOLUTION` (`1280x800` by default; the
game's own picture size), `PICTURE` (`classic` the default, or `native`; the older `1440p` and `4k` are still
read), `RENDER_SCALE` (`0.5`–`4`; empty or `auto` is Automatic, the display's own pixel density: 2 on a Retina
display, 1 on others, worked out at each start; how many times finer the world is drawn than the picture
size), `FPS_CAP` (pictures a second, default 60, `0` none), `AUDIO` (`device` or `off`), `CONTROL_WORDS`
(`auto` the default, `mac` or `windows`: how the game words its keys and mouse buttons, below),
`CONTROL_PICTURES` (`auto` the default, `original`, `mouse`, `magic-mouse` or `trackpad`: the pictures the game
draws beside its controls, below), and, set by hand only, `GAME_DIR`, `DISC_DIR`, `EXE`, `DATA_DIR`, `POINTER` (`absolute` or `virtual`, for the pointer work in
progress; empty means the runtime's default) and `QUIT_GRACE_MS` (default 15000, `0` none).

## The Settings app

`Black & White Settings.app` is the one place a player changes the above, so nobody has to find or edit a
hidden file. `build-app.py` builds it with the game and `--install` puts it beside the game in
`~/Applications`. The game reads its settings once, when it starts, so a change is used the next time the
game is opened; the original asks for the same ("The video detail setting which you have chosen will only
take effect next time you start Black & White", from its own text).

| Setting | Choices | What it does |
| --- | --- | --- |
| Screen | Window; Full screen | `SCREEN_MODE` `window` or `desktop` (the display-switching `exclusive` is shown only when the file already asks for it) |
| Resolution | one list of seven sizes and "Match this display", each **named by the pixels the game draws**: on a Retina display 1440p (2560 × 1440), 2560 × 1600 (recommended), 2880 × 1800, 3360 × 2100, 4K (3840 × 2160), 3840 × 2400, 2048 × 1536 | `RESOLUTION` (the game's own picture size: more of the world on screen, smaller buttons) with the sharpness below. The name is the size times the sharpness, so 4K is the 1920 × 1080 picture drawn twice as fine. "Match this display" is the display's size in points as even numbers, worked out at each start |
| Advanced: Sharpness | Automatic, 1×, 1.5×, 2×, 3× | `RENDER_SCALE`. Automatic (the default) is the display's own pixel density, 2 on a Retina display and 1 on others, so the window is as many points as the picture has pixels; the numbers draw the world that many times finer than the picture, and in a window the window grows with it. The list is closed unless the file holds a sharpness that is not Automatic |
| Frame rate limit | 30, 60, 120, no limit | `FPS_CAP`. The game's own speed does not change |
| Play sound | on, off | `AUDIO` |
| Key and mouse names | Automatic, Mac, Windows (the original's) | `CONTROL_WORDS`. Automatic (the default) is the Mac's words on a Mac and the original's anywhere else, worked out at each start. The Mac's words are Command, Option, Delete, Return, Click, Right-Click, Command-Click, Scroll Up and Scroll Down, in place of the original's Ctrl, Alt, Backspace, Enter, LMB, RMB, MMB, Wheel Up and Wheel Down, on the game's Controls page and on its key caps; the game's pictures are not changed. See "Key and mouse names" below |
| Control pictures | Automatic, Original game, Mouse, Magic Mouse, Trackpad | `CONTROL_PICTURES`. The small pictures the game draws beside its controls (which mouse button, the wheel): the game's own are drawn for a Windows mouse, and the app carries three sets drawn for this port in the game's colours. Automatic (the default) is the set for the pointing device this Mac has, worked out at each start: a Magic Mouse, else a Magic Trackpad, else another mouse, else the built-in trackpad. It can also be changed while the game is open, on the Controls page of the game's own Options screen (below). See "Control pictures" below |
| New games | Ask me, or one of the answers | `NEW_GAME`: `ask` (the default), `beginning`, `lessons`, and with the Fan Patch `creature`, `trained` or `keep`. Not a row in this window: the line under the buttons of the game's main menu sets it (see "The question at the start of a new game"); `--set newgame=…` sets it here |
| Master volume | 0 to 100 | `VOLUME`, over everything the game plays. Not a row in this window: the game's own Options screen sets it while you play (below); `--set volume=…` sets it here |

On a display with a pixel density of 1 the same list names the sizes by their own pixels (720p (1280 × 720),
1280 × 800 (recommended), 1080p (1920 × 1080), …): the list always says what is drawn, so there is nothing to
add up. Under the choices the window says, in plain words, what they come to on this display: the pixels the
picture is drawn at and the size in points of the window (the standard 1280 × 800 picture at Automatic is a
1280 × 800-point window on a 2056 × 1329-point Retina display, drawn at 2560 × 1600 pixels; at a sharpness of
1× it would be a 640 × 400-point window). It says when the game is open and what the buttons will do:

- **Save** writes the file. The one it replaces is kept beside it as `settings.conf.previous`. Keys the app
  does not manage (`GAME_DIR`, `DISC_DIR`, `EXE`, `POINTER`, `QUIT_GRACE_MS`, …) are kept as they were.
- **Save and Play** (or **Save and Restart Game** when the game is open) saves, asks a running game to quit the
  way Cmd-Q does (so the game saves as it ends, the same path as closing it yourself), waits for it, and opens
  it again. It waits up to 25 seconds: a game at a moment that ignores a quit (the opening films, loading)
  ends itself after `QUIT_GRACE_MS` (15 seconds unless the file says otherwise), as it does when closed by
  hand. If it is still there after that, the app says so and does not open a second copy.
- **Recommended** puts the choices that suit this Mac in the window (Window, the standard picture size at
  Automatic sharpness, so the window is 1280 × 800 points on a Retina display, 60 pictures a second, sound on);
  Save makes them the file's. It never touches saved games, profiles or the game's own registry. A settings
  file that leaves `RENDER_SCALE` empty (or out) is Automatic for the launcher as well, so a file saved with
  nothing chosen and one that was never made give the same window.
- **Show Settings File** and **Show Logs** open Finder at them.

A `settings.conf` made by an earlier build is read as it stands (including `PICTURE=4k`, which shows as
1920 × 1080 at a sharpness of 2×, named 4K (3840 × 2160)); saving it writes the same picture in the new form.
One thing changed with the Automatic sharpness: an older file that leaves `RENDER_SCALE` out, which used to be
drawn at 1× (a 640 × 400-point window on a Retina display), is now Automatic (a 1280 × 800-point window there).
Writing `RENDER_SCALE=1` brings the small window back.

Without a window, for tests and scripts: `BlackWhiteSettings --selftest` (checks the reading and writing of
the file), `--print`, `--window-size`, `--list-resolutions` (the Resolution list as the window words it, each
with the `resolution=` value it is set by), `--game-menu` (what the game's own Options screen is given, below)
and `--set screen=… resolution=WxH|native sharpness=auto|1|1.5|2|3 fps=… sound=on|off volume=0..100
words=auto|mac|windows pictures=auto|original|mouse|magic-mouse|trackpad
newgame=ask|beginning|lessons|creature|trained|keep`, which with `--restart-game` also quits a running game and opens it again, as Save and
Restart Game does.
`BW_APP_SUPPORT_DIR` and `BW_APP_LOGS_DIR` move the folders it uses, as for the launcher.
`native/app/tests/settings-app.sh` checks the app against the launcher in a scratch folder: what the app writes
is read back by `launcher.sh` as the app meant, an earlier file's other keys survive a save, and the game's
Options screen is given the same list the window shows.

### Key and mouse names

The game words its keys and mouse buttons for a PC: Ctrl, Alt, Backspace and Enter, and LMB, RMB, MMB, Wheel Up
and Wheel Down, on the Controls page of its Options screen and in the key pictures it draws in hints. The **Key
and mouse names** choice (`CONTROL_WORDS`) has the game use this Mac's words instead:

| The original's | This Mac's |
| --- | --- |
| Ctrl, Right Ctrl | Command, Right Command |
| Alt, Right Alt | Option, Right Option |
| Backspace | Delete |
| Delete | Forward Delete |
| Enter | Return |
| Num Enter | Enter |
| LMB, RMB, MMB | Click, Right-Click, Command-Click |
| Wheel Up, Wheel Down | Scroll Up, Scroll Down |

Only the words change. The keys are the same keys (the Control key still works as the game's Control key), the
game's pictures are as they were, and a binding means what it meant. **Automatic**, the default, is the Mac's
words on a Mac and the original's anywhere else (`uname -s` says which, at each start); **Mac** is the Mac's
whatever the device; **Windows (the original's)** keeps the original's whatever the device, for a player who
prefers them. Every other key keeps its name.

How it reaches the game: `launcher.sh` works out which words apply and, for the Mac's, sets `BW_KEY_NAMES=mac`
(read by the program's Win32 layer, which names the keys) and `BW_MOUSE_WORDS=mac`. The mouse words are five
entries of the game's text file `Scripts/InfoScript2.txt`; with the Mac's words asked for, `bw_native` writes a
copy of that file with those five words changed (nothing else, and the number and order of the entries as they
were, since the game finds a text by its place in the file) to `<data folder>/bw/install/Scripts/InfoScript2.txt`,
which the game reads in place of its own. At a start that asks for the original's, it removes a copy it made.
The game's own file is never written; the copy is made on the player's Mac from the player's own file, and is not
part of the app or a release. A file of the player's own in that place is left alone, and a game text that is not
the one this was written for is left as it is (the log says so). A start that sets neither variable, such as a
record, parity or test run, has the original's words.

### Control pictures

Beside many of its controls the game draws a small picture of a mouse: which button to press, or the wheel
(on the Controls page of its Options screen, in its help panels and in the tutorial). They show a Windows
mouse. The app carries three sets of them drawn for this port, in the game's colours, and the **Control
pictures** choice (`CONTROL_PICTURES`) says which the game draws:

| Choice | The pictures |
| --- | --- |
| Automatic (the default) | The set for the pointing device this Mac has, worked out at each start: a Magic Mouse, else a Magic Trackpad, else another mouse, else the built-in trackpad of a MacBook, so a device that is plugged in wins over the trackpad beside it. A Mac that lists none, and anything that is not a Mac, gets the mouse |
| Original game | The game's own pictures. A choice, never what Automatic gives |
| Mouse | A mouse with a wheel, in the original's layout: left button, right button, both, middle, and the wheel's two directions |
| Magic Mouse | Its left or right side clicking, or its whole front clicking and Control-click for the second button when System Settings has the second button off (`MouseButtonMode`; whole is also what the app uses when macOS does not say), Command-click, and a slide of a finger along the front for the wheel |
| Trackpad | One finger pressing the pad down, two fingers pressing it down, one finger with Command, and a two-finger slide for the wheel. The pad lights when it is clicked, so the picture says to press the pad itself |

The pictures are not part of the game's files and the game's own are never written. They are two files, the
colour atlas `mousehelp.raw` (256 × 256, 196608 bytes) and its alpha `mousehelpa.raw` (65536 bytes), in
`Contents/Resources/control-pictures/<set>/`. `launcher.sh` works out the set (`effective_pictures`; the
devices come from `ioreg -r -c IOHIDDevice -l`, which needs no permission, and a Magic Mouse's setting from
`defaults read`) and gives `bw_native` `BW_CONTROL_PICTURES` (`original`, `mouse`, `magic-mouse` or `trackpad`),
`BW_CONTROL_PICTURES_AUTO` (the set Automatic stands for on this Mac, given whatever is chosen),
`BW_CONTROL_PICTURES_VARIANT` (`halves` or `whole`: how a Magic Mouse's second button is set up, given with every
set) and `BW_CONTROL_PICTURES_DIR`. The program then puts the set's two files in
`<data folder>/bw/install/Data/Textures/`, which the game reads in place of its own, next to a marker, `mousehelp.port.txt`, that names the set and holds the SHA-256 of each
file. At a later start the marker is how the program knows its own copy from anyone else's: it replaces its
own copy when the choice changes, takes it out when the original's pictures are asked for, leaves it alone when
it is already the right one, and makes a pair whole again when one file is gone. A picture file of the
player's own in that place (no marker, or one that no longer matches the marker) is never touched; the log says
so and the game draws that file.

The two touch sets draw a different set of cells than a mouse does (a finger instead of a button), and the
game picks the cell from the button it is bound to, so with a touch set the program stands in front of the
game's picture routine (`control_pictures.cpp`, `replace` in the lifter's manifest) and changes what it is asked
for: Move's left button asks for the one-finger cell, and Command-click's middle button for the Command cell,
because the original's own request would reach a cell the touch layout does not use. The mouse set and the
original's need no such change. A start that sets none of the variables (a record, parity or test run) has the
game's own pictures.

In the Fan Patch 1.42 program the choice can also be made while the game is open, on the Controls page of its own
Options screen (below): a **Control Pictures** row under the list of actions offers the same five choices, uses the
one picked at once, in the list above it too, and keeps it in `settings.conf` for the next start. The 1.00 program's
Controls page is the original's; there the choice is made in the Settings window.

### In the game

The Settings app is for before the game starts. Once the game is open, its own Options screen (Esc, then the
Options tab, or Options at the title screen) is the original page with four rows added, set out the way the
original sets its own page out — one column down the middle of the panel, everything centred, a small name
above each added bar:

              Sound Options

           [    SFX Volume    ]
           [   Music Volume   ]
                  Sound
           ◀       On         ▶
               Master Volume
           ◀       100%       ▶

              Video Options

           ◀  Maximum Detail  ▶
                 Screen
           ◀     Window       ▶
               Resolution
           ◀  2560 x 1600     ▶
        A new resolution needs a restart.     (becomes the Apply button once a size is chosen)

           [ ] AutoSave      [ ] Push Scrolling
    Back                                        Quit

The arrows step through the same lists, with the same names, as the Settings window where they overlap (the
game's font has no multiplication sign, so it reads "x"). The two sliders and the detail level are the game's
own, untouched, in their original places. When the game is running with no sound session at all, the page is
the game's own, exactly as the original sets it; the added rows come with the sound session, as there always
is when the game is started through the app.

The rows, and the changes to the main menu described below, are in both programs the app runs: the 1.00
build and the Fan Patch 1.42 build (which a patched copy plays through). It is one piece of code in both;
what differs is where the game keeps the pieces the menus are made from, so each program has its own table
of addresses and field offsets (`native/bw-native/src/versions/v100.h` and `v142.h`, the `BW_MENU_*` lines),
and the addresses quoted below are 1.00's. A program that does not find the page it expects leaves the
original page as it is. Creature Isle's program (put into the app only on request, `BW_INCLUDE_CI=1`) has
no table yet and keeps the original menus.

What takes effect when:

- **Detail** at once, as in the original.
- **Sound** (On, Off) and **Master Volume** (0 to 100, in steps of ten) at once. They are the host's gain
  over everything the game plays, one more multiplier after the game's own mixing: the game sends a volume
  for every sound it plays, its own SFX and Music sliders among them, and these two rows turn the whole of
  it up, down or off on the spot. Both are saved (`AUDIO`, `VOLUME`), so the next start sounds the same. One
  limit: a game started with Play sound off has no sound device open, so it stays silent until the next
  start whatever Sound then says — the row still says what the next start will do.
- **Screen** (Window, Full screen) at once. How the window is shown is the host's choice, not the game's (the
  game always has a window as big as its picture), so the choice goes to the window layer, which moves the
  window into or out of full screen on the spot. It is saved to `settings.conf` as well, in the background
  through `Black & White Settings --set screen=…`, so the next start has it. The green button of the window's
  title bar takes the window into macOS's own full screen as well (the host window can be resized, so the button
  is enabled; `BW_RESIZABLE=0` brings back the fixed window): the picture is fitted into whatever size the
  window then has, so a larger window shows the same picture bigger, not at a higher resolution. The button does
  not change this row, which keeps the choice it was given.
- **Resolution** after a restart, and the page says so. The game makes its picture at the size it reads from the
  settings file once, at start-up, and has no way to change it afterwards. Apply starts `Black & White Settings`
  with `--set … --restart-game`, which writes `settings.conf`, quits the game the way Cmd-Q does (the game saves
  as it ends) and opens it again. The game starts at its title screen, as it does after any quit. A size that is
  chosen but not applied is dropped when the page is left, and nothing is written for it until Apply is pressed.
  If the Settings app cannot restart the game, the button comes back saying so.

How it is put in (`native/bw-native/src/display_menu.cpp`): the Options page is the game's
`MiniDialogBoxOptions`; its `Init` and `InitControls` (vtable slots 0 and 8) and its callback are replaced by
host handlers that run the original and then add, place and read the new controls, which are made with the game's
own constructors on its own heap. `launcher.sh` gives the game the list (`BW_DISPLAY_MENU`, from
`BlackWhiteSettings --game-menu`) and the app to apply it with (`BW_SETTINGS_TOOL`); without both nothing is
installed and the page is the original, which is how every run that is not made through the app goes (tests,
parity runs). The Sound and Master Volume rows set the one master gain of the port's own mixer
(`recomp::audio::GetMixer().set_master`, by way of `display_menu.cpp`), which is where the game's own audio
ends up: the game's audio library calls are answered in `hle_qmixer.cpp`, which gives the mixer a voice for
every sound with the volume and place the game asked for, so the game's SFX and Music sliders act inside the
game exactly as they did, and the two new rows multiply over the result. The launcher passes the saved
`VOLUME` back as `BW_MASTER_VOLUME`, which the mixer starts from. A game whose `AUDIO` is off opens no
device at all, so there is nothing for the gain to let through until the next start. The launcher works the list out again at every start, and the Settings app opens the game again
without the values the first game was started with (LaunchServices would otherwise hand the new game this
program's whole environment), so the rows of the restarted game start from the choices just written. The Screen
choice goes through `SetHostFullscreen` in SwARc's window layer (`user32_window.h`), which changes how the
windows that cover the screen are shown (window, full screen on the desktop, or the display's own mode) and
applies it at once; at start the same policy is whatever `BW_FULLSCREEN` or the configuration says.

The main menu (at the title screen, and on Esc in the game) is also arranged a little differently from the
original: Start Skirmish Game and Join Online Game are not in its main column, which reads Continue Game,
Options and Quit Black & White. They live under an **Online** tab at the top, under a "Coming soon" heading,
because skirmish and multiplayer are not part of this port yet. The buttons are still the game's own and do
what they always did if pressed; the tab is just where they are kept until online play is worked on. The main
column also gains two buttons, **Save / Load** and **Inside Temple**, between Continue Game and Options,
once your Temple is built (until then there is no Temple to go into, and the column closes up without
them). **Save / Load** opens a page of the menu itself, with the tabs Save, Load and Delete and the game's
fourteen save slots: a click on an empty slot saves the game there at once, and a click on a slot that holds a game
asks first ("Replace …?" on Save, "Load …?" on Load) in the game's own message box. A save is the game's own, the
one the Temple's Save Game room makes, so the room shows a save made on the page as a saved game and the page loads a
save the room made. On the Save tab each saved game also has a small **Rename** button at the right end of its place,
which puts the game's own text box over the slot's name (type the new name, up to 31 characters; Enter keeps it, Escape
leaves the old one, and an empty name is refused); the **Delete** tab asks first and then moves the saved game into a
Deleted Saves folder beside the saved games (nothing is erased, so a game can be put back by hand). **Inside Temple**
takes you inside the Temple itself, by the game's own way in (`GGame::GoInsideCitadel`), so everything after the click
is the original's, and Escape leaves it, as the game's own guide says. How it is put in (`native/bw-native/src/main_menu.cpp`): the
same way as the Options page above — host handlers on the menu's `Init` and `InitControls` and on its
callback, the game's own controls — and only when `launcher.sh` starts the game (it sets
`BW_MAIN_MENU=online`). A game started any other way (tests, parity runs) gets the original five-button menu.

Under the main column is one line of its own, **New games**, with an arrow each side of it: what a new game does.
It steps through "Ask me how to begin" (what a new install has) and the answers of the question below, and is kept
in `settings.conf` as `NEW_GAME`. It is there when the game was given the Settings app that writes the file.

### The question at the start of a new game

A new game (the first Land) opens with a box, "How would you like to begin?", and the game waits behind it:

| Answer | What it leaves out | `NEW_GAME` |
| --- | --- | --- |
| Start from the beginning (marked when the box opens) | nothing | `beginning` |
| Skip the lessons | the opening scene, the lessons in moving around and the building of the first Temple, which stands finished | `lessons` |
| Go straight to choosing your Creature (Fan Patch) | also the Temple scene and the walk to the Creatures, and with them the quests The Lost Brother and The Sculptor | `creature` |
| Skip the Creature's lessons too (Fan Patch) | also the Creature's lessons and the Guide's part of the story; the way to the next Land is open from the start | `trained` |
| Keep your Creature (Fan Patch, only when the profile has one) | the same, with the profile's Creature instead of a new one | `keep` |

The last three are Lionhead's own skip from patch 1.1, whose box the Fan Patch shows at every new game; this box
takes its place. The 1.00 program has no such skip, so it offers the first two. **Skip the lessons** is the port's
own and is in both. It changes no file: a short run made of the script's own instructions replaces the start of the
opening's script in the copy the game has loaded, and the story is read from the player's file again at the next
new game. A saved game holds the story it was playing, so a save made after the skip keeps the run, in a script
that has ended by then and that only a new game starts. It is offered only when that script is exactly the one the run is made for. A kept answer that a
new game cannot have (the Fan Patch's on 1.00, or Keep your Creature with none in the profile) is asked about.

Right after a skip the game refuses a save until the Temple has been entered once, as it does in a game played from
the beginning; until then only the game's own save on quitting is made. How it is put in:
`native/bw-native/src/new_game.cpp` and `skip_lessons.cpp`.

### The Controls page

In the Fan Patch 1.42 program the Controls page of the same screen (the list of actions, with a picture beside each
mouse button, the wheel and the gestures) has one row added in the strip under its list, set out as the Options
page's rows are:

              Control Pictures
        ◀   Automatic (Trackpad)   ▶

The arrows step through the same five choices as the Settings window, with the same names (Automatic, Original
game, Mouse, Magic Mouse, Trackpad); Automatic says which set it stands for on this Mac. A choice is used at
once, in the list above the row as well, with no restart, and it is kept in `settings.conf` (through
`Black & White Settings --set pictures=…`, in the background) so the next start draws the same. Original game
takes the port's pictures out of the overlay and the game's own are drawn again. A choice that cannot be made
(the log says why) leaves the row and the pictures as they were.

How it is put in (`native/bw-native/src/display_menu.cpp`, `control_pictures.cpp`): the page is the game's
`DialogBoxKeyBinding`, and its `Init` and `InitControls` (vtable slots 0 and 8) and its callback are replaced by
host handlers that run the original and add and read the row, as for the Options page. A choice runs the step
the launcher's choice runs at a start: the set's two files go into the overlay (or come out of it) and the
remap for the touch sets is set to match; then the game is made to read its picture atlas again at the next
picture it draws (its picture routine keeps the atlas in two variables, which are cleared). The row is there
only when the game was given the list (`BW_DISPLAY_MENU`) with more than one pictures choice, the folder of the
sets (`BW_CONTROL_PICTURES_DIR`), and the choice made at the start could be put in place; otherwise the page is
the original's. The 1.00 program builds without the row (its table of the game's addresses has no entry for the
Controls page or for the picture routine's two variables), so its page is always the original's.

### Picture size

The game thinks in one **logical** size (`RESOLUTION`, written to the registry as `screenw` / `screenh` at
each start). The Mac build draws that picture into a larger image when `RENDER_SCALE` is above 1 and shows it
in the window or on the screen with its shape kept. The **interface does not scale**: menus and hand stay
pixel-sized as at the logical size, only drawn larger on screen.

| `PICTURE` | Logical size | Render scale | Picture drawn |
| --- | --- | --- | --- |
| `classic` | `RESOLUTION` (default 1280×800) | `RENDER_SCALE` (empty or `auto`: the display's density, 2 on a Retina display, 1 on others) | the size times the scale |
| `native` | Main display size in points, rounded down to even numbers (replaces `RESOLUTION`) | the same | the size times the scale |
| `1440p` (older) | 1280×720 | `RENDER_SCALE` (empty: 2; `auto`: the display's density) | 2560×1440 at the default |
| `4k` (older) | 1920×1080 | the same | 3840×2160 at the default |

`RENDER_SCALE` counts with every picture. The Settings app's Resolution list is the same thing in plain
terms: each entry is named by the last column (the size times the scale), so "4K" is 1920×1080 at a scale of 2
and "1440p" is 1280×720 at a scale of 2; there is no separate preset to pick. A 16:9 picture (1280×720,
1920×1080) is **letterboxed** (bars above and below) on a 16:10 display when the picture fills the screen.

How the picture is shown depends on `SCREEN_MODE`:

- `window` (the default): with a render scale above 1 the window has that many of its own pixels for
  each logical pixel, so the larger picture shows one to one. On a Retina display the 1920×1080 picture at
  Automatic (2) is a 1920×1080-point window (3840×2160 pixels, "4K" in the Resolution list), the 1280×720
  one a 1280×720-point window ("1440p"). A window larger than the display's usable area is shrunk, its
  shape kept, to fit, and it is centred. At a scale of 1 the window has one window pixel for each picture
  pixel, which is a small window on a Retina display (1280×800 pixels is 640×400 points).
- `desktop`: the window fills the screen and the picture is fitted into it with its shape kept.
  `native` is meant for this mode.
- `exclusive` has not been tried with the larger pictures. It asks for the smallest display mode
  that holds the logical size, which would be a lower mode than the display's own; use `desktop`
  instead.

Checked by eye on this Mac (display set to 2056×1329 points) before the Settings app existed: `4k` in a
window, 1920×1112 points with the title bar, centred, sharp; `4k` in `desktop`, fitted with bars above and
below; both held a steady 60 pictures a second at the menu.

Checked by script with `check-sizes.sh` (below) on the same display: a resumed Land 2 saved game in a scratch
folder, settings written by the Settings app's own `--set`, the window read from the window system after 100
seconds and compared with the figure the Settings app gives. Every window matched, the game was in play at the
end, and no run wrote a `FATAL` line:

| Resolution (the picture) | Sharpness | Window (points) | Drawn at (pixels) | Pictures a second, no limit |
| --- | --- | --- | --- | --- |
| 1280 × 800 | 1× | 640 × 400 | 1280 × 800 | about 135 |
| 1280 × 800 | 2× | 1280 × 800 | 2560 × 1600 | about 130 |
| 1440 × 900 | 1× | 720 × 450 | 1440 × 900 | about 133 |
| 1680 × 1050 | 1× | 840 × 525 | 1680 × 1050 | about 130 |
| 1920 × 1200 | 1× | 960 × 600 | 1920 × 1200 | about 95 |
| 1920 × 1200 | 2× | 1920 × 1200 | 3840 × 2400 | about 59 |
| 1920 × 1080 | 1× | 960 × 540 | 1920 × 1080 | 7 to 28 (the Mac was short of memory) |
| 1280 × 720 | 1× | 640 × 360 | 1280 × 720 | 38 to 65 (the Mac was short of memory) |
| 1024 × 768 | 1× | 512 × 384 | 1024 × 768 | 44 to 80 (the Mac was short of memory) |
| This display (2056 × 1328) | 1× | 1028 × 664 | 2056 × 1328 | about 66 |
| This display (2056 × 1328) | 2× | 1935 × 1250 (shrunk to fit, shape kept) | 4112 × 2656 | about 55 |
| 1280 × 720 ("1440p") | 2× | 1280 × 720 | 2560 × 1440 | about 89 |
| 1920 × 1080 ("4K") | 2× | 1920 × 1080 | 3840 × 2160 | about 92 |
| 1280 × 800, full screen (`desktop`) | 2× | the screen (2056 × 1290 as the system gave it) | 2560 × 1600 | about 95 |
| 1920 × 1200, full screen (`desktop`) | 2× | the screen (2056 × 1290) | 3840 × 2400 | about 123 |

The frame rates are a floor, not a benchmark: other apps were using the Mac's memory during much of the run
and the game slows sharply when memory is short. The two largest pictures (1920 × 1200 and this display, both
at 2×) ran at about 55 to 60 with the Mac in that state, so they may not hold the 60-picture limit on a busy
Mac. None of these has been played by hand: the pointer in the larger windows, the feel and
the sound are unchecked.

**Automatic is what the launcher does** when `settings.conf` leaves `RENDER_SCALE` empty or out: the display's
own pixel density, which is 2 on a Retina display (a 1280 × 800-point window for the standard picture, drawn
at 2560 × 1600) and 1 on a display that is not. An earlier build's file that left it out gave a 640 × 400-point
window on a Retina display; `RENDER_SCALE=1` gives that back. The Settings app's **Recommended** is the standard
picture at Automatic.

`BW_APP_PRINT_SETTINGS=1` prints the derived `RESOLUTION` and `BW_RENDER_SCALE` without starting the
game (`native/app/tests/picture-settings.sh` runs the cases).

### Updates

The Settings window ends with an **Updates** section: one button, **Check for Updates**, which becomes
**Update to 0.5.0** (the number of the newer release, with its size and a "What's new" note) when the project's
releases page has a newer version. Nothing happens by itself. The app never looks for an update unless the button
is pressed, and installs nothing until **Update to …** is pressed after that. The text under the button says so,
and that the apps now installed go to the Trash and the saved games and settings are not touched. Each state has
its words (checking, up to date, newer version available, downloading with a progress bar and **Cancel**,
installing, done, the game is open, no update information published, this copy cannot update itself, and each way
an update can fail).

What a press of **Update to …** does, in this order; a step that fails stops the update with the apps as they were
and says why in plain words:

1. It reads `update.json` and `update.json.sig` of the newest release
   (`https://github.com/AOJ222/Mac-and-White/releases/latest/download/…`). The signature must be a valid
   Ed25519 signature of those exact bytes under the public key built into the app (`BWUpdatePublicKey`, from
   `update-public-key.txt`). A manifest that is unsigned, signed with another key or changed is refused before
   anything is downloaded.
2. The manifest names the zip, its size, its SHA-256, the release number and the macOS the release needs. A release
   number that is equal to or older than the installed one is "up to date", a number that is not understood is
   refused, and so is a release that needs a newer macOS than this one.
3. The zip is downloaded from the same release and thrown away unless its size and SHA-256 are the signed ones.
4. It is unpacked in a hidden folder beside the apps (`.bw-update-…`) after every entry name has been checked
   (nothing may leave the folder) and, once unpacked, every link (none may point out of its app). Each new app must
   be the right one: its bundle identifier (`local.blackandwhite.native`, `local.blackandwhite.native.settings`),
   the release number the manifest names, and a valid code seal (`codesign --verify --deep --strict`).
5. It refuses while the game is open (the game saves as it quits), when there is not room, and when it cannot
   change the folder the apps are in.
6. Each new app is swapped in with one atomic exchange (`renamex_np`; two renames in the same order where the disk
   cannot exchange two folders), the game app first. If the second fails the first is put back. The apps that were
   there go to the Trash, and the Settings app opens again as the new one.

The game folder, the disc copy, saved games, profiles, `settings.conf` and the logs are never touched, and neither
is anything else in the folder the apps are in. A copy built without a release number (neither `--release` nor
`--release-version`, which is the usual build on this Mac) does not know where to look: its Updates section says so
and offers the releases page.

What a release must carry. `build-app.py --release` needs the release number, from `RELEASE-VERSION` or
`--release-version X.Y.Z` (it goes into both apps as `BWReleaseVersion`), and `update-public-key.txt`; without
either it refuses to build, and it refuses to finish unless the finished Settings app reads the number, the releases
page and the key back (`--update-info`). When the zip is made:

```
python3 native/app/make-update-manifest.py Black-and-White-macOS-v0.4.0.zip --out <folder>
```

writes `update.json` (the zip's name, size and SHA-256, the release number, the date, the macOS needed and the
notes) and `update.json.sig`, then has the Settings app inside the zip check both (`--update-verify`: the
signature is valid under the key it trusts and it reads the same zip back; `--update-inspect`: the zip unpacks the
way an update unpacks it and both apps pass their checks). `--also-check-with <an earlier release's Settings app>`
has that app, the one that must accept the new release, check it as well. The two files are uploaded beside the zip
when the release is created; nothing here uploads anything.

The signing key. `update-sign new-key ~/.bw-port/update-signing-key` makes it (file mode 600; `update-sign` and
`make-update-manifest.py` refuse a key inside a git work tree, also through a link, and never print it). Its public
half is `update-public-key.txt`. Keep a copy somewhere safe and outside every repository: an installed app trusts
only the key it was built with, so a release signed with a new key reaches only people who download it by hand.
`update-sign` is built when needed (`swiftc -O native/app/update-sign.swift -o update-sign`; the manifest tool does
it in a scratch folder).

Without a window: `--update-info` (the release number, the releases page and the fingerprint of the key it trusts),
`--update-check` (looks, installs nothing), `--update`, `--update-verify FILE SIG`, `--update-inspect ZIP VERSION`
and `--snapshot PNG [STATE]` (the Updates section drawn into a picture). For tests, `BW_UPDATE_BASE_URL` (a folder,
a `file:` address or `http://127.0.0.1…`, with `BW_UPDATE_PUBLIC_KEY`) replaces the releases page and nothing else
can redirect an update; `BW_UPDATE_SETTINGS_APP` names the Settings app to replace when the program is not running
from one, and `BW_UPDATE_BACKUP_DIR` is where the replaced apps go instead of the Trash.

`native/app/tests/update.py` checks all of it in a scratch folder with stand-in apps and a stand-in releases page
(a folder, and a small web server on this Mac laid out the way GitHub's is, with redirects, errors, slow and
oversized answers): a good update, equal and older releases, bad, missing and foreign signatures, a changed
manifest, a changed or truncated zip, wrong identifiers and release numbers, zips whose entries or links leave
their folder, a missing or unsigned app, a macOS that is too old, an open game, a failure after the first swap,
apps on another disk, what `build-app.py` insists on and stamps (a release number and the public key, each refused
when missing or malformed, before anything is built), and twelve deliberate breakages (one safety check taken out
of a copy of the program, each of which lets the matching bad case through). It never uses the player's folders or
apps.

## Saves, settings, and reset

- **Settings:** `~/Library/Application Support/Black & White/settings.conf`, written by the Settings app (the
  file it replaces is kept beside it as `settings.conf.previous`)
- **Data (default):** `~/Library/Application Support/Black & White/data` (`DATA_DIR` overrides)
- **Profiles and saves:** `data/bw/install/Profiles/` under that data folder
- **Save backups:** `~/Library/Application Support/Black & White/Backups/Profiles-<number>-<date>-<time>`, a copy of
  `Profiles` that `launcher.sh` makes before each start when something has changed since the last copy. The five
  newest are kept (`BW_SAVE_BACKUPS=<n>` keeps n; 0 makes none), and a copy takes next to no disk space until the saves
  change. To go back: quit the game, move `Profiles` aside, copy the backup folder in its place and name it
  `Profiles`. `tests/save-backup.sh` checks this in a scratch folder.
- **Registry:** `data/bw/registry.txt`
- **Staged install and disc:** `…/Black & White/Game`, `Disc`, `Disc.volume` (from `stage-game.py`)
- **App defaults:** `Contents/Resources/defaults.conf` inside the bundle
- **Logs:** `~/Library/Logs/Black & White/` (ten newest `native-*.log` files)

What resets what:

- **Settings only:** **Recommended**, then **Save**, in the Settings app (or delete `settings.conf`; the
  next start writes a new one). Saved games, profiles and the game's registry are not touched. A change of
  settings only ever changes the picture width and height lines of the registry, at the next start.
- **Everything the game keeps** (saves, profiles, its registry): quit the game, then delete or rename `data/`,
  or individual entries under `Profiles/`. Nothing here does that by itself. The copies in `Backups/` are left.

Run `stage-game.py` again to refresh staged game folders.

## Known problems

- **Autosave:** ~**0.5 s** pause each time (~every ten minutes at the default interval).
- **Start-up crash:** a rare crash at start-up (about **1 start in 45**) was traced and fixed; 150 starts in a row (hidden window, a fresh data folder each) then ran with none. Not repeated by hand in a visible window.
- **Sound and movies:** verified by programs, and by ear and eye on the 1.00 build; on the Fan Patch 1.42 build by programs only.
- **The in-game menus on the Fan Patch 1.42 build:** the Options rows, the Online tab, Save / Load and Inside Temple were shown working in scripted, hidden runs of the packaged game app, started through its front door with nothing else beside it (the title screen, the Esc menu in a game, the Options page, the Online page, and a click on Inside Temple, and on Save / Load the page with a save into an empty slot, the question before a slot is replaced, a load, a rename and a delete), against a game folder made from the 1.00 files with the Fan Patch's files laid over them. The same runs on the 1.00 build look the same. Not done: playing it by hand, Apply (the resolution restart) on the 1.42 build, and a real 1.10 or 1.20 copy.
- **The Save / Load page and the way out of the Temple:** shown working in scripted, hidden runs of the packaged game app, started through its front door: on both programs (the 1.00 program and the Fan Patch 1.42 program) a save into an empty slot, the question before a slot is replaced, a load, a rename (with the 31-character limit), a delete, and Inside Temple with Escape back out of the Temple; on the 1.00 program also every way out of the rename box (Enter, Escape, an empty name, another slot's button), a delete refused with No and a delete of a game just saved, and the Temple's own Save Game room, which shows a game saved on the page, and its red door, after which the game was still running. Not done: using the page with a real mouse, a real 1.10 or 1.20 copy, and typing a label for a slot when saving from the menu (a slot keeps the label it has, or gets "New world"; Rename, or the Temple's room, gives it another). A game saved from the page can keep a picture with the menu in front of it, and a game saved earlier with the old button can load paused (Escape, then Continue Game).
- **Larger pictures:** every size and sharpness the Settings app offers opens a window of the size it says and reaches a saved game in scripted, hidden runs (table above), and the older `PICTURE=1440p` and `4k` ran the heaviest known scene (Land 4) at about 120 pictures a second in hidden runs. None has been played by hand, so the pointer in the new windows, the feel and the sound at 4K are unchecked, and the two largest pictures (1920 × 1200 at 2×, this display at 2×) ran at about 55 to 60 pictures a second while the Mac was short of memory.
- **Black edge:** the last column and row of the picture are black, as in the original (the game's own 2D clip window ends at width − 2 and height − 2).

## Testing the launcher without taking over the screen

`BW_APP_DRYRUN=1` prints what would be started and does not start it. `BW_APP_SUPPORT_DIR` and
`BW_APP_LOGS_DIR` replace the two folders under `~/Library`, and `BW_APP_NO_DIALOG=1` prints the
messages instead of showing dialogs. `BW_BACKGROUND=1` (test mode: no focus, the real mouse and
keyboard are ignored) is passed through to the game, as are the other `BW_*` switches
(`BW_TEST_INPUT`, `BW_SHOT_DIR`, `BW_AUDIO`, `BW_FPS_CAP`, `BW_QUIT_GRACE_MS`, …).
`BW_APP_PLATFORM` replaces what `uname -s` says (the Automatic choices of the key and mouse names and of the
control pictures use it), `BW_APP_IOREG_FILE` names a saved listing of the Mac's HID devices
(`ioreg -r -c IOHIDDevice -l`) to read instead of the live one, and `BW_APP_MOUSE_BUTTON_MODE` (`OneButton` or
`TwoButton`) replaces what System Settings says of a Magic Mouse's second button; `tests/settings-app.sh`
uses them.
`BW_SETTINGS_BIN` names the Settings app's program for the list the game's Options screen is given (the
launcher otherwise looks in the game's own `Contents/Helpers`, then beside itself, then in `~/Applications`;
the log of each start has an `options menu:` line saying which it used, or why there is none); a game opened
again by the Settings app
(Apply in the game, Save and Restart Game) gets the test's switches but not the values the launcher works out.

`native/app/check-sizes.sh` runs the game in the background at chosen screens, picture sizes and sharpness (for
example `check-sizes.sh s2:window:1280x800:2 w4k:window:1920x1080:2`). For each case it writes the settings with
the Settings app's own `--set`, starts the game through the launcher in a scratch folder with a resumed saved game,
reads the window's size from the window system after 100 seconds, takes a picture of the window, and compares
the window with what the Settings app says (`--window-size`). It prints one line per case with PASS or FAIL
(the game did not start, ended early, wrote a `FATAL` line, or opened a window of another size) and the median
frame rate of the game's ten-second reports, which is only a floor: it falls when the Mac is busy with other
work, and the verdict does not depend on it. It waits for the machine's gate and for any other game window to
close, and it never touches the player's settings, saves or logs. `-a` and `-s` name the game app and the
Settings app (the installed ones by default).

To test the path a double-click takes, start the app through LaunchServices with the switches given by
`open --env`, and keep every file the game must read outside Desktop, Documents and Downloads (the
scripted input and screenshot folder too):

```
open -n -g --env BW_BACKGROUND=1 --env BW_APP_SUPPORT_DIR=/tmp/bw/support --env BW_APP_LOGS_DIR=/tmp/bw/logs \
     --env BW_TEST_INPUT=/tmp/bw/script.input --env BW_SHOT_DIR=/tmp/bw/shots --env BW_SHOT_EVERY=450 \
     --env BW_AUDIO=wav:/tmp/bw/out.wav --stderr /tmp/bw/open-stderr.txt "$HOME/Applications/Black & White.app"
```

(`mkdir -p /tmp/bw/shots` first; the runtime does not make the screenshot folder. Stop the game with
`pkill -f "Black & White.app/Contents/MacOS/bw_native"`. Take a turn with the other runs that show a window.)

## Not done yet

- Older macOS: this build needs macOS 27 (the bundled libraries are built for 26 to 27.2).
  A build for older systems means rebuilding every bundled library with a lower deployment
  target, and none has been tested.
- Creature Isle is not supported yet (see "The short way (playing)"): its build does not
  start reliably, so the expansion is refused at set-up for now.
- The app is not notarised, so a downloaded copy needs the Open Anyway step above.
- Nothing the Settings app offers has been played by hand: the sizes at a sharpness of 1× and 2× were run by
  script (`check-sizes.sh`), the app's window and its Save and Restart Game button were driven through the
  accessibility interface, and the game's own Screen and Resolution rows were driven by scripted clicks and
  read from the game's own pictures (the 1280 × 800 window with sound, the 1920 × 1080 window without, the
  title screen's Options page) and its logs (Apply, then the restart into a window and into full screen at
  the new size), not by a person. Full screen was looked at in scripted runs only.
- Foreground double-click (focus, Dock, real input, speaker audio) not watched end-to-end; tests use
  `BW_BACKGROUND=1`.
- Updates have not been tried against GitHub itself: every check uses a stand-in releases page laid out the way
  GitHub's is (the redirects of its release files were looked at with another public project's), and the apps
  replaced were in scratch folders, so whether macOS asks for App Management permission before an ad hoc signed app
  replaces apps in `/Applications` is not known. A copy of the first release to carry the button finds nothing
  newer until a later release is published.
