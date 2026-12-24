#!/bin/bash
# Exercise the front door (the app's first start) without the game: its own checks, its
# reading of a disc, and its refusal of things that are not the supported disc.
#
#   native/app/tests/frontdoor.sh                 self-test and refusal cases
#   BW_TEST_ISO=~/Downloads/BNW.iso native/app/tests/frontdoor.sh
#                                                 and a full import of that image into a
#                                                 scratch folder, checked with import-game.py
#   BW_TEST_FOLDER_142=<installed 1.42 folder>    and an import of that installed copy,
#                                                 which must come out as Fan Patch 1.42; and of
#                                                 copies of it with an unknown debug library (set up
#                                                 without that file) and without one of the text files
#                                                 the patch adds (refused)
#   BW_TEST_FOLDER_120=<installed 1.20 folder>    and two imports of that copy: as it is (it has no
#                                                 lhlogr.dll, so it must be refused with nothing set up)
#                                                 and with a copy of the disc's lhlogr.dll
#                                                 (BW_TEST_LHLOGR_100=<that file>) laid in it, which must
#                                                 come out as Fan Patch 1.42
#   BW_TEST_CI_DISC=<Creature Isle disc folder>   and, after the BW_TEST_ISO import,
#                                                 that the expansion is refused for now
#                                                 and the base game stays set up
#
# Everything happens in a scratch folder that is removed at the end. No game is started.
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/bw-frontdoor-test.XXXXXX")"
# The imported disc copy is read-only (as a disc is), so it is made writable before removal.
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bundle/Resources" "$WORK/support"
cp "$HERE/game-manifest.json" "$HERE/game-manifest-142.json" "$HERE/game-manifest-ci.json" \
  "$WORK/bundle/Resources/"

# The patches the app makes each version's program with, staged from this Mac's own build
# inputs when they are at hand (the program files are never files of the repository).
# Both kits are patches only, as in the app: the program files come from the copy imported.
# One patch per pressing and program file that is not already the build's. The 1.00 kit starts
# from the US disc's runblack.exe and the files of each folder under BW_PRESSINGS_DIR; the Fan
# Patch 1.42 kit from the files of each folder under BW_PRESSINGS_DIR_142.
KIT="$WORK/bundle/Resources/ProgramKit"
PROG="$HERE/../../bw1-decomp/orig/BW1W100"
GAME100="$HERE/../../native/run/game"
EXE100="$PROG/runblack.exe"
[ -f "$EXE100" ] || EXE100="$GAME100/runblack.exe"
DISC_EXE="${BW_DISC_EXE:-$HERE/../../bw-game/runblack.exe}"
PRESSINGS="${BW_PRESSINGS_DIR:-$HERE/pressings}"
patch_for() {  # <kit folder> <pressing's file> <the build's file> <leaf the manifest names>
  [ "$(shasum -a 256 "$2" | cut -d' ' -f1)" = "$(shasum -a 256 "$3" | cut -d' ' -f1)" ] && return 0
  local name
  name="$(python3 -I "$HERE/program_patch.py" name "$2")" || return 1
  python3 -I "$HERE/program_patch.py" make "$2" "$3" "$1/$4.${name#runblack.exe.}"
}
if [ -f "$EXE100" ] && [ -f "$DISC_EXE" ]; then
  mkdir -p "$KIT"
  patch_for "$KIT" "$DISC_EXE" "$EXE100" runblack.exe || exit 1
  for src in "$PRESSINGS"/*/*; do
    [ -f "$src" ] || continue
    case "$(basename "$src" | tr '[:upper:]' '[:lower:]')" in
      runblack.exe)       patch_for "$KIT" "$src" "$EXE100" runblack.exe ;;
      lhlogr.dll)         patch_for "$KIT" "$src" "$GAME100/LHLogR.dll" lhlogr.dll ;;
      lhaudiodllr.dll)    patch_for "$KIT" "$src" "$GAME100/LHaudiodllR.dll" LHaudiodllR.dll ;;
      lhmultiplayerr.dll) patch_for "$KIT" "$src" "$GAME100/LHMultiplayerR.dll" LHMultiplayerR.dll ;;
      scriptlibraryr.dll) patch_for "$KIT" "$src" "$GAME100/Plug Ins/ScriptLibraryR.dll" ScriptLibraryR.dll ;;
      *) echo "FAIL: $src is not a program file of the game"; exit 1 ;;
    esac || exit 1
  done
fi
KIT142="$WORK/bundle/Resources/ProgramKit-142"
PROG142="$HERE/../../toolkit-trial/bw-1.42"
PRESSINGS142="${BW_PRESSINGS_DIR_142:-$HERE/pressings-142}"
if [ -f "$PROG142/runblack.exe" ] && [ -d "$PRESSINGS142" ]; then
  mkdir -p "$KIT142"
  for src in "$PRESSINGS142"/*/*; do
    [ -f "$src" ] || continue
    case "$(basename "$src" | tr '[:upper:]' '[:lower:]')" in
      runblack.exe)       patch_for "$KIT142" "$src" "$PROG142/runblack.exe" runblack.exe ;;
      lhlogr.dll)         patch_for "$KIT142" "$src" "$PROG142/LHLogR.dll" LHLogR.dll ;;
      *) echo "FAIL: $src is not a program file the 1.42 kit makes a patch for"; exit 1 ;;
    esac || exit 1
  done
fi
KITCI="$WORK/bundle/Resources/ProgramKit-CI"
PROGCI="$HERE/../../bw1-decomp/orig/BW1WCI"
if [ -f "$PROGCI/CreatureIsle.exe" ]; then
  mkdir -p "$KITCI"
  cp "$PROGCI/CreatureIsle.exe" "$KITCI/CreatureIsle.exe"
  cp "$PROGCI/LHLogR.dll" "$PROGCI/LHaudiodllR.dll" "$PROGCI/LHMultiplayerR.dll" \
    "$PROGCI/ScriptLibraryR.dll" "$KITCI/"
fi

BIN="$WORK/BlackWhite"
echo "== building the front door =="
/usr/bin/swiftc -O -parse-as-library -target arm64-apple-macos13.0 \
  "$HERE/frontdoor/BlackWhiteFrontDoor.swift" -o "$BIN" || exit 1

export BW_APP_BUNDLE_ROOT="$WORK/bundle"
export BW_APP_SUPPORT_DIR="$WORK/support"
failures=0

echo "== --selftest =="
"$BIN" --selftest || failures=$((failures + 1))

echo "== --check-setup on an empty folder (must say no) =="
if "$BIN" --check-setup; then
  echo "FAIL: an empty folder counted as set up"
  failures=$((failures + 1))
fi

echo "== a file that is not a disc image (must be refused, nothing left) =="
echo "not a disc" > "$WORK/not-a-disc.iso"
if "$BIN" --import-iso "$WORK/not-a-disc.iso"; then
  echo "FAIL: a text file counted as a disc"
  failures=$((failures + 1))
fi
[ -e "$WORK/support/Game" ] && { echo "FAIL: a refused import left a game folder"; failures=$((failures + 1)); }

echo "== a folder that is not a disc (must be refused) =="
mkdir -p "$WORK/not-a-disc"
if "$BIN" --import-disc "$WORK/not-a-disc"; then
  echo "FAIL: an empty folder counted as a disc"
  failures=$((failures + 1))
fi

echo "== a folder that is not an installed game (must be refused) =="
if "$BIN" --import-folder "$WORK/not-a-disc"; then
  echo "FAIL: an empty folder counted as an installed game"
  failures=$((failures + 1))
fi
[ -e "$WORK/support/Game" ] && { echo "FAIL: a refused import left a game folder"; failures=$((failures + 1)); }

echo "== a folder that is not Creature Isle (must be refused) =="
if "$BIN" --import-ci-folder "$WORK/not-a-disc"; then
  echo "FAIL: an empty folder counted as Creature Isle"
  failures=$((failures + 1))
fi

if [ -n "${BW_TEST_FOLDER:-}" ]; then
  echo "== importing the installed 1.00 copy $BW_TEST_FOLDER (program made from its own files) =="
  "$BIN" --import-folder "$BW_TEST_FOLDER" | tail -2 || failures=$((failures + 1))
  "$BIN" --check-setup | tail -1 || failures=$((failures + 1))
  python3 "$HERE/import-game.py" --check "$WORK/support/Game" --quick || failures=$((failures + 1))
  [ "$(shasum -a 256 "$WORK/support/Game/runblack.exe" | cut -d' ' -f1)" = "86a30b08ab2ea8a240403d37f8f0303cf65aa5cde8e7f673049ab01654ccf755" ] ||
    { echo "FAIL: the program made from the installed copy is not the build's"; failures=$((failures + 1)); }
  rm -rf "$WORK/support/Game" "$WORK/support/Disc" "$WORK/support/Disc.volume" "$WORK/support/settings.conf"
fi

if [ -n "${BW_TEST_FOLDER_142:-}" ]; then
  echo "== importing the installed 1.42 copy $BW_TEST_FOLDER_142 =="
  "$BIN" --import-folder "$BW_TEST_FOLDER_142" | tail -2 || failures=$((failures + 1))
  "$BIN" --check-setup | grep -q "version:     Fan Patch 1.42" || { echo "FAIL: the 1.42 copy did not come out as Fan Patch 1.42"; failures=$((failures + 1)); }
  python3 "$HERE/import-game.py" --check "$WORK/support/Game" --version 142 --quick || failures=$((failures + 1))
  echo "== the 1.42 kit holds program patches only, and the folder's program files are the manifest's =="
  [ -d "$KIT142" ] && [ -z "$(ls "$KIT142" | grep -v '\.[0-9a-f]\{12\}\.bwpatch$')" ] ||
    { echo "FAIL: the 1.42 kit holds more than program patches (or is missing)"; failures=$((failures + 1)); }
  python3 "$HERE/import-game.py" --check "$WORK/support/Game" --version 142 | head -3 || failures=$((failures + 1))
  rm -rf "$WORK/support/Game" "$WORK/support/Disc" "$WORK/support/Disc.volume" "$WORK/support/settings.conf"
fi

if [ -n "${BW_TEST_FOLDER_142:-}" ]; then
  echo "== the same copy with a debug library the app does not know: set up without that file =="
  cp -cR "$BW_TEST_FOLDER_142" "$WORK/folder-142" 2> /dev/null || cp -R "$BW_TEST_FOLDER_142" "$WORK/folder-142"
  echo "another form" > "$WORK/folder-142/Plug Ins/ScriptLibraryD.dll"
  "$BIN" --import-folder "$WORK/folder-142" | tail -n 1
  "$BIN" --check-setup > /dev/null || { echo "FAIL: an unknown optional file stopped the set-up"; failures=$((failures + 1)); }
  [ -e "$WORK/support/Game/Plug Ins/ScriptLibraryD.dll" ] && { echo "FAIL: the unknown file went into the game folder"; failures=$((failures + 1)); }
  echo "== a set-up 1.42 folder that lacks a text file the patch adds: not set up =="
  rm "$WORK/support/Game/Scripts/InfoScriptPatch2.txt"
  "$BIN" --check-setup | grep "no Scripts/InfoScriptPatch2.txt" || { echo "FAIL: the missing file was not noticed"; failures=$((failures + 1)); }
  chmod -R u+w "$WORK/support"
  rm -rf "$WORK/support/Game" "$WORK/support/Disc" "$WORK/support/Disc.volume" "$WORK/support/settings.conf"
  echo "== a 1.42 copy without that file (must be refused, naming it) =="
  rm "$WORK/folder-142/Scripts/InfoScriptPatch2.txt"
  if "$BIN" --import-folder "$WORK/folder-142" > "$WORK/out-142.txt" 2>&1; then
    echo "FAIL: a 1.42 copy without InfoScriptPatch2.txt was set up"
    failures=$((failures + 1))
  fi
  grep "Scripts/InfoScriptPatch2.txt" "$WORK/out-142.txt" || { echo "FAIL: the refusal does not name the missing file"; failures=$((failures + 1)); }
  [ -e "$WORK/support/Game" ] && { echo "FAIL: a refused import left a game folder"; failures=$((failures + 1)); }
  rm -rf "$WORK/folder-142"
fi

if [ -n "${BW_TEST_FOLDER_120:-}" ]; then
  if [ -f "$BW_TEST_FOLDER_120/LHLogR.dll" ]; then
    echo "== the 1.20 copy $BW_TEST_FOLDER_120 has its own lhlogr.dll: the refusal case is skipped =="
  else
    echo "== the installed 1.20 copy $BW_TEST_FOLDER_120 as it is: no lhlogr.dll, so it must be refused =="
    if "$BIN" --import-folder "$BW_TEST_FOLDER_120" > "$WORK/out-120.txt" 2>&1; then
      echo "FAIL: a 1.20 copy without lhlogr.dll was set up"
      failures=$((failures + 1))
    fi
    grep -q "Fan Patch" "$WORK/out-120.txt" || { echo "FAIL: the refusal does not say how to go on"; failures=$((failures + 1)); }
    tail -n 1 "$WORK/out-120.txt" | cut -c1-220
    [ -e "$WORK/support/Game" ] && { echo "FAIL: a refused import left a game folder"; failures=$((failures + 1)); }
  fi
  if [ -n "${BW_TEST_LHLOGR_100:-}" ]; then
    echo "== the same copy with the disc's lhlogr.dll laid in it: Fan Patch 1.42, program made by patch =="
    cp -cR "$BW_TEST_FOLDER_120" "$WORK/folder-120" 2> /dev/null || cp -R "$BW_TEST_FOLDER_120" "$WORK/folder-120"
    cp "$BW_TEST_LHLOGR_100" "$WORK/folder-120/LHLogR.dll"
    "$BIN" --import-folder "$WORK/folder-120" | tail -n 2 || failures=$((failures + 1))
    "$BIN" --check-setup | grep -q "version:     Fan Patch 1.42" || { echo "FAIL: the 1.20 copy did not come out as Fan Patch 1.42"; failures=$((failures + 1)); }
    python3 "$HERE/import-game.py" --check "$WORK/support/Game" --version 142 --quick || failures=$((failures + 1))
    python3 "$HERE/import-game.py" --check "$WORK/support/Game" --version 142 | head -3 || failures=$((failures + 1))
    rm -rf "$WORK/folder-120" "$WORK/support/Game" "$WORK/support/Disc" "$WORK/support/Disc.volume" "$WORK/support/settings.conf"
  else
    echo "== no BW_TEST_LHLOGR_100 given: the 1.20 copy with a disc's lhlogr.dll was not run =="
  fi
fi

if [ -n "${BW_TEST_ISO:-}" ]; then
  echo "== importing $BW_TEST_ISO =="
  "$BIN" --import-iso "$BW_TEST_ISO" | tail -2 || failures=$((failures + 1))
  "$BIN" --check-setup | tail -1 || failures=$((failures + 1))
  echo "== the imported folder against the manifest =="
  python3 "$HERE/import-game.py" --check "$WORK/support/Game" --quick || failures=$((failures + 1))
  echo "== the program made from the disc: byte for byte the build's, with no program file in the kit =="
  python3 "$HERE/import-game.py" --check "$WORK/support/Game" | head -3 || failures=$((failures + 1))
  [ -z "$(ls "$KIT" | grep -v '\.[0-9a-f]\{12\}\.bwpatch$')" ] ||
    { echo "FAIL: the 1.00 kit holds more than program patches"; failures=$((failures + 1)); }
  if [ -n "${BW_TEST_CI_DISC:-}" ]; then
    echo "== Creature Isle from $BW_TEST_CI_DISC (refused for now; the base game must stay) =="
    if "$BIN" --import-disc "$BW_TEST_CI_DISC" > /dev/null; then
      echo "FAIL: Creature Isle was accepted"
      failures=$((failures + 1))
    fi
    if "$BIN" --check-setup | grep -q "version:     Creature Isle"; then
      echo "FAIL: the set-up became Creature Isle"
      failures=$((failures + 1))
    fi
    python3 "$HERE/import-game.py" --check "$WORK/support/Game" --quick || failures=$((failures + 1))
  fi
else
  echo "== no BW_TEST_ISO given: the full import was not run =="
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "all front-door checks passed"
