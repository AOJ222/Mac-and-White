#!/bin/bash
# Check the "Black & White Settings" app against the launcher, without the game and without a window:
# the app's own checks, then files the app writes read back by launcher.sh as the app meant, and
# a file from an earlier build kept working (and keeping its other keys) through a save.
# Everything happens in a scratch folder; the player's settings and logs are not touched.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
LAUNCHER="$HERE/../launcher.sh"
SOURCE="$HERE/../settings/BlackWhiteSettings.swift"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/bw-settings-app.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

SUPPORT="$WORK/support"
LOGS="$WORK/logs"
BUNDLE="$WORK/fake-bundle"
mkdir -p "$SUPPORT" "$LOGS" "$BUNDLE/Contents/Resources"
touch "$BUNDLE/Contents/Resources/defaults.conf"

failures=0
ok() { printf 'ok    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; failures=$((failures + 1)); }
check() { # check DESCRIPTION EXPECTED ACTUAL
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1"; printf '        wanted: %s\n        got:    %s\n' "$2" "$3"; fi
}

if [ -n "${BW_SETTINGS_BIN:-}" ]; then
  APP="$BW_SETTINGS_BIN"
else
  APP="$WORK/BlackWhiteSettings"
  printf 'compiling %s ...\n' "$SOURCE"
  swiftc -O -parse-as-library -target arm64-apple-macos13.0 "$SOURCE" -o "$APP" || { echo "compile failed"; exit 1; }
fi

export BW_APP_SUPPORT_DIR="$SUPPORT"
export BW_APP_LOGS_DIR="$LOGS"
# The launcher works out the automatic sharpness from the display's density; the checks below are
# made as on a plain display (1) unless one says Retina (2).
export BW_APP_DISPLAY_DENSITY=1

echo
echo "== the app's own checks =="
"$APP" --selftest >"$WORK/selftest.txt" 2>&1
selftest_status=$?
tail -n 3 "$WORK/selftest.txt"
check "the app's own checks pass" 0 "$selftest_status"

# What the launcher works out from the file as it stands: RESOLUTION, scale, picture.
launcher_says() {
  BW_APP_NO_DIALOG=1 BW_APP_PRINT_SETTINGS=1 BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" "$@" bash "$LAUNCHER" 2>&1 |
    awk -F= '{ v[$1] = $2 } END { printf "%s scale=%s picture=%s", v["RESOLUTION"], v["BW_RENDER_SCALE"], v["PICTURE"] }'
}
launcher_says_with() { # launcher_says_with DISPLAY_POINTS
  BW_APP_NO_DIALOG=1 BW_APP_PRINT_SETTINGS=1 BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" BW_APP_DISPLAY_POINTS="$1" \
    bash "$LAUNCHER" 2>&1 |
    awk -F= '{ v[$1] = $2 } END { printf "%s scale=%s picture=%s", v["RESOLUTION"], v["BW_RENDER_SCALE"], v["PICTURE"] }'
}

echo
echo "== a file from an earlier build, saved by the app =="
cat >"$SUPPORT/settings.conf" <<'TEXT'
# an earlier build's file
SCREEN_MODE=desktop
RESOLUTION=1280x800
PICTURE=4k
GAME_DIR=/somewhere/Game
DISC_DIR=/somewhere/Disc
POINTER=virtual
QUIT_GRACE_MS=5000
AUDIO=device
TEXT
before="$(launcher_says)"
check "the launcher reads the earlier file as 4k at a scale of 2" "1920x1080 scale=2 picture=4k" "$before"
"$APP" --print >"$WORK/print.txt" 2>&1
check "the app reads the same picture" "1920x1080 sharpness=2" \
  "$(awk -F= '$1 == "resolution" { r = $2 } $1 == "sharpness" { s = $2 } END { print r " sharpness=" s }' "$WORK/print.txt")"
"$APP" --set fps=30 >/dev/null 2>&1
after="$(launcher_says)"
check "after a save the launcher works out the same picture size and scale" \
  "1920x1080 scale=2 picture=classic" "$after"
conf_value() { awk -F= -v k="$1" '$1 == k { v = $2 } END { print v }' "$SUPPORT/settings.conf"; }
check "the screen mode is kept" "desktop" "$(conf_value SCREEN_MODE)"
check "the frame cap is the new one" "30" "$(conf_value FPS_CAP)"
check "GAME_DIR is kept" "/somewhere/Game" "$(conf_value GAME_DIR)"
check "DISC_DIR is kept" "/somewhere/Disc" "$(conf_value DISC_DIR)"
check "POINTER is kept" "virtual" "$(conf_value POINTER)"
check "QUIT_GRACE_MS is kept" "5000" "$(conf_value QUIT_GRACE_MS)"
if [ -f "$SUPPORT/settings.conf.previous" ] && grep -q '^PICTURE=4k' "$SUPPORT/settings.conf.previous"; then
  ok "the file as it was is kept as settings.conf.previous"
else
  bad "the file as it was is kept as settings.conf.previous"
fi

echo
echo "== choices the app writes, read by the launcher =="
rm -f "$SUPPORT/settings.conf" "$SUPPORT/settings.conf.previous"
"$APP" --set >/dev/null 2>&1
check "no choices written: the standard picture, Automatic, on a plain display" "1280x800 scale= picture=classic" "$(launcher_says)"
check "the same file on a Retina display: Automatic is 2" "1280x800 scale=2 picture=classic" \
  "$(BW_APP_DISPLAY_DENSITY=2 launcher_says)"

"$APP" --set resolution=1920x1080 sharpness=auto >/dev/null 2>&1
check "1920x1080 at Automatic on a Retina display is drawn at a scale of 2 (4K)" "1920x1080 scale=2 picture=classic" \
  "$(BW_APP_DISPLAY_DENSITY=2 launcher_says)"
check "... and at a scale of 1 on a plain display" "1920x1080 scale= picture=classic" "$(launcher_says)"

"$APP" --set resolution=1920x1200 sharpness=2 >/dev/null 2>&1
check "1920x1200, sharpness 2" "1920x1200 scale=2 picture=classic" "$(launcher_says)"

"$APP" --set resolution=1280x720 sharpness=1 >/dev/null 2>&1
check "1280x720, sharpness 1 (written as 1, so Retina does not make it Automatic)" "1280x720 scale=1 picture=classic" \
  "$(BW_APP_DISPLAY_DENSITY=2 launcher_says)"

"$APP" --set resolution=native sharpness=2 >/dev/null 2>&1
check "this Mac's display, sharpness 2 (a 1728x1117 display)" \
  "1728x1116 scale=2 picture=native" "$(launcher_says_with 1728x1117)"

"$APP" --set resolution=native sharpness=1 >/dev/null 2>&1
check "this Mac's display, sharpness 1 (the scale 1 is kept, not turned into 2)" \
  "1728x1116 scale=1 picture=native" "$(launcher_says_with 1728x1117)"

"$APP" --set resolution=1680x1050 sharpness=1.5 >/dev/null 2>&1
check "1680x1050, sharpness 1.5" "1680x1050 scale=1.5 picture=classic" "$(launcher_says)"

echo
echo "== the whole launcher, up to the point of starting the game =="
# A stand-in install: the files the launcher looks for, a disc copy with its .volume file, and an
# "exe" whose checksum is the one the settings give.
GAME="$WORK/Game"
DISC="$WORK/Disc"
mkdir -p "$GAME/Plug Ins" "$DISC"
touch "$GAME/lhlogr.dll" "$GAME/LHaudiodllR.dll" "$GAME/LHMultiplayerR.dll" "$GAME/Plug Ins/ScriptLibraryR.dll"
touch "$DISC.volume"
echo "stand-in program" >"$GAME/runblack.exe"
sum="$(shasum -a 256 "$GAME/runblack.exe" | cut -d' ' -f1)"
cat >"$SUPPORT/settings.conf" <<TEXT
GAME_DIR=$GAME
DISC_DIR=$DISC
EXE_SHA256=$sum
TEXT
"$APP" --set screen=desktop resolution=1920x1200 sharpness=2 fps=0 sound=off >/dev/null 2>&1
rm -rf "$SUPPORT/data"
dry="$(BW_SETTINGS_BIN="$APP" BW_APP_NO_DIALOG=1 BW_APP_DRYRUN=1 BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" bash "$LAUNCHER" 2>&1)"
env_line="$(printf '%s\n' "$dry" | awk '/^environment:/')"
case "$env_line" in
  *BW_FULLSCREEN=desktop*) ok "screen mode reaches the game" ;;
  *) bad "screen mode reaches the game"; printf '        %s\n' "$env_line" ;;
esac
case "$env_line" in
  *BW_AUDIO=off*) ok "sound off reaches the game" ;;
  *) bad "sound off reaches the game"; printf '        %s\n' "$env_line" ;;
esac
case "$env_line" in
  *"BW_FPS_CAP=0"*) ok "no frame limit reaches the game" ;;
  *) bad "no frame limit reaches the game"; printf '        %s\n' "$env_line" ;;
esac
case "$env_line" in
  *"BW_RENDER_SCALE=2"*) ok "sharpness reaches the game" ;;
  *) bad "sharpness reaches the game"; printf '        %s\n' "$env_line" ;;
esac
registry="$SUPPORT/data/bw/registry.txt"
check "the game's registry has the picture width (1920 = 0x780)" "80070000" \
  "$(awk -F'\t' '$1 == "screenw" { print $3; exit }' "$registry")"
check "the game's registry has the picture height (1200 = 0x4b0)" "b0040000" \
  "$(awk -F'\t' '$1 == "screenh" { print $3; exit }' "$registry")"

echo
echo "== the Mac's words for keys and the mouse =="
# CONTROL_WORDS decides whether the launcher asks the game for the Mac's key names and mouse words (the
# game reads BW_KEY_NAMES and BW_MOUSE_WORDS; a run that sets neither is the original's). Automatic is
# the Mac's on a Mac and the original's anywhere else: `uname -s` says which, and BW_APP_PLATFORM stands
# in for it here so the checks do not depend on the machine they run on.
words_run() { # words_run [VAR=value ...]: the launcher's dry run, all output
  env "$@" BW_SETTINGS_BIN="$APP" BW_APP_NO_DIALOG=1 BW_APP_DRYRUN=1 BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" bash "$LAUNCHER" 2>&1
}
words_given() { # words_given [VAR=value ...]: the two switches as they reach the game (what the dry run lists)
  words_run "$@" | awk '/^environment:/ {
    k = ""; m = ""
    for (i = 1; i <= NF; i++) { if ($i ~ /^BW_KEY_NAMES=/) k = $i; if ($i ~ /^BW_MOUSE_WORDS=/) m = $i }
    printf "%s%s%s", k, (k != "" && m != "" ? " " : ""), m }'
}
words_logged() { # words_logged [VAR=value ...]: "control words" and what the launcher wrote of it in its log
  local log
  log="$(words_run "$@" | awk '/^log:/ { sub(/^log: +/, ""); print }')"
  sed -n 's/.*\(control words [a-z]*\).*/\1/p' "$log" 2>/dev/null
}
MAC_BOTH="BW_KEY_NAMES=mac BW_MOUSE_WORDS=mac"
check "the file the app writes says CONTROL_WORDS=auto unless told otherwise" "auto" "$(conf_value CONTROL_WORDS)"
check "Automatic on a Mac asks the game for the Mac's key names and mouse words" "$MAC_BOTH" "$(words_given BW_APP_PLATFORM=Darwin)"
check "Automatic on this machine, whatever it is, is the same as asking uname" \
  "$([ "$(uname -s)" = Darwin ] && echo "$MAC_BOTH")" "$(words_given)"
check "Automatic anywhere but a Mac asks for nothing: the original's words" "" "$(words_given BW_APP_PLATFORM=Linux)"
check "the log says which words were chosen" "control words mac" "$(words_logged BW_APP_PLATFORM=Darwin)"
"$APP" --set words=windows >/dev/null 2>&1
check "the app writes words=windows as CONTROL_WORDS=windows, and the app reads it back" "windows windows" \
  "$(conf_value CONTROL_WORDS) $("$APP" --print 2>/dev/null | awk -F= '$1 == "words" { print $2 }')"
check "windows on a Mac asks for nothing: the original's words stay available" "" "$(words_given BW_APP_PLATFORM=Darwin)"
"$APP" --set words=mac >/dev/null 2>&1
check "mac asks for the Mac's words on a Mac" "$MAC_BOTH" "$(words_given BW_APP_PLATFORM=Darwin)"
check "mac asks for them on any device" "$MAC_BOTH" "$(words_given BW_APP_PLATFORM=Linux)"
check "the log says so" "control words mac" "$(words_logged BW_APP_PLATFORM=Linux)"
"$APP" --set words=windows >/dev/null 2>&1
check "values left in the environment by an earlier game are not kept: windows still asks for nothing" "" \
  "$(words_given BW_KEY_NAMES=mac BW_MOUSE_WORDS=mac BW_APP_PLATFORM=Darwin)"
check "the log says the original's words" "control words windows" \
  "$(words_logged BW_KEY_NAMES=mac BW_MOUSE_WORDS=mac BW_APP_PLATFORM=Darwin)"
"$APP" --set words=nonsense >/dev/null 2>&1
check "the app refuses a words value that is not auto, mac or windows" "windows" "$(conf_value CONTROL_WORDS)"
"$APP" --set words=AUTO >/dev/null 2>&1
check "the app takes the value in any case and writes it as auto" "auto" "$(conf_value CONTROL_WORDS)"
check "other keys were kept through these saves" "$GAME $DISC" "$(conf_value GAME_DIR) $(conf_value DISC_DIR)"
sed -i '' 's/^CONTROL_WORDS=.*/CONTROL_WORDS=MAC/' "$SUPPORT/settings.conf"
check "a hand-edited CONTROL_WORDS=MAC is read by the launcher as mac" "$MAC_BOTH" "$(words_given BW_APP_PLATFORM=Linux)"
check "and by the app" "mac" "$("$APP" --print 2>/dev/null | awk -F= '$1 == "words" { print $2 }')"
sed -i '' 's/^CONTROL_WORDS=.*/CONTROL_WORDS=bogus/' "$SUPPORT/settings.conf"
check "a value that makes no sense is said, and read as Automatic" "yes $MAC_BOTH" \
  "$(words_run BW_APP_PLATFORM=Darwin | grep -q 'unknown CONTROL_WORDS "bogus"' && echo yes) $(words_given BW_APP_PLATFORM=Darwin)"
check "and Automatic elsewhere is the original's" "" "$(words_given BW_APP_PLATFORM=Linux)"
check "the app reads it as Automatic too" "auto" "$("$APP" --print 2>/dev/null | awk -F= '$1 == "words" { print $2 }')"
sed -i '' '/^CONTROL_WORDS=/d' "$SUPPORT/settings.conf"
check "a file with no CONTROL_WORDS (an earlier build's) is Automatic" "$MAC_BOTH" "$(words_given BW_APP_PLATFORM=Darwin)"
"$APP" --set words=auto >/dev/null 2>&1
check "the PICTURE settings output is not changed by this key (three lines)" "3" \
  "$(BW_APP_NO_DIALOG=1 BW_APP_PRINT_SETTINGS=1 BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" bash "$LAUNCHER" 2>&1 | wc -l | tr -d ' ')"

echo
echo "== what a new game does =="
new_game_given() { words_run "$@" | awk '/^environment:/ { for (i = 1; i <= NF; i++) if ($i ~ /^BW_NEW_GAME=/) print $i }'; }
check "the game asks unless told otherwise" "ask BW_NEW_GAME=ask" "$(conf_value NEW_GAME) $(new_game_given)"
"$APP" --set newgame=lessons >/dev/null 2>&1
check "newgame=lessons is written, read back and given to the game" "lessons lessons BW_NEW_GAME=lessons" \
  "$(conf_value NEW_GAME) $("$APP" --print 2>/dev/null | awk -F= '$1 == "newgame" { print $2 }') $(new_game_given)"
check "a value left in the environment by an earlier game is not kept" "BW_NEW_GAME=lessons" "$(new_game_given BW_NEW_GAME=keep)"
"$APP" --set newgame=nonsense >/dev/null 2>&1
check "the app refuses a value that is not one of the answers" "lessons" "$(conf_value NEW_GAME)"
sed -i '' 's/^NEW_GAME=.*/NEW_GAME=bogus/' "$SUPPORT/settings.conf"
check "a value that makes no sense is said, and the game asks" "yes BW_NEW_GAME=ask" \
  "$(words_run | grep -q 'unknown NEW_GAME "bogus"' && echo yes) $(new_game_given)"
sed -i '' '/^NEW_GAME=/d' "$SUPPORT/settings.conf"
check "a file with no NEW_GAME (an earlier build's) asks" "BW_NEW_GAME=ask" "$(new_game_given)"

echo
echo "== the control pictures =="
# CONTROL_PICTURES decides which set of the small pictures beside the game's controls the game is given
# (BW_CONTROL_PICTURES; the original's are what a run that names none keeps, so the original is always
# named, to take an earlier copy out of the game's overlay). Automatic is worked out at each start from
# the pointing devices macOS lists: BW_APP_IOREG_FILE stands in for that listing here (a saved one from a
# MacBook, and devices added to it in the form `ioreg -r -c IOHIDDevice -l` prints them), BW_APP_PLATFORM
# for `uname -s`, and BW_APP_MOUSE_BUTTON_MODE for the Magic Mouse's setting in System Settings.
PICTURES_DIR="$BUNDLE/Contents/Resources/control-pictures"
mkdir -p "$PICTURES_DIR/mouse" "$PICTURES_DIR/magic-mouse" "$PICTURES_DIR/trackpad"
MACBOOK="$HERE/fixtures/ioreg-macbook-builtin.txt"

hid() { # hid PRODUCT USAGE_PAGE USAGE BUILT_IN(Yes, No or empty) TRANSPORT: one device, as ioreg lists it
  printf '+-o AppleHIDTransportHIDDevice  <class AppleHIDTransportHIDDevice, id 0x10009a001, registered, matched, active, busy 0 (3 ms), retain 8>\n'
  printf '  | {\n  |   "PrimaryUsagePage" = %s\n  |   "Product" = "%s"\n  |   "Transport" = "%s"\n' "$2" "$1" "$5"
  [ -n "$4" ] && printf '  |   "Built-In" = %s\n' "$4"
  printf '  |   "PrimaryUsage" = %s\n  | }\n  | \n' "$3"
  printf '  +-o IOHIDInterface  <class IOHIDInterface, id 0x10009a002, registered, matched, active, busy 0 (2 ms), retain 6>\n'
  printf '    | {\n    |   "Product" = "%s"\n    |   "PrimaryUsagePage" = %s\n    |   "PrimaryUsage" = %s\n    | }\n    | \n' "$1" "$2" "$3"
}
listing() { # listing NAME [DEVICE...]: the MacBook's own devices and the others, in a file; its path
  local f="$WORK/ioreg-$1.txt"; shift
  { cat "$MACBOOK"; for d in "$@"; do $d; done; } >"$f"
  printf '%s' "$f"
}
usb_mouse()      { hid "USB Optical Mouse" 1 2 "" USB; }
bt_mouse()       { hid "Logitech MX Master 3" 1 2 No Bluetooth; }
magic_mouse()    { hid "Magic Mouse 2" 1 2 No Bluetooth; hid "Magic Mouse 2" 65280 12 No Bluetooth; }
first_magic()    { hid "Apple Wireless Mouse" 1 2 No Bluetooth; }
magic_trackpad() { hid "Magic Trackpad 2" 1 2 No Bluetooth; hid "Magic Trackpad 2" 65280 12 No Bluetooth; }
gaming_keyboard() { hid "Gaming Keyboard" 1 6 No USB; hid "Gaming Keyboard" 1 2 No USB; }
virtual_pointer() { hid "Karabiner DriverKit VirtualHIDPointing" 1 2 No Virtual; }
only_keyboard()  { hid "Magic Keyboard" 1 6 No Bluetooth; }

pictures_given() { # pictures_given [VAR=value ...]: "set", or "magic-mouse:variant", as the dry run says the game is given them
  words_run "$@" | awk '/^environment:/ {
    s = ""; v = ""
    for (i = 1; i <= NF; i++) {
      if ($i ~ /^BW_CONTROL_PICTURES=/) { s = $i; sub(/^[^=]*=/, "", s) }
      if ($i ~ /^BW_CONTROL_PICTURES_VARIANT=/) { v = $i; sub(/^[^=]*=/, "", v) }
    }
    printf "%s%s", s, (v != "" && s == "magic-mouse" ? ":" v : "") }'
}
pictures_dir_given() { # the folder of the sets, as the dry run says the game is given it
  words_run "$@" | awk '/^environment:/ { for (i = 1; i <= NF; i++) if ($i ~ /^BW_CONTROL_PICTURES_DIR=/) { s = $i; sub(/^[^=]*=/, "", s); printf "%s", s } }'
}
pictures_logged() { # what the launcher wrote of it in its log
  local log
  log="$(words_run "$@" | awk '/^log:/ { sub(/^log: +/, ""); print }')"
  sed -n 's/^control pictures: //p' "$log" 2>/dev/null
}
MAC="BW_APP_PLATFORM=Darwin BW_APP_MOUSE_BUTTON_MODE=OneButton"
pictures_auto() { # pictures_auto LISTING [VAR=value ...]: Automatic on a Mac with those devices
  local f="$1"; shift
  pictures_given $MAC BW_APP_IOREG_FILE="$f" "$@"
}

check "the file the app writes says CONTROL_PICTURES=auto unless told otherwise" "auto" "$(conf_value CONTROL_PICTURES)"
check "the trimmed listing of a MacBook has the built-in trackpad and no other pointing device" \
  "$(printf 'builtin\tApple Internal Keyboard / Trackpad')" \
  "$(sed -n '/^detect_pointing_device() {/,/^}/p' "$LAUNCHER" >"$WORK/detect.sh"; BW_APP_IOREG_FILE="$MACBOOK" bash -c 'source "$1"; detect_pointing_device' _ "$WORK/detect.sh")"

check "Automatic on a MacBook with nothing plugged in: the trackpad's pictures" "trackpad" "$(pictures_auto "$MACBOOK")"
check "the log says why" "trackpad (automatic: this Mac's built-in trackpad)" "$(pictures_logged $MAC BW_APP_IOREG_FILE="$MACBOOK")"
check "a USB mouse plugged in wins over the built-in trackpad" "mouse" "$(pictures_auto "$(listing usb usb_mouse)")"
check "so does a Bluetooth mouse" "mouse" "$(pictures_auto "$(listing bt bt_mouse)")"
check "the log names the mouse" "mouse (automatic: a mouse is connected (USB Optical Mouse))" "$(pictures_logged $MAC BW_APP_IOREG_FILE="$(listing usb usb_mouse)")"
check "a Magic Mouse: its pictures, with a click anywhere when its right-side click is off" "magic-mouse:whole" \
  "$(pictures_auto "$(listing mm magic_mouse)")"
check "and with the two sides when System Settings has a click on the right side" "magic-mouse:halves" \
  "$(pictures_auto "$(listing mm magic_mouse)" BW_APP_MOUSE_BUTTON_MODE=TwoButton)"
check "and when macOS does not say, Control-click, which works either way" "magic-mouse:whole" \
  "$(pictures_auto "$(listing mm magic_mouse)" BW_APP_MOUSE_BUTTON_MODE=Other)"
check "the first Magic Mouse is listed as an Apple Wireless Mouse and is one" "magic-mouse:whole" \
  "$(pictures_auto "$(listing mm1 first_magic)")"
check "a Magic Trackpad: the trackpad's pictures" "trackpad" "$(pictures_auto "$(listing mt magic_trackpad)")"
check "a Magic Trackpad and a mouse: the Magic Trackpad" "trackpad" "$(pictures_auto "$(listing mtm usb_mouse magic_trackpad)")"
check "a Magic Mouse before everything else" "magic-mouse:whole" \
  "$(pictures_auto "$(listing all usb_mouse magic_trackpad magic_mouse)")"
check "a keyboard that lists a pointer too is not a mouse: still the built-in trackpad" "trackpad" \
  "$(pictures_auto "$(listing kb gaming_keyboard)")"
check "a virtual pointer (a remote desktop, a key remapper) is passed over" "trackpad" "$(pictures_auto "$(listing virt virtual_pointer)")"
only_keyboard >"$WORK/ioreg-keyboard.txt"
check "a Mac that lists no pointing device (a desktop with only a keyboard) gets the mouse's pictures" "mouse" \
  "$(pictures_auto "$WORK/ioreg-keyboard.txt")"
: >"$WORK/ioreg-empty.txt"
check "an empty listing gets the mouse's pictures" "mouse" "$(pictures_auto "$WORK/ioreg-empty.txt")"
check "so does a listing that cannot be read" "mouse" "$(pictures_auto "$WORK/ioreg-missing.txt")"
check "Automatic anywhere but a Mac is the mouse's pictures" "mouse" \
  "$(pictures_given BW_APP_PLATFORM=Linux BW_APP_IOREG_FILE="$MACBOOK")"
check "the log says so" "mouse (automatic: not a Mac)" "$(pictures_logged BW_APP_PLATFORM=Linux)"
check "the folder of the sets is given to the game" "$PICTURES_DIR" "$(pictures_dir_given $MAC BW_APP_IOREG_FILE="$MACBOOK")"

# What the player chooses in the settings is used as it is, whatever is plugged in.
for want in original mouse trackpad magic-mouse; do
  "$APP" --set pictures=$want >/dev/null 2>&1
  expected="$want"; [ "$want" = magic-mouse ] && expected="magic-mouse:whole"
  check "the app writes pictures=$want as CONTROL_PICTURES=$want, and reads it back" "$want $want" \
    "$(conf_value CONTROL_PICTURES) $("$APP" --print 2>/dev/null | awk -F= '$1 == "pictures" { print $2 }')"
  check "$want is given to the game whatever is plugged in" "$expected" "$(pictures_auto "$(listing usb usb_mouse)")"
done
"$APP" --set pictures=magic-mouse >/dev/null 2>&1
check "a chosen Magic Mouse still follows how its second button is set up" "magic-mouse:halves" \
  "$(pictures_auto "$MACBOOK" BW_APP_MOUSE_BUTTON_MODE=TwoButton)"
"$APP" --set pictures=trackpad >/dev/null 2>&1
check "a chosen set has no variant" "trackpad" "$(pictures_auto "$(listing mm magic_mouse)" BW_APP_MOUSE_BUTTON_MODE=TwoButton)"
check "the log says it was chosen" "trackpad (chosen in the settings)" "$(pictures_logged $MAC BW_APP_IOREG_FILE="$MACBOOK")"
"$APP" --set pictures=original >/dev/null 2>&1
check "the original is given by name, so that an earlier copy is taken out of the overlay" "original" "$(pictures_auto "$MACBOOK")"
check "values left in the environment by an earlier game are not kept" "original" \
  "$(pictures_auto "$MACBOOK" BW_CONTROL_PICTURES=trackpad BW_CONTROL_PICTURES_VARIANT=whole)"
check "nor a folder of the sets that is not this app's" "$PICTURES_DIR" \
  "$(pictures_dir_given $MAC BW_APP_IOREG_FILE="$MACBOOK" BW_CONTROL_PICTURES_DIR=/nowhere)"
"$APP" --set pictures=nonsense >/dev/null 2>&1
check "the app refuses a pictures value that is not one of the five" "original" "$(conf_value CONTROL_PICTURES)"
"$APP" --set pictures=Magic-Mouse >/dev/null 2>&1
check "the app takes the value in any case and writes it lower case" "magic-mouse" "$(conf_value CONTROL_PICTURES)"
"$APP" --set pictures=AUTO >/dev/null 2>&1
check "auto is written as auto" "auto" "$(conf_value CONTROL_PICTURES)"
check "other keys were kept through these saves" "$GAME $DISC" "$(conf_value GAME_DIR) $(conf_value DISC_DIR)"
sed -i '' 's/^CONTROL_PICTURES=.*/CONTROL_PICTURES=TRACKPAD/' "$SUPPORT/settings.conf"
check "a hand-edited CONTROL_PICTURES=TRACKPAD is read by the launcher as trackpad" "trackpad" "$(pictures_auto "$(listing usb usb_mouse)")"
check "and by the app" "trackpad" "$("$APP" --print 2>/dev/null | awk -F= '$1 == "pictures" { print $2 }')"
sed -i '' 's/^CONTROL_PICTURES=.*/CONTROL_PICTURES=bogus/' "$SUPPORT/settings.conf"
check "a value that makes no sense is said, and read as Automatic" "yes trackpad" \
  "$(words_run $MAC BW_APP_IOREG_FILE="$MACBOOK" | grep -q 'unknown CONTROL_PICTURES "bogus"' && echo yes) $(pictures_auto "$MACBOOK")"
check "the app reads it as Automatic too" "auto" "$("$APP" --print 2>/dev/null | awk -F= '$1 == "pictures" { print $2 }')"
sed -i '' '/^CONTROL_PICTURES=/d' "$SUPPORT/settings.conf"
check "a file with no CONTROL_PICTURES (an earlier build's) is Automatic" "trackpad" "$(pictures_auto "$MACBOOK")"
"$APP" --set pictures=trackpad >/dev/null 2>&1
mv "$PICTURES_DIR" "$PICTURES_DIR.away"
check "an app with no pictures in it gives the game its own, and says so" \
  "original original (no trackpad pictures in this app, so the game's own (chosen in the settings))" \
  "$(pictures_given $MAC BW_APP_IOREG_FILE="$MACBOOK") $(pictures_logged $MAC BW_APP_IOREG_FILE="$MACBOOK")"
check "and gives it no folder of sets" "" "$(pictures_dir_given $MAC BW_APP_IOREG_FILE="$MACBOOK")"
mv "$PICTURES_DIR.away" "$PICTURES_DIR"
"$APP" --set pictures=auto >/dev/null 2>&1

# The game's own Controls screen lets the player change the pictures while the game runs. It names
# Automatic by what it is on this Mac and, for a switch to the Magic Mouse's pictures, needs to know how
# that mouse is set up, whatever the file chose; so the launcher always works both out and gives them.
pictures_env() { # pictures_env NAME [VAR=value ...]: a variable as the dry run lists it for the game, "-" when it is not
  local name="$1"; shift
  words_run "$@" | awk -v n="$name" '/^environment:/ {
    v = "-"
    for (i = 1; i <= NF; i++) if (index($i, n "=") == 1) { v = $i; sub(/^[^=]*=/, "", v) }
    printf "%s", v }'
}
"$APP" --set pictures=original >/dev/null 2>&1
check "Automatic's set is given to the game when the original's pictures are chosen: the trackpad on a MacBook" "trackpad" \
  "$(pictures_env BW_CONTROL_PICTURES_AUTO $MAC BW_APP_IOREG_FILE="$MACBOOK")"
check "... with a mouse plugged in: the mouse" "mouse" \
  "$(pictures_env BW_CONTROL_PICTURES_AUTO $MAC BW_APP_IOREG_FILE="$(listing usb usb_mouse)")"
check "... with a Magic Mouse: the Magic Mouse" "magic-mouse" \
  "$(pictures_env BW_CONTROL_PICTURES_AUTO $MAC BW_APP_IOREG_FILE="$(listing mm magic_mouse)")"
check "... with a Magic Trackpad: the trackpad" "trackpad" \
  "$(pictures_env BW_CONTROL_PICTURES_AUTO $MAC BW_APP_IOREG_FILE="$(listing mt magic_trackpad)")"
check "... anywhere but a Mac: the mouse" "mouse" \
  "$(pictures_env BW_CONTROL_PICTURES_AUTO BW_APP_PLATFORM=Linux BW_APP_IOREG_FILE="$MACBOOK")"
check "... on a Mac that lists no pointing device: the mouse" "mouse" \
  "$(pictures_env BW_CONTROL_PICTURES_AUTO $MAC BW_APP_IOREG_FILE="$WORK/ioreg-keyboard.txt")"
for want in mouse magic-mouse trackpad auto; do
  "$APP" --set pictures=$want >/dev/null 2>&1
  check "Automatic's set is the same whatever is chosen ($want)" "trackpad" \
    "$(pictures_env BW_CONTROL_PICTURES_AUTO $MAC BW_APP_IOREG_FILE="$MACBOOK")"
done
"$APP" --set pictures=trackpad >/dev/null 2>&1
check "a value left in the environment by an earlier game is not kept" "trackpad" \
  "$(pictures_env BW_CONTROL_PICTURES_AUTO $MAC BW_APP_IOREG_FILE="$MACBOOK" BW_CONTROL_PICTURES_AUTO=original)"
check "how a Magic Mouse is set up is given too, when another set is chosen: whole" "whole" \
  "$(pictures_env BW_CONTROL_PICTURES_VARIANT $MAC BW_APP_IOREG_FILE="$MACBOOK")"
check "... with a click on its right side set up: halves" "halves" \
  "$(pictures_env BW_CONTROL_PICTURES_VARIANT BW_APP_PLATFORM=Darwin BW_APP_MOUSE_BUTTON_MODE=TwoButton BW_APP_IOREG_FILE="$MACBOOK")"
check "... and when macOS does not say: whole" "whole" \
  "$(pictures_env BW_CONTROL_PICTURES_VARIANT BW_APP_PLATFORM=Darwin BW_APP_MOUSE_BUTTON_MODE=Other BW_APP_IOREG_FILE="$MACBOOK")"
check "a value left in the environment by an earlier game is not kept here either" "whole" \
  "$(pictures_env BW_CONTROL_PICTURES_VARIANT $MAC BW_APP_IOREG_FILE="$MACBOOK" BW_CONTROL_PICTURES_VARIANT=halves)"
check "what the start gets is still the chosen set, with the variant only for a Magic Mouse" "trackpad" \
  "$(pictures_given BW_APP_PLATFORM=Darwin BW_APP_MOUSE_BUTTON_MODE=TwoButton BW_APP_IOREG_FILE="$MACBOOK")"
"$APP" --set pictures=auto >/dev/null 2>&1

# The Settings program is told what Automatic is when the launcher asks it for the game's menu.
ENVTOOL="$WORK/envtool"
cat >"$ENVTOOL" <<'TOOL'
#!/bin/sh
printf '%s' "${BW_CONTROL_PICTURES_AUTO-unset}" >"$BW_TEST_TOOL_ENV"
printf 'current\tscreen\twindow\n'
TOOL
chmod +x "$ENVTOOL"
tool_told_auto() { # tool_told_auto [VAR=value ...]: Automatic's set as the launcher passed it to the Settings program
  rm -f "$WORK/tool-env"
  env "$@" BW_TEST_TOOL_ENV="$WORK/tool-env" BW_SETTINGS_BIN="$ENVTOOL" BW_APP_NO_DIALOG=1 BW_APP_DRYRUN=1 \
    BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" bash "$LAUNCHER" >/dev/null 2>&1
  cat "$WORK/tool-env" 2>/dev/null
}
check "the Settings program is told Automatic's set when it is asked for the game's menu" "trackpad" \
  "$(tool_told_auto $MAC BW_APP_IOREG_FILE="$MACBOOK")"
check "... a mouse's, with a mouse plugged in" "mouse" "$(tool_told_auto $MAC BW_APP_IOREG_FILE="$(listing usb usb_mouse)")"
check "... and not a stale one from an earlier game" "trackpad" \
  "$(tool_told_auto $MAC BW_APP_IOREG_FILE="$MACBOOK" BW_CONTROL_PICTURES_AUTO=original)"

echo
echo "== the game's own Options screen =="
# The launcher gives the game the Screen and Resolution choices the Settings app lists, and the path
# of the app to apply one with.
menu_line="$(printf '%s\n' "$dry" | awk '/^options menu:/')"
check "the launcher finds the Settings app and the game is given its list (8 sizes, 2 screens, 5 pictures, 3 current)" \
  "options menu: $APP (18 lines)" "$menu_line"
none="$(HOME="$WORK/nowhere" BW_SETTINGS_BIN= BW_APP_NO_DIALOG=1 BW_APP_DRYRUN=1 BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" \
  bash "$LAUNCHER" 2>&1 | awk '/^options menu:/')"
check "with no Settings app to be found the game is given no list (its Options screen is the original)" \
  "options menu: none" "$none"
menu="$("$APP" --game-menu 2>/dev/null)"
check "the menu's current Screen is the file's" desktop \
  "$(printf '%s\n' "$menu" | awk -F'\t' '$1 == "current" && $2 == "screen" { print $3 }')"
check "the menu's current Resolution is the file's" 1920x1200 \
  "$(printf '%s\n' "$menu" | awk -F'\t' '$1 == "current" && $2 == "resolution" { print $3 }')"
check "the menu names 1920x1200 by what is drawn, as the window does" "3840 x 2400" \
  "$(printf '%s\n' "$menu" | awk -F'\t' '$1 == "resolution" && $2 == "1920x1200" { print $3 }')"
check "every line of the menu is plain ASCII, as the game's font needs" 0 \
  "$(printf '%s\n' "$menu" | LC_ALL=C grep -c -v '^[ -~	]*$')"
check "the menu offers the five Control pictures choices, in this order, named as the window names them" \
  "auto=Automatic original=Original game mouse=Mouse magic-mouse=Magic Mouse trackpad=Trackpad" \
  "$(printf '%s\n' "$menu" | awk -F'\t' '$1 == "pictures" { printf "%s%s=%s", sep, $2, $3; sep = " " }')"
check "the menu's current Control pictures choice is the file's (Automatic: the file says auto)" auto \
  "$(printf '%s\n' "$menu" | awk -F'\t' '$1 == "current" && $2 == "pictures" { print $3 }')"
check "with BW_CONTROL_PICTURES_AUTO the menu names Automatic by it" "Automatic (Trackpad)" \
  "$(BW_CONTROL_PICTURES_AUTO=trackpad "$APP" --game-menu 2>/dev/null | awk -F'\t' '$1 == "pictures" && $2 == "auto" { print $3 }')"
for want in original mouse magic-mouse trackpad auto; do
  "$APP" --set pictures=$want >/dev/null 2>&1
  check "after a save of pictures=$want the menu's current choice is $want" "$want" \
    "$("$APP" --game-menu 2>/dev/null | awk -F'\t' '$1 == "current" && $2 == "pictures" { print $3 }')"
done
"$APP" --set screen=window resolution=1280x720 sharpness=auto >/dev/null 2>&1
check "after a save the menu's current choices are the new ones" "window 1280x720" \
  "$("$APP" --game-menu 2>/dev/null | awk -F'\t' '$1 == "current" && $2 != "pictures" { printf "%s%s", sep, $3; sep = " " }')"

# A game that the Settings app opens again for a restart can be handed the values of the game that
# asked for it. They describe the settings that game started with, so the launcher works them out
# afresh at each start and the Settings app does not pass them on.
stale_env=(BW_DISPLAY_MENU=$'current\tscreen\tdesktop' BW_SETTINGS_TOOL=/old/tool BW_SETTINGS_GAME_APP=/old/app)
stale="$(env "${stale_env[@]}" BW_SETTINGS_BIN="$APP" BW_APP_NO_DIALOG=1 BW_APP_DRYRUN=1 BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" \
  bash "$LAUNCHER" 2>&1 | awk '/^options menu:/')"
check "a menu left in the environment by an earlier game is worked out again, not kept" \
  "options menu: $APP (18 lines)" "$stale"
stale_none="$(env "${stale_env[@]}" HOME="$WORK/nowhere" BW_SETTINGS_BIN= BW_APP_NO_DIALOG=1 BW_APP_DRYRUN=1 \
  BW_APP_BUNDLE_ROOT="$BUNDLE/Contents" bash "$LAUNCHER" 2>&1 | awk '/^options menu:/')"
check "and when no Settings app is found it is dropped, not kept" "options menu: none" "$stale_none"

# The build puts a copy of the Settings program in the game's own Contents/Helpers, and the launcher
# looks there first, so a game app that is moved on its own (or run from a place with nothing beside
# it) still has its rows. Each case has its own folder, so none of them changes the others.
echo
echo "== the Settings program inside the game app =="
HELPER_ROOT="$WORK/helper-case"
mkdir -p "$HELPER_ROOT/Contents/Resources" "$HELPER_ROOT/Contents/Helpers"
touch "$HELPER_ROOT/Contents/Resources/defaults.conf"
cp "$APP" "$HELPER_ROOT/Contents/Helpers/BlackWhiteSettings"
options_line() { # options_line BUNDLE_CONTENTS [VAR=value ...]: the dry run's "options menu:" line, with no Settings app to be found elsewhere
  local contents="$1"; shift
  env "$@" HOME="$WORK/nowhere" BW_SETTINGS_BIN= BW_APP_NO_DIALOG=1 BW_APP_DRYRUN=1 BW_APP_BUNDLE_ROOT="$contents" \
    bash "$LAUNCHER" 2>&1 | awk '/^options menu:/'
}
check "the program in the game's own Helpers is found when there is no Settings app anywhere else" \
  "options menu: $HELPER_ROOT/Contents/Helpers/BlackWhiteSettings (18 lines)" "$(options_line "$HELPER_ROOT/Contents")"
check "... and when an earlier game left a menu and a tool in the environment" \
  "options menu: $HELPER_ROOT/Contents/Helpers/BlackWhiteSettings (18 lines)" \
  "$(options_line "$HELPER_ROOT/Contents" "${stale_env[@]}")"

# Beside the game there is a Settings app as well: the game's own copy is the one used, and with
# the copy gone (a build without it) the app beside the game is found as before.
SIDE="$WORK/side-case"
mkdir -p "$SIDE/Black & White.app/Contents/Resources" "$SIDE/Black & White.app/Contents/Helpers" \
  "$SIDE/Black & White Settings.app/Contents/MacOS"
cp "$APP" "$SIDE/Black & White.app/Contents/Helpers/BlackWhiteSettings"
cp "$APP" "$SIDE/Black & White Settings.app/Contents/MacOS/BlackWhiteSettings"
check "with a Settings app beside the game as well, the game's own copy is the one used" \
  "options menu: $SIDE/Black & White.app/Contents/Helpers/BlackWhiteSettings (18 lines)" \
  "$(options_line "$SIDE/Black & White.app/Contents")"
rm -f "$SIDE/Black & White.app/Contents/Helpers/BlackWhiteSettings"
check "without the game's own copy the Settings app beside the game is found" \
  "options menu: $SIDE/Black & White.app/Contents/../../Black & White Settings.app/Contents/MacOS/BlackWhiteSettings (18 lines)" \
  "$(options_line "$SIDE/Black & White.app/Contents")"

# The log of each start says whether the game's Options screen was given its rows, and why not.
logged_options() { # logged_options BUNDLE_CONTENTS: the "options menu:" line the launcher wrote in its log
  local contents="$1" log
  log="$(HOME="$WORK/nowhere" BW_SETTINGS_BIN= BW_APP_NO_DIALOG=1 BW_APP_DRYRUN=1 BW_APP_BUNDLE_ROOT="$contents" \
    bash "$LAUNCHER" 2>&1 | awk '/^log:/ { sub(/^log: +/, ""); print }')"
  awk '/^options menu:/' "$log" 2>/dev/null
}
check "the log says which Settings program the game's Options screen was given" \
  "options menu: $HELPER_ROOT/Contents/Helpers/BlackWhiteSettings (18 lines)" "$(logged_options "$HELPER_ROOT/Contents")"
check "the log says when there was none to be found" "options menu: none (no Settings program found)" \
  "$(logged_options "$BUNDLE/Contents")"
SILENT="$WORK/silent-case"
mkdir -p "$SILENT/Contents/Resources" "$SILENT/Contents/Helpers"
printf '#!/bin/sh\nexit 1\n' >"$SILENT/Contents/Helpers/BlackWhiteSettings"
chmod +x "$SILENT/Contents/Helpers/BlackWhiteSettings"
check "the log says when the program was found but gave no list (as one macOS refuses to run would)" \
  "options menu: none ($SILENT/Contents/Helpers/BlackWhiteSettings gave no list)" "$(logged_options "$SILENT/Contents")"

# A stand-in game app that writes its environment to a file when it is started. The Settings app
# opens it for a restart; it must get the test's own switches and none of the launcher's values.
FAKE="$WORK/Stand-in Game.app"
mkdir -p "$FAKE/Contents/MacOS"
cat >"$FAKE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>stand-in</string>
<key>CFBundleIdentifier</key><string>test.blackandwhite.stand-in-game</string>
<key>CFBundleName</key><string>Stand-in Game</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSBackgroundOnly</key><true/>
</dict></plist>
PLIST
printf '#!/bin/bash\nenv | sort > "%s/stand-in-env.txt"\n' "$WORK" >"$FAKE/Contents/MacOS/stand-in"
chmod +x "$FAKE/Contents/MacOS/stand-in"
if /usr/bin/codesign --force --sign - "$FAKE" >/dev/null 2>&1; then
  env "${stale_env[@]}" BW_SETTINGS_GAME_APP="$FAKE" BW_AUDIO=off BW_RENDER_SCALE=2 BW_FULLSCREEN=desktop \
    BW_FPS_CAP=60 BW_CD_DIR=/old/disc BW_KEY_NAMES=mac BW_MOUSE_WORDS=mac BW_TEST_SWITCH=kept "$APP" --restart-game >/dev/null 2>&1
  check "the restart command opens the game again" 0 "$?"
  for _ in $(seq 1 50); do [ -s "$WORK/stand-in-env.txt" ] && break; sleep 0.2; done
  opened_env="$(cat "$WORK/stand-in-env.txt" 2>/dev/null)"
  check "the game it opens is handed none of the launcher's values" "" \
    "$(printf '%s\n' "$opened_env" | grep -E '^(BW_DISPLAY_MENU|BW_SETTINGS_TOOL|BW_SETTINGS_GAME_APP|BW_AUDIO|BW_RENDER_SCALE|BW_FULLSCREEN|BW_FPS_CAP|BW_CD_DIR|BW_KEY_NAMES|BW_MOUSE_WORDS)=')"
  check "but it is handed the test's own switches" "BW_TEST_SWITCH=kept" \
    "$(printf '%s\n' "$opened_env" | grep -E '^BW_TEST_SWITCH=')"
else
  bad "the stand-in game app could not be signed, so the restart's environment was not checked"
fi

echo
if [ "$failures" -ne 0 ]; then
  printf '%d check(s) failed\n' "$failures"
  exit 1
fi
echo "all settings-app checks passed"
