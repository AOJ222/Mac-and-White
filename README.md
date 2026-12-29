# Black & White for Mac

A native macOS port of **Black & White** (2001, Lionhead Studios) for Apple silicon. It is
an unofficial fan project. It runs as a native Apple silicon app: it does not use Wine,
CrossOver, Parallels or Rosetta.

The download holds none of the game's **content**: the worlds, creatures, sounds, music,
movies and text all come from **your own copy of Black & White**. On first start the app asks
for your copy, reads the game from it, checks every file, and sets itself up. After that it
starts at once and your copy is not needed again. If you do not own the game, this download
cannot do anything for you.

It holds Apple silicon code translated from the game's **program**. The game's own program
files are not in the download, for any version: the app makes them at set-up from your copy,
with patches it carries. See [What is in the download](#what-is-in-the-download).

## Download and play

The latest prebuilt release is on the GitHub Releases page.

1. Download the release zip and unzip it.
2. Move `Black & White.app` into Applications (`Black & White Settings.app` too if you want it).
3. Open it. It is not notarised, so on first launch macOS may refuse: System Settings →
   Privacy & Security → **Open Anyway** → **Open**.
4. Add your copy of the game: an `.iso` image of the disc, a folder that is a copy of
   the disc, or the folder the game is already installed in.
   Set-up takes under a minute and about 3 GB.
5. Play. Later starts go straight to the game.

**Requirements:** an Apple silicon Mac running macOS 27, about 3 GB free, and your own copy
of the game. It has been tried on one Mac only: an M2 Pro with 16 GB on macOS 27.2. Other
chips are untried, and so are macOS 27.0 and 27.1 (parts of the app were built for 27.2, so
it may not run there).

**What you need:** your own copy of Black & White in English: the original PC disc as sold
(set-up has been run from the US disc and from the European disc, each as an `.iso` image),
or a copy patched to 1.10, 1.20 or the unofficial Fan Patch 1.42 by Handsome Matt (credited
below; 1.10 copies have not been tried). A copy updated to 1.20 without the Fan Patch has no
`lhlogr.dll` in its game folder
(the game's installer puts that file in the Windows system folder), and the app says so: copy
the file from your game disc into the folder, or install the Fan Patch over the copy, or
choose the disc itself. Other language editions are not supported yet: the import checks the
English voice-over files, so a copy in another language should be refused (not tried).

## How it works

The original game's x86 code is statically recompiled to native Apple silicon code
(`bw_native`) with [SwARc](https://github.com/JTM-rootstorm/SwARc), an open-source
recompiler and runtime by JT (MIT licence) that this port builds on and extends. The
recompiled game runs against replacements for its Windows, DirectDraw/Direct3D 7,
DirectInput, audio and Bink layers, over SDL and Metal: a mixture of SwARc's runtime code
and replacements written for this port (see `native/NOT-ORIGINAL.md`). At run time the only
game files it reads are in `~/Library/Application Support/Black & White`: the game content
imported from your copy, and the game's program files. The app takes those from your copy
at set-up: the program libraries as they are, and `runblack.exe` (and, for some copies, one
library) made from your copy's own file with a patch the app carries, checked byte for byte
against the program the build was made from. That is why every supported copy works the same
way: an unpatched copy plays the original 1.00 build, and a patched copy (1.10/1.20, the Fan
Patch) plays the Fan Patch 1.42 build.

## What is in the download

- **The translated game:** `bw_native` (1.00) and `bw_native_142` (Fan Patch 1.42), the
  game's program translated to Apple silicon code, with the SwARc runtime libraries and the
  open-source libraries listed in `THIRD_PARTY_NOTICES.md`. This code is derived from the
  original game program.
- **Program patches** (`Contents/Resources/ProgramKit/*.bwpatch` for 1.00 and
  `Contents/Resources/ProgramKit-142/*.bwpatch` for Fan Patch 1.42): each is the difference
  between a program file as one copy of the game has it and the one the build runs. For
  `runblack.exe`: the one on the game's disc, in a copy updated to 1.20, and in the older Fan
  Patch. For `lhlogr.dll`: the European disc's (17 bytes of a build stamp) and, for Fan Patch
  1.42, the discs' (a copy updated to 1.20 has none in its game folder; the Fan Patch adds
  it). A patch is not the program; at set-up it is applied to the file from your own copy, and
  the result must match the build's byte for byte. The program files themselves, of either
  version, are not in the download; the others are taken from your copy as they are.
- **Control pictures** (`Contents/Resources/control-pictures`): three small sets of pictures for the
  game's Controls page and hints, for a mouse, a Magic Mouse and a trackpad. They were drawn for this
  port; none of them is the game's own artwork.
- **A manifest for each version:** the name, size and checksum of every file the app expects
  from your copy, used to check it. The manifests contain no game files.
- **Licence texts:** a `Licenses` folder with this project's licence, SwARc's, SoftFloat's
  and those of the libraries above, and a written offer of the source code of FFmpeg, the
  one library in the download under the LGPL.
- **None of the game's worlds, creatures, sounds, music, movies or text.** They are not in
  the download; they come only from your copy.

## Building from source

```
python3 native/app/build-app.py --release --out <folder>
```

This builds the apps from a `bw_native` build (the `bw-native` and `swarc` trees) and
bundles everything the first start needs, including the disc importer. Nothing that
identifies the building Mac (its folders, user name or disc copy) is baked into a
`--release` build. The build does bundle the program patches described above, made from
files the builder supplies from outside this repository (`BW_DISC_EXE` names the US disc's
`runblack.exe` the 1.00 patch starts from, each folder under `BW_PRESSINGS_DIR` another
disc's program files, and each folder under `BW_PRESSINGS_DIR_142` a form of a Fan Patch 1.42
program file: an installed 1.20 copy's, the older Fan Patch's, the discs' `LHLogR.dll`). A
`--release` build then checks that the finished app holds none of those files, no Windows
program and no run of 512 bytes taken from one (`native/app/no_program_files.py`). The FFmpeg
libraries in the download are an
LGPL-only build of FFmpeg 8.1.2 (`Licenses/SOURCE-OFFER.txt` gives its source and the
configure line); `--ffmpeg-dir <folder>` bundles the libraries of such a build instead of the
ones `bw_native` was linked against, and a `--release` build refuses an FFmpeg built under
the GPL. This repository currently contains the app and importer layer; the separate
`bw-native` and `swarc` source trees are also required for a full build and are not
included here yet. See `native/app/README.md` for the full picture: the launcher, the
settings app, the manifest the game is checked against, and the tests
(`native/app/tests/`).

## Status

- **1.00 build (an unpatched copy):** single-player is playable; Lands 1–5 run, and key
  moments are covered by turn-by-turn parity checks against the original game. 
  The game is checked by hand during development. A full start-to-finish campaign run is the
  current testing focus.
- **Fan Patch 1.42 build (patched copies):** set-up from 1.20 and Fan Patch 1.42 copies has
  been run, and both started and played the intro. Set-up in 0.5.0 left out two text files of
  the patch that the game needs to start, so it stopped before the main menu; 0.5.1 copies
  them. 0.5.2 also starts games whose settings switch on the patch's hidden creature dance
  extra. The turn-by-turn checks against the original agree on the opening of Land 1 and the
  Move lesson (3,100 turns); Lands 2–5 have not been checked that way on this build. 1.10 copies
  have not been tried.
- Creature Isle, the expansion, is not supported yet.
- Sound and the opening movies run. On the 1.00 build they have been checked by programs and
  by ear and eye; on the Fan Patch 1.42 build, by programs only. Networking (LAN
  multiplayer) does not work.
- The Settings app and the game's own Options screen change picture size and frame rate.
  The Options screen also has Sound, Master Volume, Screen and Resolution rows, on both
  builds and wherever the game app is put; the Settings app's window has no volume row.
  (In 0.3.0 the Fan Patch 1.42 build had none of these rows, and the 1.00 build had them
  only with the Settings app beside the game app.)
- The window's green button takes the game into macOS's own full screen and back, and the window can be
  resized by dragging its edges: the picture is fitted into whatever size the window then has, so a larger
  window shows the same picture bigger, not at a higher resolution. The game itself is told nothing, and the
  Options screen's own Screen row is separate: the green button does not change it. Tried in scripted runs of
  both builds that asked the window to go into full screen and out again (the call the button makes) and
  photographed it: the picture filled the full-screen window, the pointer lines of a run opened the Options
  screen's Controls page there, and the window came back at the size it had. The checks did not click the
  button with a real mouse, drag a window edge or use the menu bar's Toggle Full Screen.
- The Options screen's Controls page and the game's hints word keys and mouse buttons as a
  Mac does (Command, Option, Delete, Return; Click, Right-Click, Scroll Up), and draw the small
  pictures beside each control for the pointing device in use: the built-in trackpad, a
  Magic Mouse or a mouse. The Settings app's "Key and mouse names" and "Control pictures"
  choose these; the game's own words and pictures can be kept.
- In the Fan Patch 1.42 build the Controls page also has a **Control Pictures** row, under its list of
  actions, whose arrows step through Automatic, Original game, Mouse, Magic Mouse and Trackpad: the pictures
  change at once, with no restart, and the choice is kept for the next start; it is the same choice as the
  Settings app's "Control pictures". The 1.00 build's Controls page has no such row (the Settings app makes
  the choice for it). Shown in scripted runs of the Fan Patch 1.42 build with the game window hidden: the
  arrows stepped through all five choices (a walk of eight steps showed four different sets of pictures, and
  Automatic drew the trackpad's), Automatic drew the Magic Mouse's pictures when a Magic Mouse was listed, and
  a restart began on the choice that had been kept. The checks did not use the row with a real mouse, or with
  a real Magic Mouse or a second mouse.
- The main menu's Save / Load opens a page of its own, with Save, Load and Delete tabs and the
  game's save slots, so a game can be saved and loaded without going into the Temple. On the
  Save tab each saved game has a small Rename button, which puts the game's own text box over
  the slot's name (Enter keeps the new name, Escape leaves the old one); the Delete tab asks
  first and then moves the saved game into a Deleted Saves folder beside the saved games, so
  nothing is erased and a game can be put back by hand. Leaving the Temple (Escape, or the
  Save Game room's door) no longer closes the game, as it did with the earlier Save / Load
  and Inside Temple buttons. Shown in scripted runs on the 1.00 and the Fan Patch 1.42 builds
  (the Temple's Save Game room and its door on the 1.00 build only); not yet tried by hand.
- The Settings app has an **Updates** section: a button, **Check for Updates**, that looks at this
  project's releases page when you press it and, when a newer version is there, **Update to ...**
  downloads it, checks it (a signature made with a key built into the app, the zip's size and
  SHA-256, and the two apps inside it) and replaces the two apps, the old ones going to the Trash.
  Nothing is looked up or changed until you press a button, and the game folder, the settings and
  the saved games are never touched. On 25 November, on GitHub's own releases page, a scratch copy of the
  0.4.0 apps (changed to say 0.3.9) found 0.4.0, downloaded it and replaced itself with it. Before this
  release went up, the apps people had (0.4.0, unpacked from the published zip) updated themselves to this
  build from a stand-in releases page, and 270 checks on the packaged Settings app covered the refusals (a
  wrong signature, size or checksum; a version that is not newer; apps that are not the ones announced; the
  game being open) and an update that fails halfway. These checks ran the Settings app's command-line options,
  not the button in its window, which was not pressed with a real mouse.
- New in 0.6.0: a new game asks how you would like to begin. **Start from the beginning** leaves nothing
  out. **Skip the lessons** starts with the first Temple already built. With a Fan Patch 1.42 copy you can
  also go straight to choosing your Creature, skip the Creature's lessons too, or keep the Creature your
  profile already has. The **New games** line under the main menu keeps one answer so the game stops
  asking. Every choice has been played in scripted runs on the build or builds that offer it.
- New in 0.6.0: the app copies your profiles and saved games into a `Backups` folder before each start and
  keeps the five newest copies. `native/app/README.md` says how to go back to one.
- Tried on one Mac only (see Requirements).
- Known limits are listed in `native/app/README.md` and `native/NOT-ORIGINAL.md`.

## Legal note

Black & White is a trademark of its respective owners. This is an unofficial fan port,
not affiliated with or endorsed by those owners. This repository holds no game data,
artwork or game executable. The downloadable app does hold code translated from the game's
program and patches for its program files (see
[What is in the download](#what-is-in-the-download)), but none of the game's program files,
and the game's worlds, creatures, sounds, music, movies and text on your Mac come only from
your own copy of the game.

This is a non-commercial fan project. It is free to download, it does not accept
donations, sponsorship or payment of any kind, and nothing in it is for sale.

The MIT licence (see `LICENSE`) covers original code written for this project, and the
control pictures drawn for it, only. It does not cover the original game, the game's
program files, code derived from them,
SwARc or the other third-party components, which keep their own terms. Please read
`NOTICE.md` and `THIRD_PARTY_NOTICES.md`, and do not upload game files or other
copyrighted material to this project. This is a description of what the download
contains, not legal advice.

## Credits and thanks

- **Lionhead Studios** made Black & White. This port exists because the original game is
  worth keeping playable.
- **[SwARc](https://github.com/JTM-rootstorm/SwARc)** by JT — the static recompiler and
  runtime this port is built on. The translated game (`bw_native`) is its output, and the
  layers the game runs against are built on its runtime. Released under the MIT licence.
- **Handsome Matt** of [BWFiles](https://www.bwfiles.com) — made the unofficial **Fan Patch
  1.42** for Black & White, the fix that lets the game run on today's PCs (high
  resolutions, windowed mode, proper textures and landscapes, and more). This port's Fan
  Patch 1.42 build is translated from the patch's program, and it plays every patched copy
  of the game. Thank you, Matt.
- **[openblack](https://github.com/openblack/openblack)** — the open-source engine
  project whose years of work documenting the game's file formats (meshes, landscapes,
  animations, script bytecode) this project learned a great deal from.
- **[bw1-decomp](https://github.com/openblack/bw1-decomp)** — the matching
  decompilation of the original executables. Its recovered source was an essential
  reference for how the original game actually behaves.
- **The Black & White community** — the modders and archivists of
  [bwgame.net](https://www.bwgame.net) and Planet Black & White, including Daniels118's
  challenge-script tools and the decompiled challenge sources shared there, and the
  **[StrategyWiki](https://strategywiki.org/wiki/Black_%26_White)** guide contributors,
  whose controls guide served as a checklist for this port's input work.
- The open-source libraries bundled with the app are credited in `THIRD_PARTY_NOTICES.md`,
  which names the licence each one is under; their licence texts are in the download's
  `Licenses` folder.

Thank you all. Standing on this work is what made a port like this possible; any
mistakes in it are this project's own. (Acknowledgement is not a licence statement:
for what is actually bundled and under what terms, see `THIRD_PARTY_NOTICES.md`.)
