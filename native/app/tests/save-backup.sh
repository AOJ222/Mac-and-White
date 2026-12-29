#!/bin/bash
# The launcher's copy of the profiles and saved games before each start (backup_saves), through
# the real launcher with a stand-in program in place of the game:
#
#   native/app/tests/save-backup.sh
#
# Everything happens in scratch folders whose names have a space and an ampersand, as the real
# one does; they are removed at the end. The player's saves, settings and logs are not touched
# and no game is started. One check mounts a small HFS+ disk image, where clones are not
# possible (cp -c then makes an ordinary copy), so that case runs as well; it is skipped if the
# image cannot be mounted.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
LAUNCHER="$HERE/../launcher.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/bw-save-backup.XXXXXX")"
IMAGE_MOUNT=""
cleanup() {
  [ -n "$IMAGE_MOUNT" ] && /usr/bin/hdiutil detach "$IMAGE_MOUNT" -force >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT

failures=0
ok() { printf 'ok    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; failures=$((failures + 1)); }
check() { # check DESCRIPTION EXPECTED ACTUAL
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1"; printf '        wanted: %s\n        got:    %s\n' "$2" "$3"; fi
}

# A world the launcher can start in: a support folder named "Black & White", a bundle whose
# program is a stand-in for the game, a game folder with the files the launcher looks for and a
# program whose checksum is pinned in the settings.
make_world() { # make_world ROOT
  ROOT="$1"
  SUPPORT="$ROOT/Black & White"
  LOGS="$ROOT/logs"
  BUNDLE="$ROOT/Black & White.app"
  local game="$ROOT/Game" disc="$ROOT/Disc"
  mkdir -p "$SUPPORT" "$LOGS" "$BUNDLE/Contents/Resources" "$BUNDLE/Contents/MacOS" \
    "$game/Plug Ins" "$disc"
  touch "$BUNDLE/Contents/Resources/defaults.conf" "$disc.volume" "$game/lhlogr.dll" \
    "$game/LHaudiodllR.dll" "$game/LHMultiplayerR.dll" "$game/Plug Ins/ScriptLibraryR.dll"
  echo "a stand-in program" >"$game/runblack.exe"
  cat >"$SUPPORT/settings.conf" <<TEXT
SCREEN_MODE=window
RESOLUTION=1280x800
GAME_DIR=$game
DISC_DIR=$disc
EXE=$game/runblack.exe
EXE_SHA256=$(/usr/bin/shasum -a 256 "$game/runblack.exe" | cut -d' ' -f1)
TEXT
  # The stand-in game: says it started and what Backups held by then.
  cat >"$BUNDLE/Contents/MacOS/bw_native" <<'STAND_IN'
#!/bin/bash
{
  echo started
  ls -1 "$SB_SUPPORT/Backups" 2>/dev/null | sed 's/^/backups-at-start: /'
} >"$SB_OUT"
STAND_IN
  chmod +x "$BUNDLE/Contents/MacOS/bw_native"
  PROFILES="$SUPPORT/data/bw/install/Profiles"
}

# Profiles as the game leaves them: one profile with a creature, saved games and a file whose name
# has spaces and an ampersand. REVISION goes into the files, so a backup says when it was made.
write_profiles() { # write_profiles REVISION
  local p="$PROFILES/_A_l_e_x"
  mkdir -p "$p/Saved Games/20/1" "$p/Current"
  echo "creature revision $1" >"$p/creature.lhp"
  echo "save revision $1" >"$p/Saved Games/20/1/20.sav"
  echo "picture $1" >"$p/Saved Games/Black & White 2.sav"
  echo "current $1" >"$p/Current/screenshots_lores_0_map_0.raw"
}

# Start the real launcher; the stand-in game ends at once. Extra arguments are environment
# settings for this start. Sets STATUS, and LOG to this start's log.
start_game() { # start_game [NAME=VALUE ...]
  rm -f "$ROOT/stand-in.txt" "$LOGS"/native-*.log
  env BW_APP_NO_DIALOG=1 BW_APP_SUPPORT_DIR="$SUPPORT" BW_APP_LOGS_DIR="$LOGS" \
    BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" BW_APP_DISPLAY_DENSITY=1 \
    SB_SUPPORT="$SUPPORT" SB_OUT="$ROOT/stand-in.txt" "$@" bash "$LAUNCHER" >"$ROOT/launcher-out.txt" 2>&1
  STATUS=$?
  LOG="$(ls -1t "$LOGS"/native-*.log 2>/dev/null | head -n 1)"
}

started() { grep -q '^started' "$ROOT/stand-in.txt" 2>/dev/null && echo yes || echo no; }
log_has() { [ -n "${LOG:-}" ] && grep -q "$1" "$LOG" 2>/dev/null && echo yes || echo no; }
backups() { ls -1d "$SUPPORT"/Backups/Profiles-[0-9]*[0-9] 2>/dev/null; }
count() { backups | wc -l | tr -d ' '; }
newest() { backups | sort | tail -n 1; }
revision_of() { sed 's/creature revision //' "$1/_A_l_e_x/creature.lhp" 2>/dev/null; }
revisions() { backups | sort | while IFS= read -r b; do revision_of "$b"; done | tr '\n' ' ' | sed 's/ $//'; }

make_world "$WORK/one"

echo "== a start with no saves yet =="
start_game
check "the game starts" "0 yes" "$STATUS $(started)"
check "no backup folder is made" "no" "$([ -e "$SUPPORT/Backups" ] && echo yes || echo no)"
check "nothing is said about backups" "no" "$(log_has 'save backup')"

echo
echo "== the first start with saves =="
write_profiles 1
start_game
check "the game starts" "0 yes" "$STATUS $(started)"
check "one backup is made" "1" "$(count)"
check "it is identical to the profiles" "" "$(/usr/bin/diff -rq "$PROFILES" "$(newest)" 2>&1)"
check "it was made before the game started (the stand-in saw it)" "1" \
  "$(grep -c '^backups-at-start: Profiles-' "$ROOT/stand-in.txt")"
check "the log says so" "yes" "$(log_has '^save backup: Profiles-')"

echo
echo "== a start where nothing has changed =="
start_game
check "the game starts" "0 yes" "$STATUS $(started)"
check "no second backup" "1" "$(count)"
check "nothing is said" "no" "$(log_has 'save backup')"

echo
echo "== a start after a change keeps the older copy as it was =="
write_profiles 2
start_game
check "two backups" "2" "$(count)"
check "the older one still has the earlier revision, the newer the later" "1 2" "$(revisions)"

echo
echo "== only the newest few are kept (BW_SAVE_BACKUPS=3) =="
for r in 3 4 5 6; do
  write_profiles "$r"
  start_game BW_SAVE_BACKUPS=3
done
check "three remain" "3" "$(count)"
check "they are the three newest, in order" "4 5 6" "$(revisions)"
check "none is inside another (two starts in a second do not nest)" "0" \
  "$(find "$SUPPORT/Backups" -mindepth 2 -maxdepth 2 -name 'Profiles-*' | wc -l | tr -d ' ')"

echo
echo "== BW_SAVE_BACKUPS=0 and a value that is not a number =="
write_profiles 7
start_game BW_SAVE_BACKUPS=0
check "0: the game starts" "0 yes" "$STATUS $(started)"
check "0: no backup is made" "4 5 6" "$(revisions)"
check "0: nothing is said" "no" "$(log_has 'save backup')"
start_game BW_SAVE_BACKUPS=abc
check "text: the game starts" "0 yes" "$STATUS $(started)"
check "text: no backup is made" "4 5 6" "$(revisions)"
check "text: the log says why" "yes" "$(log_has 'BW_SAVE_BACKUPS=abc is not a number')"

echo
echo "== a dry run makes no copy =="
before="$(count)"
write_profiles 8
env BW_APP_NO_DIALOG=1 BW_APP_DRYRUN=1 BW_APP_SUPPORT_DIR="$SUPPORT" BW_APP_LOGS_DIR="$LOGS" \
  BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" BW_APP_DISPLAY_DENSITY=1 bash "$LAUNCHER" >/dev/null 2>&1
check "the number of backups is unchanged" "$before" "$(count)"

echo
echo "== leftovers of an interrupted copy, and things that are not backups =="
mkdir -p "$SUPPORT/Backups/Profiles-20200101-000000.partial/junk" "$SUPPORT/Backups/Profiles-notes"
echo "mine" >"$SUPPORT/Backups/readme.txt"
start_game
check "the game starts" "0 yes" "$STATUS $(started)"
check "the unfinished copy is removed" "no" \
  "$([ -e "$SUPPORT/Backups/Profiles-20200101-000000.partial" ] && echo yes || echo no)"
check "a folder and a file of the player's are left alone" "yes yes" \
  "$([ -d "$SUPPORT/Backups/Profiles-notes" ] && echo yes || echo no) $([ -f "$SUPPORT/Backups/readme.txt" ] && echo yes || echo no)"
check "the new backup is the latest saves" "4 5 6 8" "$(revisions)"

echo
echo "== a backup folder that cannot be made does not stop the game =="
make_world "$WORK/two"
write_profiles 1
echo "a file where the folder should be" >"$SUPPORT/Backups"
start_game
check "the game starts" "0 yes" "$STATUS $(started)"
check "the log says why" "yes" "$(log_has 'save backup: cannot make')"

echo
echo "== a file that cannot be read does not stop the game either =="
make_world "$WORK/three"
write_profiles 1
chmod 000 "$PROFILES/_A_l_e_x/creature.lhp"
start_game
chmod 600 "$PROFILES/_A_l_e_x/creature.lhp"
check "the game starts" "0 yes" "$STATUS $(started)"
check "the log says the copy failed" "yes" "$(log_has 'save backup: could not copy')"
check "no unfinished copy or backup is left" "0" \
  "$(ls -1d "$SUPPORT"/Backups/Profiles-* 2>/dev/null | wc -l | tr -d ' ')"

echo
echo "== a volume where clones are not possible (HFS+ image) =="
IMG="$WORK/hfs.dmg"
MNT="$WORK/hfs-mount"
mkdir -p "$MNT"
if /usr/bin/hdiutil create -quiet -size 24m -fs HFS+ -volname bwbackuptest "$IMG" >/dev/null 2>&1 &&
  /usr/bin/hdiutil attach -quiet -nobrowse -mountpoint "$MNT" "$IMG" >/dev/null 2>&1; then
  IMAGE_MOUNT="$MNT"
  make_world "$MNT/world"
  write_profiles 1
  start_game
  check "the game starts" "0 yes" "$STATUS $(started)"
  check "a backup is made" "1" "$(count)"
  check "it is identical to the profiles" "" "$(/usr/bin/diff -rq "$PROFILES" "$(newest)" 2>&1)"
  check "no unfinished copy is left" "no" \
    "$([ -n "$(ls -d "$SUPPORT"/Backups/*.partial 2>/dev/null)" ] && echo yes || echo no)"
else
  printf 'skip  the disk image could not be made or mounted, so a volume without clones was not tried\n'
fi

echo
if [ "$failures" -ne 0 ]; then
  printf '%d check(s) failed\n' "$failures"
  exit 1
fi
echo "all save-backup checks passed"
