#!/usr/bin/env python3
"""Builds "Black & White.app" from the bw_native builds.

    python3 native/app/build-app.py [--build-dir DIR] [--build-dir-142 DIR] [--build-dir-ci DIR]
                                    [--bw-tree DIR] [--swarc-tree DIR]
                                    [--out DIR] [--game-dir DIR] [--disc-dir DIR]
                                    [--ffmpeg-dir DIR] [--install] [--force] [--release]
                                    [--release-version X.Y.Z]

The app holds the native builds (one per version of the game it supports: bw_native for 1.00
and bw_native_142 for the Fan Patch 1.42 build; bw_native_ci for Creature Isle is added
only with BW_INCLUDE_CI=1, and that build is not part of a release yet), the libraries
they load, and the patches the set-up makes each version's game program with from the player's
own program files; it holds no game content and no program file of the game — every world,
texture and sound, and every program file, comes from the player's own copy of the game (a
release is checked for that: no_program_files.py). On its first
start it asks for that copy and sets the game up from it (frontdoor/, a compiled
Swift program, Contents/MacOS/BlackWhite); later starts go straight to the game. With
--release nothing about this Mac is baked in, so the app always starts with the add-your-disc
step. Without --release, and
without --game-dir and --disc-dir, the folders it is set up to use are the copies that
stage-game.py puts in ~/Library/Application Support/Black & White/, or, when those do not
exist, the repository's own.

What it does:
  1. Takes the native builds and every non-system library they load (SwARc's librecomp_*.dylib, SDL3,
    ffmpeg and what ffmpeg loads) from the build directories and Homebrew, and copies them in. With
    --ffmpeg-dir (or BW_FFMPEG_DIR) the five FFmpeg libraries come from that folder instead of from
    where the builds were linked; a release refuses an FFmpeg built under the GPL, or with a GPL
    library such as x264 or x265, because the game programs are not GPL.
  2. Rewrites each library's install name and its references to @rpath/<name>, removes every
     other run-path (the build directory's, Homebrew's) and adds one that points inside the app,
     so the app cannot silently load a library from outside itself.
  3. Signs everything ad hoc (the Apple silicon loader needs a signature; there is no identity).
     With --release the project's own programs and libraries first lose the debug map in their
     symbol tables (strip -S), which names the folder of every file they were built from, and the
     check below refuses a release in which any file still names this Mac's home folder or the
     folders the build was made in.
  4. Writes Info.plist, the icon (AppIcon.icns, drawn by make-icon.swift and packed by iconutil),
     BUILD-INFO.txt (the revisions the build came from, and whether the trees had uncommitted
     changes) and defaults.conf (where this Mac's game files are).
  5. Checks the result: the signature, every library reference, every run-path, the icon, and that
     the app's own bw_native starts (dyld must find every library inside the app).
  6. Builds "Black & White Settings.app" beside it (settings/BlackWhiteSettings.swift): the window
     where the screen, picture size, sharpness, frame limit and sound are chosen, which writes
     settings.conf and can restart the game with the new choices. It is signed and checked the same
     way (its own checks run from inside the finished bundle). Its program is also put in the game's
     Contents/Helpers, where the launcher looks for it first: the game's own Options screen runs it
     to list and to apply the Screen and Resolution choices, so the rows are there wherever the game
     app is put, with or without the Settings app beside it. Both apps carry the release number
     they are built as (--release-version, which --release reads from RELEASE-VERSION when it is
     not given) as BWReleaseVersion, and the Settings app also carries where to look for a newer
     release and the public key its signature must check against (update-public-key.txt): its
     Updates section works only for a copy built with a release number. The check asks the
     finished Settings app what it knows (--update-info) and refuses a release that disagrees.
  7. Compiles the front door (frontdoor/BlackWhiteFrontDoor.swift) as the bundle's main
     executable, Contents/MacOS/BlackWhite, with launcher.sh in Resources as
     BlackWhiteLauncher.sh, the manifests (game-manifest.json, game-manifest-142.json, and
     game-manifest-ci.json when the Creature Isle build is included) and their program
     kits in Resources, and unshield in
     Contents/Helpers (its library goes in Frameworks with the rest), so a first start can
     add the player's disc with no Terminal and no tools of the Mac's own. The front door's
     own checks run from inside the finished bundle, as the settings app's do.
  8. Puts the control pictures (control-pictures/<set>/mousehelp.raw and mousehelpa.raw for the
     mouse, the Magic Mouse and the trackpad, drawn for the port) in Resources/control-pictures,
     where launcher.sh looks for them; the check below reads their sizes.

--bw-tree and --swarc-tree name the checkouts the builds were made from (they default to this
repository's own); BUILD-INFO.txt records their revisions and whether they had uncommitted
changes. A release is built from clean checkouts in a folder of its own, with
-DBW_NO_REPO_DIR=ON (native/bw-native/CMakeLists.txt), so nothing about the working tree is in it.

It changes nothing in the build directory or in the trees the build came from. It refuses to
copy bw_native while a build is running (the file may be half written).
"""
import argparse
import hashlib
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]  # native/app -> native -> the repository root
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
import program_patch  # noqa: E402  (native/app/program_patch.py)
NAME = "Black & White"
LAUNCHER_NAME = "BlackWhite"
LAUNCHER_SCRIPT_NAME = "BlackWhiteLauncher"  # launcher.sh, which the front door hands over to
FRONTDOOR_SOURCE = HERE / "frontdoor" / "BlackWhiteFrontDoor.swift"
ICON_NAME = "AppIcon"  # Resources/AppIcon.icns, named by CFBundleIconFile
# The pictures an icon file is made of, as iconutil names them (16 to 512 points, at 1x and 2x).
ICON_PICTURES = ["icon_%dx%d%s.png" % (n, n, at) for n in (16, 32, 128, 256, 512) for at in ("", "@2x")]
BUNDLE_ID = "local.blackandwhite.native"
SETTINGS_NAME = NAME + " Settings"
SETTINGS_EXECUTABLE = "BlackWhiteSettings"
SETTINGS_BUNDLE_ID = BUNDLE_ID + ".settings"
SETTINGS_SOURCE = HERE / "settings" / "BlackWhiteSettings.swift"
# What the Updates section of the Settings app needs to know (see its "Updates" notes): the release number
# the apps are built as (RELEASE-VERSION, or --release-version), the public key that update.json's
# signature must check against (update-public-key.txt) and the releases page it looks at.
RELEASE_VERSION_FILE = HERE / "RELEASE-VERSION"
UPDATE_KEY_FILE = HERE / "update-public-key.txt"
UPDATE_REPOSITORY = "AOJ222/Mac-and-White"
# The control pictures drawn for the port: one folder for each set, each holding the atlas the game
# reads as Data\Textures\mousehelp.raw (256 x 256, 3 bytes a pixel) and its alpha, mousehelpa.raw.
CONTROL_PICTURES_SOURCE = HERE / "control-pictures"
CONTROL_PICTURE_SETS = ("mouse", "magic-mouse", "trackpad")
CONTROL_PICTURE_FILES = (("mousehelp.raw", 256 * 256 * 3), ("mousehelpa.raw", 256 * 256))
MIN_FREE_GB_WARN = 15
MIN_FREE_GB_STOP = 12
STAGED = Path.home() / "Library/Application Support/Black & White"
INSTALL_DIR = Path.home() / "Applications"
# Folders macOS keeps private from an app until the user lets it in (and a shell script cannot ask).
PRIVATE_FOLDERS = [Path.home() / n for n in ("Desktop", "Documents", "Downloads")]
# The FFmpeg libraries, by file name. --ffmpeg-dir (BW_FFMPEG_DIR) names the folder they are taken from.
FFMPEG_LEAF = re.compile(r"lib(avcodec|avformat|avutil|swscale|swresample)\.\d+\.dylib$")
FFMPEG_DIR = None
# Libraries that only a GPL build of FFmpeg loads; a copy for other people does not carry them.
GPL_LIBRARIES = ("libx264", "libx265")


def protected_by_macos(folder):
    folder = Path(folder).resolve()
    return any(folder == p or p in folder.parents for p in PRIVATE_FOLDERS) or str(folder).startswith("/Volumes/")


def run(*args, check=True):
    p = subprocess.run([str(a) for a in args], capture_output=True, text=True)
    if check and p.returncode != 0:
        raise SystemExit("failed: %s\n%s%s" % (" ".join(str(a) for a in args), p.stdout, p.stderr))
    return p


def is_system(path):
    return path.startswith("/usr/lib/") or path.startswith("/System/")


def otool_deps(image):
    """The install paths an image loads, without its own install name."""
    lines = run("/usr/bin/otool", "-L", image).stdout.splitlines()[1:]
    deps = []
    for line in lines:
        m = re.match(r"\s+(\S.*?) \(compatibility version", line)
        if m:
            deps.append(m.group(1))
    own = install_id(image)
    return [d for d in deps if d != own]


def install_id(image):
    lines = run("/usr/bin/otool", "-D", image).stdout.splitlines()
    return lines[1].strip() if len(lines) > 1 else None


def rpaths(image):
    lines = run("/usr/bin/otool", "-l", image).stdout.splitlines()
    found = []
    for i, line in enumerate(lines):
        if line.strip() == "cmd LC_RPATH":
            for j in range(i + 1, min(i + 4, len(lines))):
                m = re.match(r"\s+path (.*) \(offset \d+\)", lines[j])
                if m:
                    found.append(m.group(1))
                    break
    return found


def resolve(dep, image, exe):
    """The real file an install path names, as seen from `image` (a run-time loader search)."""
    name = os.path.basename(dep)
    if FFMPEG_DIR is not None and FFMPEG_LEAF.match(name):
        chosen = FFMPEG_DIR / name
        if not chosen.exists():
            raise SystemExit("%s is loaded by %s, but %s has no %s" % (name, image, FFMPEG_DIR, name))
        return chosen.resolve()
    leaf = dep.split("/", 1)[1] if dep.startswith("@") else None
    candidates = []
    if dep.startswith("@rpath/"):
        for rp in rpaths(image) + rpaths(exe) + ["/opt/homebrew/lib"]:
            rp = rp.replace("@loader_path", str(Path(image).parent))
            rp = rp.replace("@executable_path", str(Path(exe).parent))
            candidates.append(Path(rp) / leaf)
    elif dep.startswith("@loader_path/"):
        candidates.append(Path(image).parent / leaf)
    elif dep.startswith("@executable_path/"):
        candidates.append(Path(exe).parent / leaf)
    else:
        candidates.append(Path(dep))
    for c in candidates:
        if c.exists():
            return c.resolve()
    raise SystemExit("cannot find %s (loaded by %s)" % (dep, image))


def closure(exe):
    """leaf name -> real file, for every non-system library the executable loads, directly or not."""
    found = {}
    stack = [Path(exe)]
    while stack:
        image = stack.pop()
        for dep in otool_deps(image):
            if is_system(dep):
                continue
            real = resolve(dep, image, exe)
            leaf = os.path.basename(dep)
            if leaf in found:
                if found[leaf] != real:
                    raise SystemExit("two different files are called %s: %s and %s" % (leaf, found[leaf], real))
                continue
            found[leaf] = real
            stack.append(real)
    return found


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def git(tree, *args):
    p = subprocess.run(["git", "-C", str(tree)] + [str(a) for a in args], capture_output=True, text=True)
    return p.stdout.strip() if p.returncode == 0 else "unknown"


def tree_state(tree):
    rev = git(tree, "rev-parse", "--short", "HEAD")
    branch = git(tree, "rev-parse", "--abbrev-ref", "HEAD")
    changes = git(tree, "status", "--porcelain")
    n = len([l for l in changes.splitlines() if l.strip()])
    return rev, branch, n


SOURCE_SUFFIXES = {".c", ".cc", ".cpp", ".cxx", ".h", ".hh", ".hpp", ".inc", ".m", ".mm", ".cmake"}
NOT_BUILT_FROM = {"tests", "test", "docs", "inputs", "tools", "examples"}


def newest_source(tree):
    """(write time, path) of the most recently written tracked source file of a tree that goes into a build."""
    p = subprocess.run(["git", "-C", str(tree), "ls-files", "-z"], capture_output=True, text=True)
    best = (0, None)
    for rel in p.stdout.split("\0"):
        if not rel:
            continue
        parts = Path(rel).parts
        if NOT_BUILT_FROM & set(parts[:-1]):
            continue
        name = parts[-1]
        if Path(name).suffix not in SOURCE_SUFFIXES and name != "CMakeLists.txt":
            continue
        try:
            t = int((tree / rel).stat().st_mtime)
        except OSError:
            continue
        if t > best[0]:
            best = (t, rel)
    return best


def stale_notes(artifact_time, trees):
    """Say so when a source file was written after the newest piece of the build that went into the app."""
    notes = []
    for tree in trees:
        t, rel = newest_source(tree)
        if rel and t > artifact_time + 2:
            notes.append(
                "%s/%s was written at %s, after the newest part of this build (%s); rebuild bw_native, then this app"
                % (tree.name, rel, time.strftime("%H:%M:%S", time.localtime(t)),
                   time.strftime("%H:%M:%S", time.localtime(artifact_time)))
            )
    return notes


def rewrite(image, is_exe):
    """Install name and references to @rpath/<leaf>; only a run-path inside the app is left."""
    args = ["/usr/bin/install_name_tool"]
    if not is_exe:
        args += ["-id", "@rpath/" + image.name]
    for dep in otool_deps(image):
        if not is_system(dep):
            args += ["-change", dep, "@rpath/" + os.path.basename(dep)]
    for rp in sorted(set(rpaths(image))):
        args += ["-delete_rpath", rp]
    args += ["-add_rpath", "@executable_path/../Frameworks" if is_exe else "@loader_path"]
    args.append(str(image))
    run(*args)


def sign(path):
    run("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", path)


def strip_debug_map(image):
    """Removes the debug-map entries from an image's symbol table. Its code and the symbols the
    loader needs stay; the signature no longer fits, so sign it again afterwards."""
    run("/usr/bin/strip", "-S", image)


def ffmpeg_licence_problems(frameworks):
    """What in the bundled libraries is under the GPL, or not redistributable. Each FFmpeg library says how
    it was built in its own file (its licence line and its configure line); the libraries that only a GPL
    build loads are named too."""
    found = []
    for lib in sorted(Path(frameworks).iterdir()):
        if lib.name.startswith(GPL_LIBRARIES):
            found.append("%s is a GPL library" % lib.name)
        if FFMPEG_LEAF.match(lib.name):
            data = lib.read_bytes()
            for needle, why in ((b"license: GPL", "is built as GPL"),
                                (b"--enable-gpl", "was configured with --enable-gpl"),
                                (b"--enable-nonfree", "was configured with --enable-nonfree")):
                if needle in data:
                    found.append("%s %s" % (lib.name, why))
    return found


def private_paths(*folders):
    """The folders of this Mac that a copy for other people must not name: the home folder, the
    repository and the build checkouts, as given and as resolved."""
    names = set()
    for f in (Path.home(), REPO) + folders:
        names.add(str(f))
        names.add(str(Path(f).resolve()))
    return sorted(n for n in names if len(n) > 1)


def files_naming(folders, root):
    """(file, folder) for every file under `root` whose bytes name one of `folders`."""
    needles = [(f, f.encode()) for f in folders]
    found = []
    for path in sorted(Path(root).rglob("*")):
        if path.is_symlink() or not path.is_file():
            continue
        data = path.read_bytes()
        for folder, needle in needles:
            if needle in data:
                found.append((path, folder))
                break
    return found


def unshield_files():
    """(the unshield program, its library's leaf name, the library file) on this Mac."""
    named = os.environ.get("BW_UNSHIELD")
    places = [named] if named else []
    places += [shutil.which("unshield"), "/opt/homebrew/bin/unshield", "/usr/local/bin/unshield"]
    program = next((Path(p) for p in places if p and os.access(p, os.X_OK)), None)
    if program is None:
        raise SystemExit("unshield was not found; it unpacks the disc's installer files inside the app "
                         "(brew install unshield, or BW_UNSHIELD=<path>)")
    leaf = next((os.path.basename(d) for d in otool_deps(program) if "libunshield" in d), None)
    if leaf is None:
        raise SystemExit("%s does not load a libunshield library" % program)
    for candidate in (program.parent.parent / "lib" / leaf, Path("/opt/homebrew/lib") / leaf,
                      Path("/usr/local/lib") / leaf):
        if candidate.exists():
            return program, leaf, candidate
    raise SystemExit("the library %s that %s loads was not found" % (leaf, program))


def make_icon(dest):
    """Draws the icon (make-icon.swift) and packs its ten pictures into the .icns file `dest`."""
    with tempfile.TemporaryDirectory(prefix="bw-icon-") as tmp:
        tool = Path(tmp) / "make-icon"
        iconset = Path(tmp) / (ICON_NAME + ".iconset")
        run("/usr/bin/swiftc", "-O", HERE / "make-icon.swift", "-o", tool)
        run(tool, iconset)
        run("/usr/bin/iconutil", "--convert", "icns", "--output", dest, iconset)


def valid_release_number(text):
    """One to four whole numbers separated by dots, each of at most six digits ("0.4.0"): the form the
    Settings app's update check reads."""
    return re.fullmatch(r"[0-9]{1,6}(\.[0-9]{1,6}){0,3}", text) is not None


def read_update_key(path=None):
    """The public key (base64, 32 bytes) from update-public-key.txt: its first line that is not a comment."""
    import base64
    path = Path(path) if path else UPDATE_KEY_FILE
    if not path.is_file():
        raise SystemExit("%s is missing: it holds the public key the Settings app checks updates against" % path)
    lines = [l.strip() for l in path.read_text().splitlines() if l.strip() and not l.lstrip().startswith("#")]
    try:
        raw = base64.b64decode(lines[0], validate=True)
    except (IndexError, ValueError):
        raw = b""
    if len(raw) != 32:
        raise SystemExit("%s does not hold a public key (base64, 32 bytes)" % path)
    return lines[0]


def key_fingerprint(key_b64):
    """Eight bytes of the key's SHA-256 as hex: how the Settings app names a key (--update-info)."""
    import base64
    return hashlib.sha256(base64.b64decode(key_b64)).hexdigest()[:16]


def release_number(arg, release):
    """The release number the apps are built as, or None for a copy that is not a release: --release-version,
    else (for --release) the one in RELEASE-VERSION. A copy without one cannot update itself."""
    if arg is None and release:
        arg = RELEASE_VERSION_FILE.read_text().strip() if RELEASE_VERSION_FILE.is_file() else None
        if arg is None:
            raise SystemExit("a release needs its number: give --release-version, or put it in %s" % RELEASE_VERSION_FILE)
    if arg is None:
        return None
    if not valid_release_number(arg):
        raise SystemExit("%r is not a release number (one to four whole numbers separated by dots, like 0.4.0)" % arg)
    return arg


def update_plist_keys(version, key_file=None):
    """The Info.plist entries of the two apps (and, for the Settings app, of its updates) for a release number."""
    if version is None:
        return {}, {}
    both = {"BWReleaseVersion": version}
    settings_only = {"BWUpdateRepository": UPDATE_REPOSITORY, "BWUpdatePublicKey": read_update_key(key_file)}
    return both, settings_only


def build_settings_app(parent, icon, build_id, update_keys=None):
    """Builds "Black & White Settings.app" in `parent` from settings/BlackWhiteSettings.swift.

    It uses the system's frameworks only, so there is nothing to bundle or rewrite; it is signed
    ad hoc like the game. `icon` is the game's AppIcon.icns, which it shares. `update_keys` are the
    extra Info.plist entries of a release (update_plist_keys): its number, and where and with what key
    it looks for updates.
    """
    app = parent / (SETTINGS_NAME + ".app")
    contents = app / "Contents"
    for sub in ("MacOS", "Resources"):
        (contents / sub).mkdir(parents=True)
    run("/usr/bin/swiftc", "-O", "-parse-as-library", "-target", "arm64-apple-macos13.0",
        SETTINGS_SOURCE, "-o", contents / "MacOS" / SETTINGS_EXECUTABLE)
    shutil.copy2(icon, contents / "Resources" / (ICON_NAME + ".icns"))
    plist = {
        "CFBundleName": SETTINGS_NAME,
        "CFBundleDisplayName": SETTINGS_NAME,
        "CFBundleIdentifier": SETTINGS_BUNDLE_ID,
        "CFBundleExecutable": SETTINGS_EXECUTABLE,
        "CFBundleIconFile": ICON_NAME,
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "1.00 native",
        "CFBundleVersion": build_id,
        "LSMinimumSystemVersion": "13.0",
        "LSApplicationCategoryType": "public.app-category.games",
        "NSHighResolutionCapable": True,
        "NSPrincipalClass": "NSApplication",
    }
    plist.update(update_keys or {})
    with open(contents / "Info.plist", "wb") as f:
        plistlib.dump(plist, f)
    sign(app)
    return app


def verify_update_info(exe, plist):
    """The Settings program's own account of what it will do about updates (--update-info) must be what
    the build meant: the release number, the releases page's key and no test feed."""
    problems = []
    version = plist.get("BWReleaseVersion")
    key = plist.get("BWUpdatePublicKey")
    if not version or not valid_release_number(version):
        problems.append("settings app: BWReleaseVersion is %r, not a release number" % version)
    if plist.get("BWUpdateRepository") != UPDATE_REPOSITORY:
        problems.append("settings app: BWUpdateRepository is %r, not %s" % (plist.get("BWUpdateRepository"), UPDATE_REPOSITORY))
    if not key:
        problems.append("settings app: BWUpdatePublicKey is missing")
        return problems
    env = {k: v for k, v in os.environ.items() if not k.startswith("BW_UPDATE_")}
    p = subprocess.run([str(exe), "--update-info"], capture_output=True, text=True, timeout=60, env=env)
    said = dict(line.split("=", 1) for line in p.stdout.splitlines() if "=" in line)
    if p.returncode != 0 or said.get("update") != "available":
        problems.append("settings app --update-info: exit %s, %s" % (p.returncode, (said.get("why") or p.stdout + p.stderr).strip()[:300]))
        return problems
    if said.get("installed") != version:
        problems.append("settings app --update-info: installed %s, not %s" % (said.get("installed"), version))
    if said.get("key") != key_fingerprint(key):
        problems.append("settings app --update-info: key %s, not %s" % (said.get("key"), key_fingerprint(key)))
    if said.get("feed") != "releases":
        problems.append("settings app --update-info: feed %s, not releases" % said.get("feed"))
    return problems


def verify_game_release(app, version):
    """The game app must carry the release number the Settings app does: an update refuses a pair that
    disagree. A copy that is not a release (version None) is not asked for one."""
    if version is None:
        return []
    plist = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
    if plist.get("BWReleaseVersion") != version:
        return ["the game app: BWReleaseVersion is %r, not %s" % (plist.get("BWReleaseVersion"), version)]
    return []


def verify_settings(app, release=False):
    """What must hold of a finished settings app; the list of what does not."""
    problems = []
    r = run("/usr/bin/codesign", "--verify", "--deep", "--strict", app, check=False)
    if r.returncode != 0:
        problems.append("settings app: codesign --verify failed: " + (r.stderr or r.stdout).strip())
    plist = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
    exe = app / "Contents" / "MacOS" / plist.get("CFBundleExecutable", "")
    if not exe.is_file():
        problems.append("settings app: the executable named by Info.plist (%r) is missing" % plist.get("CFBundleExecutable"))
        return problems
    if not (app / "Contents" / "Resources" / (plist.get("CFBundleIconFile", "") + ".icns")).is_file():
        problems.append("settings app: the icon named by Info.plist is missing")
    for dep in otool_deps(exe):
        if not is_system(dep):
            problems.append("settings app loads %s, which is not a system library" % dep)
    # Its own checks (reading and writing the file) run from inside the finished bundle.
    p = subprocess.run([str(exe), "--selftest"], capture_output=True, text=True, timeout=120)
    if p.returncode != 0:
        problems.append("settings app --selftest: exit %s\n%s%s" % (p.returncode, p.stdout[-600:], p.stderr[-300:]))
    # A release must know its own number and where to look for the next one; a copy built for this Mac may not.
    if release or "BWReleaseVersion" in plist:
        problems += verify_update_info(exe, plist)
    return problems


def main():
    global FFMPEG_DIR
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--build-dir", default=str(REPO / "native/bw-native/build/release"))
    ap.add_argument("--build-dir-142", default=str(REPO / "native/bw-native/build-142"),
                    help="the Fan Patch 1.42 build directory (bw_native_142)")
    ap.add_argument("--build-dir-ci", default=str(REPO / "native/bw-native/build-ci"),
                    help="the Creature Isle build directory (bw_native_ci)")
    ap.add_argument("--bw-tree", default=str(REPO / "native/bw-native"),
                    help="the bw-native checkout the builds were made from (default: this repository's)")
    ap.add_argument("--swarc-tree", default=str(REPO / "native/swarc"),
                    help="the SwARc checkout the builds were made from (default: this repository's)")
    ap.add_argument("--out", default=str(HERE / "out"))
    ap.add_argument("--game-dir", help="the game folder to bake in as the default (see below)")
    ap.add_argument("--disc-dir", help="the disc copy to bake in as the default (see below)")
    ap.add_argument("--ffmpeg-dir", default=os.environ.get("BW_FFMPEG_DIR"),
                    help="a folder holding libavcodec, libavformat, libavutil, libswresample and libswscale "
                         "(an LGPL-only FFmpeg) to bundle instead of the ones the builds were linked against")
    ap.add_argument("--force", action="store_true", help="build although a build is running")
    ap.add_argument("--release", action="store_true",
                    help="a copy for other Macs: no game folder or disc copy of this Mac in defaults.conf, "
                         "so its first start is the add-your-disc step")
    ap.add_argument("--install", action="store_true",
                    help="also copy the finished app to ~/Applications (replacing an earlier copy there)")
    ap.add_argument("--release-version", metavar="X.Y.Z",
                    help="the release number the two apps are built as, which their Updates section compares "
                         "with the newest release (--release reads it from RELEASE-VERSION when this is not "
                         "given; a copy without one cannot update itself)")
    args = ap.parse_args()
    release_ver = release_number(args.release_version, args.release)
    plist_both, plist_settings = update_plist_keys(release_ver)
    FFMPEG_DIR = Path(args.ffmpeg_dir).resolve() if args.ffmpeg_dir else None
    if FFMPEG_DIR is not None and not FFMPEG_DIR.is_dir():
        raise SystemExit("--ffmpeg-dir %s is not a folder" % FFMPEG_DIR)
    build_tree = Path(args.bw_tree).resolve()
    swarc_tree = Path(args.swarc_tree).resolve()
    # Folders whose files are the project's own: what a build was made from, and what it made.
    own_roots = tuple(str(p) + "/" for p in (REPO, build_tree, swarc_tree))

    # The defaults are the copies made by stage-game.py when they exist: an app started from Finder
    # cannot read the Desktop, where the repository's own copies are.
    if args.game_dir:
        game_dir = Path(args.game_dir).resolve()
    elif (STAGED / "Game").is_dir():
        game_dir = STAGED / "Game"
    else:
        game_dir = REPO / "native/run/game"
    if args.disc_dir:
        disc_dir = Path(args.disc_dir).resolve()
    elif (STAGED / "Disc").is_dir():
        disc_dir = STAGED / "Disc"
    else:
        disc_dir = REPO / "native/run/cd"
    if not args.release:
        for label, folder in (("game folder", game_dir), ("disc copy", disc_dir)):
            if protected_by_macos(folder):
                print("warning: the %s %s is under a folder macOS keeps private from apps started in Finder; "
                      "run native/app/stage-game.py and build again" % (label, folder))

    build = Path(args.build_dir).resolve()
    exe = build / "bw_native"
    if not exe.is_file():
        raise SystemExit("no bw_native in %s" % build)
    # One native build per version of the game; the launcher starts the one the
    # player's set-up recorded (GAME_VERSION in settings.conf).
    binaries = [(exe, "bw_native")]
    extra_builds = [(args.build_dir_142, "bw_native_142")]
    if INCLUDE_CI:
        extra_builds.append((args.build_dir_ci, "bw_native_ci"))
    for build_dir, name in extra_builds:
        candidate = Path(build_dir).resolve() / name
        if not candidate.is_file():
            raise SystemExit("no %s in %s; build it first (native/bw-native, BW_VERSION)" % (name, build_dir))
        binaries.append((candidate, name))

    free_gb = shutil.disk_usage(HERE).free / 2**30
    if free_gb < MIN_FREE_GB_STOP:
        raise SystemExit("only %.1f GiB free; the stop limit is %d GiB" % (free_gb, MIN_FREE_GB_STOP))
    if free_gb < MIN_FREE_GB_WARN:
        print("warning: %.1f GiB free; the limit to start work is %d GiB" % (free_gb, MIN_FREE_GB_WARN))

    # Do not copy a program that is being linked.
    busy = run("/usr/bin/pgrep", "-f", "ninja -C|cmake --build", check=False).stdout.split()
    if busy and not args.force:
        raise SystemExit("a build is running (pid %s); wait for it, or use --force" % " ".join(busy))
    first = (exe.stat().st_size, exe.stat().st_mtime_ns)
    time.sleep(1.5)
    if first != (exe.stat().st_size, exe.stat().st_mtime_ns):
        raise SystemExit("bw_native changed while it was being read; run this again")

    libs = {}
    # The folders a program's own libraries come from: the tree the builds were made from and each build
    # folder (a build folder need not be inside the tree).
    bw_build_trees = (str(build_tree) + "/",) + tuple(str(b.parent) + "/" for b, _n in binaries)
    for binary, _name in binaries:
        for leaf, real in closure(binary).items():
            if leaf in libs and libs[leaf] != real:
                # Each version's build tree makes its own copy of the project's
                # libraries (same sources, same build settings; only the build
                # folder's paths inside them differ). They are interchangeable,
                # so the first build's copy serves every program; two libraries
                # of any other origin with one name are still a mistake.
                if str(libs[leaf]).startswith(bw_build_trees) and str(real).startswith(bw_build_trees):
                    continue
                raise SystemExit("two different files are called %s: %s and %s" % (leaf, libs[leaf], real))
            libs.setdefault(leaf, real)

    # When the parts of this build were written, read before anything is copied or rewritten: the
    # programs, and the libraries built inside this repository (not Homebrew's).
    lib_times = [int(Path(real).stat().st_mtime) for real in libs.values() if str(real).startswith(own_roots)]
    newest_lib = max(lib_times) if lib_times else int(exe.stat().st_mtime)
    artifact_time = max([int(b.stat().st_mtime) for b, _n in binaries] + [newest_lib])

    out = Path(args.out).resolve()
    work = out / (".building-%d" % os.getpid())
    app = work / (NAME + ".app")
    contents = app / "Contents"
    for sub in ("MacOS", "Frameworks", "Resources"):
        (contents / sub).mkdir(parents=True)

    for binary, name in binaries:
        shutil.copy2(binary, contents / "MacOS" / name)
    for leaf, real in sorted(libs.items()):
        shutil.copy2(real, contents / "Frameworks" / leaf)
    # unshield's libraries ride with the game's libraries (its own, and the OpenSSL it
    # loads); the program itself is placed below, in Helpers.
    unshield_program, unshield_leaf, unshield_lib = unshield_files()
    for leaf, real in sorted(closure(unshield_program).items()):
        if leaf in libs and libs[leaf] != real:
            raise SystemExit("two different files are called %s: %s and %s" % (leaf, libs[leaf], real))
        shutil.copy2(real, contents / "Frameworks" / leaf)
    for p in list((contents / "Frameworks").iterdir()) + [contents / "MacOS" / name for _b, name in binaries]:
        os.chmod(p, 0o755)

    if args.release:
        licence_problems = ffmpeg_licence_problems(contents / "Frameworks")
        if licence_problems:
            raise SystemExit("this build cannot go to other people:\n  " + "\n  ".join(licence_problems)
                             + "\nBuild FFmpeg without --enable-gpl and without GPL libraries "
                               "and pass its folder with --ffmpeg-dir.")
        # The linker leaves a debug map in the symbol table of each program and library it makes:
        # the path of every object file it was made from. In a copy for other people those paths
        # are the folders of the Mac that built it. Homebrew's libraries carry none.
        for leaf, real in sorted(libs.items()):
            if str(real).startswith(own_roots):
                strip_debug_map(contents / "Frameworks" / leaf)
        for _binary, name in binaries:
            strip_debug_map(contents / "MacOS" / name)

    for p in sorted((contents / "Frameworks").iterdir()):
        rewrite(p, False)
    for _binary, name in binaries:
        rewrite(contents / "MacOS" / name, True)

    # The front door is the bundle's main executable: a compiled program, so macOS lets it
    # ask for the player's disc. It hands over to the launcher script beside it once the
    # game is set up (and answers the test switches through it, as before).
    run("/usr/bin/swiftc", "-O", "-parse-as-library", "-target", "arm64-apple-macos13.0",
        FRONTDOOR_SOURCE, "-o", contents / "MacOS" / LAUNCHER_NAME)
    # The launcher script goes in Resources, not MacOS: the bundle seal covers it there,
    # and a loose script in MacOS makes codesign refuse the bundle.
    shutil.copy2(HERE / "launcher.sh", contents / "Resources" / (LAUNCHER_SCRIPT_NAME + ".sh"))
    os.chmod(contents / "Resources" / (LAUNCHER_SCRIPT_NAME + ".sh"), 0o755)
    manifest_names = ["game-manifest.json", "game-manifest-142.json"]
    if INCLUDE_CI:
        manifest_names.append("game-manifest-ci.json")
    for manifest_name in manifest_names:
        shutil.copy2(HERE / manifest_name, contents / "Resources" / manifest_name)

    # The control pictures drawn for the port, only the two files of each set (the sizes are checked
    # here and again in the finished app).
    pictures = contents / "Resources" / "control-pictures"
    for set_name in CONTROL_PICTURE_SETS:
        (pictures / set_name).mkdir(parents=True)
        for leaf, size in CONTROL_PICTURE_FILES:
            src = CONTROL_PICTURES_SOURCE / set_name / leaf
            if not src.is_file() or src.stat().st_size != size:
                raise SystemExit("%s is missing or is not %d bytes (the control pictures of the %s set)" % (src, size, set_name))
            shutil.copy2(src, pictures / set_name / leaf)

    # What the front door makes each version's game program with at set-up. Neither the
    # 1.00 kit nor the Fan Patch 1.42 kit holds a program file of the game: each holds only
    # patches that turn the player's own program files into the ones its build runs (see
    # FROM_PLAYER_KITS). The program files the patches are made from, and the build's own, are
    # taken from the folder that version's build was lifted from (BW_PROGRAM_DIR,
    # BW_PROGRAM_DIR_142 and BW_PROGRAM_DIR_CI name another) and checked against its manifest;
    # they are build inputs of this Mac, never files of this repository, and never in the app.
    import json
    kits = [
        ("game-manifest.json", "ProgramKit",
         Path(os.environ.get("BW_PROGRAM_DIR") or REPO / "bw1-decomp/orig/BW1W100")),
        ("game-manifest-142.json", "ProgramKit-142",
         Path(os.environ.get("BW_PROGRAM_DIR_142") or REPO / "toolkit-trial/bw-1.42")),
    ]
    if INCLUDE_CI:
        kits.append(("game-manifest-ci.json", "ProgramKit-CI",
                     Path(os.environ.get("BW_PROGRAM_DIR_CI") or REPO / "bw1-decomp/orig/BW1WCI")))
    for manifest_name, kit_name, program_dir in kits:
        manifest = json.loads((HERE / manifest_name).read_text())
        kit = contents / "Resources" / kit_name
        kit.mkdir()
        for entry in manifest.get("program", []):
            dest = entry["dest"]
            leaf = dest.rsplit("/", 1)[-1]
            # These kits hold no program file of the game: the front door takes the player's
            # program files as they are when they are the build's, and makes the others (the
            # executable always) with the patches written here.
            cands = [program_dir / leaf, program_dir / dest,
                     REPO / "native/run/game" / dest]
            src = next((c for c in cands if c.is_file()), None)
            if kit_name in FROM_PLAYER_KITS and leaf.lower() != "runblack.exe" and not program_sources(kit_name, leaf):
                if src is not None and sha256(src) == entry["sha256"]:
                    ORIGINAL_PROGRAM_FILES.append(src)  # no patch, but still a file the download must not hold
                continue
            if src is None:
                raise SystemExit("the program file for %s was not found in %s; set the BW_PROGRAM_DIR "
                                 "variables to the folders the builds were lifted from" % (dest, program_dir))
            if sha256(src) != entry["sha256"] or src.stat().st_size != entry["size"]:
                raise SystemExit("%s is not the program file %s names for %s" % (src, manifest_name, dest))
            ORIGINAL_PROGRAM_FILES.append(src)
            if kit_name in FROM_PLAYER_KITS:
                pressings = write_program_patches(kit_name, leaf, src, kit)
                if pressings:
                    print("%s: %s patches for %d pressing(s): %s"
                          % (kit_name, leaf, len(pressings), ", ".join(p[:12] for p in pressings)))
            else:
                shutil.copy2(src, kit / leaf)

    helpers = contents / "Helpers"
    helpers.mkdir()
    bundled_unshield = helpers / "unshield"
    shutil.copy2(unshield_program, bundled_unshield)
    os.chmod(bundled_unshield, 0o755)
    tool_args = ["/usr/bin/install_name_tool"]
    for rp in sorted(set(rpaths(bundled_unshield))):
        tool_args += ["-delete_rpath", rp]
    tool_args += ["-add_rpath", "@executable_path/../Frameworks", str(bundled_unshield)]
    run(*tool_args)

    make_icon(contents / "Resources" / (ICON_NAME + ".icns"))

    bw_rev, bw_branch, bw_dirty = tree_state(build_tree)
    sw_rev, sw_branch, sw_dirty = tree_state(swarc_tree)
    build_id = "%s%s" % (bw_rev, "+" if bw_dirty or sw_dirty else "")
    info = [
        "built %s" % time.strftime("%Y-%m-%d %H:%M:%S"),
        "bw-native %s (%s), %s" % (bw_rev, bw_branch, "uncommitted changes in %d files" % bw_dirty if bw_dirty else "clean"),
        "swarc %s (%s), %s" % (sw_rev, sw_branch, "uncommitted changes in %d files" % sw_dirty if sw_dirty else "clean"),
        *["%s sha256 %s (as built, before the library paths were rewritten)" % (name, sha256(binary))
          for binary, name in binaries],
        "bw_native file written %s; newest library of the build written %s"
        % (time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(exe.stat().st_mtime)),
           time.strftime("%H:%M:%S", time.localtime(newest_lib))),
        "libraries bundled: %d" % len(libs),
        "versions: Black & White 1.00 and Fan Patch 1.42 (a 1.10/1.20 copy plays through the 1.42 build)%s; which one runs follows GAME_VERSION in the player's settings"
        % (" and Creature Isle over the base game" if INCLUDE_CI else ""),
        "first start: the front door (compiled) offers to add the player's own copy of the game (disc, disc folder or installed copy, any version); each version's program is made at set-up from the player's own copy (its program files as they are when they are the build's, the others, the executable always, with the bundled patches); the app holds no program file of the game; unshield is bundled",
        "defaults: %s" % ("release (no game folder or disc copy named)" if args.release
                          else "this Mac's game folder and disc copy"),
        "updates: %s" % ("release %s, looks at github.com/%s, key %s" % (release_ver, UPDATE_REPOSITORY, key_fingerprint(plist_settings["BWUpdatePublicKey"]))
                         if release_ver else "no release number, so the Settings app cannot update this copy"),
    ] + stale_notes(artifact_time, [build_tree, swarc_tree])
    (contents / "Resources" / "BUILD-INFO.txt").write_text("\n".join(info) + "\n")

    defaults = []
    # No program pin is baked in: which program the runtime insists on follows the
    # version the player's set-up recorded (GAME_VERSION in settings.conf), and the
    # launcher carries each version's value.
    if not args.release and game_dir.is_dir():
        defaults.append("GAME_DIR=%s" % game_dir)
    if not args.release and disc_dir.is_dir():
        defaults.append("DISC_DIR=%s" % disc_dir)
    (contents / "Resources" / "defaults.conf").write_text(
        "# Where this Mac's game files were when the app was built. The player's settings.conf wins.\n"
        + "\n".join(defaults) + "\n")

    plist = {
        "CFBundleName": NAME,
        "CFBundleDisplayName": NAME,
        "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleExecutable": LAUNCHER_NAME,
        "CFBundleIconFile": ICON_NAME,
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "1.00 native",
        "CFBundleVersion": build_id,
        "LSMinimumSystemVersion": "27.0",
        "LSApplicationCategoryType": "public.app-category.games",
        "LSSupportsGameMode": True,
        "NSHighResolutionCapable": True,
        "NSSupportsAutomaticGraphicsSwitching": True,
    }
    plist.update(plist_both)
    with open(contents / "Info.plist", "wb") as f:
        plistlib.dump(plist, f)

    # The Settings program rides inside the game as well (in Helpers, like unshield): the game's own
    # Options screen runs it to list and to apply the Screen and Resolution choices, and a player who
    # moves the game app on its own, or whose copy macOS runs from a read-only place, must still get
    # those rows. It is built here, before the game app is sealed; the Settings app beside the game
    # (for changing settings before the game starts) is made from the same build.
    settings_app = build_settings_app(work, contents / "Resources" / (ICON_NAME + ".icns"), build_id,
                                      {**plist_both, **plist_settings})
    bundled_settings = helpers / SETTINGS_EXECUTABLE
    shutil.copy2(settings_app / "Contents" / "MacOS" / SETTINGS_EXECUTABLE, bundled_settings)
    os.chmod(bundled_settings, 0o755)

    for p in sorted((contents / "Frameworks").iterdir()):
        sign(p)
    sign(contents / "Helpers" / "unshield")
    sign(bundled_settings)
    sign(contents / "MacOS" / LAUNCHER_NAME)
    for _binary, name in binaries:
        sign(contents / "MacOS" / name)
    sign(app)

    private = private_paths(build_tree, swarc_tree)
    problems = verify(app, libs, args.release, private)
    problems += verify_settings(settings_app, args.release)
    problems += verify_game_release(app, release_ver)
    if args.release:
        problems += release_path_problems(settings_app, private)
    if problems:
        shutil.rmtree(work, ignore_errors=True)
        print("the app was not built:")
        for p in problems:
            print("  -", p)
        raise SystemExit(1)

    final = out / (NAME + ".app")
    if final.exists():
        shutil.rmtree(final)
    app.rename(final)
    settings_final = out / (SETTINGS_NAME + ".app")
    if settings_final.exists():
        shutil.rmtree(settings_final)
    settings_app.rename(settings_final)
    shutil.rmtree(work, ignore_errors=True)
    size = sum(f.stat().st_size for f in final.rglob("*") if f.is_file()) / 2**20
    print("built %s (%.0f MiB, %d libraries, %s)" % (final, size, len(libs), build_id))
    print("built %s" % settings_final)
    for line in info:
        print("  " + line)

    if args.install:
        install(final, settings_final)


def install(built, built_settings):
    """Copy the built apps to ~/Applications, unless the copy there is running."""
    INSTALL_DIR.mkdir(exist_ok=True)
    pairs = [(built, INSTALL_DIR / (NAME + ".app"), "Contents/MacOS/bw_native"),
             (built_settings, INSTALL_DIR / (SETTINGS_NAME + ".app"), "Contents/MacOS/" + SETTINGS_EXECUTABLE)]
    for _, target, program in pairs:
        if run("/usr/bin/pgrep", "-f", "%s/%s" % (target, program), check=False).stdout.split():
            raise SystemExit("not installed: %s is running; quit it and run this again" % target)
    for source, target, _ in pairs:
        if target.exists():
            shutil.rmtree(target)
        run("/usr/bin/ditto", source, target)
        r = run("/usr/bin/codesign", "--verify", "--deep", "--strict", target, check=False)
        if r.returncode != 0:
            raise SystemExit("installed copy fails codesign --verify: " + (r.stderr or r.stdout).strip())
        print("installed %s" % target)


# Creature Isle is bundled only when BW_INCLUDE_CI=1: its build does not
# start reliably yet, and the front door refuses the expansion either way.
INCLUDE_CI = os.environ.get("BW_INCLUDE_CI", "0") == "1"

BINARY_NAMES = ("bw_native", "bw_native_142") + (("bw_native_ci",) if INCLUDE_CI else ())
# (manifest in Resources, the program kit beside it, content files it must list)
# Kits that carry no program file of the game, only patches that turn the player's own program
# files (from the disc's installer or an installed copy) into the build's: the executable
# always, and any other program file a copy has in a form of its own. Both versions work this
# way: the 1.00 kit starts from the discs' files, the Fan Patch 1.42 kit from an installed 1.20
# copy's and from the Fan Patch's own.
FROM_PLAYER_KITS = ("ProgramKit", "ProgramKit-142")
# One patch per pressing and file, named by the file and the first twelve hex digits of the
# pressing's form of it: runblack.exe.<sha12>.bwpatch, lhlogr.dll.<sha12>.bwpatch. The front door
# picks the one made for the file in the player's copy.
PATCH_GLOB = "*.bwpatch"
# The runblack.exe of the English (US) 1.00 disc, as the disc has it: the pressing the app was first
# checked with (in data1.cab, and in a copy installed from it). It must be among the 1.00 patch sources.
DISC_EXE_SHA256 = "b1163b44f4e6c5e64d81d5fcce95dea8efdc587ad52910df4d4942e01dbfb3d1"
DISC_EXE = Path(os.environ.get("BW_DISC_EXE") or REPO / "bw-game/runblack.exe")
# The runblack.exe of a copy updated to 1.20, as the official update leaves it in an installed copy:
# the starting point of the patch such a copy needs to reach Fan Patch 1.42. It must be among the
# 1.42 patch sources.
INSTALL_EXE_SHA256 = "8b950ab537e77b32c22affea8d2e3dc6e8e62155d9f68a6a82d2a1114c4775ca"
# The other forms of the program files the app supports, one folder each (outside version control)
# under BW_PRESSINGS_DIR (default native/app/pressings) for the 1.00 kit: a pressing's program files
# under their own names (runblack.exe, LHLogR.dll, ...), as they come from its disc. A file that is
# already the build's needs no patch and is skipped. The Fan Patch 1.42 kit has a folder of its own,
# BW_PRESSINGS_DIR_142 (default native/app/pressings-142), with one folder per form: an installed 1.20
# copy, each version of the Fan Patch's executable, and the discs' LHLogR.dll (an installed copy lacks
# that file; the Fan Patch brings it).
PRESSINGS_DIR = Path(os.environ.get("BW_PRESSINGS_DIR") or HERE / "pressings")
PRESSINGS_DIR_142 = Path(os.environ.get("BW_PRESSINGS_DIR_142") or HERE / "pressings-142")
# The patch source each kit must have for its executable, and how a builder supplies it.
REQUIRED_SOURCE = {
    "ProgramKit": ("English (US) disc's runblack.exe", DISC_EXE_SHA256,
                   "BW_DISC_EXE to it (it is in the disc's data1.cab, Program Files)"),
    "ProgramKit-142": ("installed 1.20 copy's runblack.exe", INSTALL_EXE_SHA256,
                       "BW_PRESSINGS_DIR_142 to a folder that holds it, in a folder of its own"),
}
# Every program file of the game the build reads (the builds' own and each patch's starting point),
# for the check that the finished app holds none of them (no_program_files.py).
ORIGINAL_PROGRAM_FILES = []


def patch_name(leaf, source_sha256):
    return "%s.%s.bwpatch" % (leaf, source_sha256[:12])


def program_sources(kit_name, leaf):
    """The patch sources for one program file of a kit: every pressing's own form of it."""
    if kit_name == "ProgramKit":
        sources, folder = ([DISC_EXE] if leaf.lower() == "runblack.exe" else []), PRESSINGS_DIR
    else:
        sources, folder = [], PRESSINGS_DIR_142
    if folder.is_dir():
        for pressing in sorted(p for p in folder.iterdir() if p.is_dir()):
            sources += sorted(f for f in pressing.iterdir() if f.is_file() and f.name.lower() == leaf.lower())
    return sources


def write_program_patches(kit_name, leaf, target, kit):
    """Write one patch per pressing whose form of this program file is not the build's (target)."""
    target_bytes = Path(target).read_bytes()
    made = set()
    for src in program_sources(kit_name, leaf):
        if not src.is_file():
            continue
        ORIGINAL_PROGRAM_FILES.append(src)
        digest = sha256(src)
        if digest in made or digest == sha256(target):
            continue
        data = src.read_bytes()
        if not data.startswith(b"MZ"):
            raise SystemExit("%s is not a Windows program; only a pressing's own program files belong "
                             "among the patch sources" % src)
        (kit / patch_name(leaf, digest)).write_bytes(program_patch.make(data, target_bytes))
        made.add(digest)
    if leaf.lower() == "runblack.exe":
        what, wanted, how = REQUIRED_SOURCE[kit_name]
        if wanted not in made:
            raise SystemExit("the %s (sha256 %s...) was not found among the patch sources of %s; set %s"
                             % (what, wanted[:12], kit_name, how))
    return sorted(made)


MANIFESTS = (("game-manifest.json", "ProgramKit", 1063),
             ("game-manifest-142.json", "ProgramKit-142", 1063)) + \
            ((("game-manifest-ci.json", "ProgramKit-CI", None),) if INCLUDE_CI else ())


def verify(app, libs, release=False, private=()):
    problems = []
    contents = app / "Contents"
    frameworks = contents / "Frameworks"
    images = sorted(frameworks.iterdir()) + [contents / "MacOS" / name for name in BINARY_NAMES]
    bundled = set(p.name for p in frameworks.iterdir())

    r = run("/usr/bin/codesign", "--verify", "--deep", "--strict", app, check=False)
    if r.returncode != 0:
        problems.append("codesign --verify failed: " + (r.stderr or r.stdout).strip())

    # The icon: Info.plist names it, the file is there, and it unpacks to the ten pictures.
    icon = contents / "Resources" / (ICON_NAME + ".icns")
    named = plistlib.loads((contents / "Info.plist").read_bytes()).get("CFBundleIconFile")
    if named != ICON_NAME or not icon.is_file():
        problems.append("the icon: Info.plist names %r (wanted %r) and %s %s"
                        % (named, ICON_NAME, icon.name, "exists" if icon.is_file() else "is missing"))
    else:
        with tempfile.TemporaryDirectory(prefix="bw-icon-check-") as tmp:
            unpacked = Path(tmp) / "check.iconset"
            r = run("/usr/bin/iconutil", "--convert", "iconset", "--output", unpacked, icon, check=False)
            found = sorted(p.name for p in unpacked.glob("*.png"))
            if r.returncode != 0 or found != sorted(ICON_PICTURES):
                problems.append("%s does not unpack to the ten pictures of an icon (iconutil exit %d, found %s)"
                                % (icon.name, r.returncode, found))

    for image in images:
        for dep in otool_deps(image):
            if is_system(dep):
                continue
            if not dep.startswith("@rpath/") or dep[len("@rpath/"):] not in bundled:
                problems.append("%s loads %s, which is not a system library or one bundled in the app" % (image.name, dep))
        allowed = ["@executable_path/../Frameworks"] if image.name in BINARY_NAMES else ["@loader_path"]
        if sorted(rpaths(image)) != allowed:
            problems.append("%s has run-paths %s, wanted %s" % (image.name, rpaths(image), allowed))

    # Each program must start from inside the app: dyld resolves every library it names before
    # main() runs, and the checks above leave it no way to find one outside the app.
    for name in BINARY_NAMES:
        p = subprocess.run([str(contents / "MacOS" / name), "--help"], capture_output=True, text=True, timeout=60)
        if p.returncode != 0 or "usage: bw_native" not in p.stderr:
            problems.append("%s --help from inside the app: exit %s, no usage line (stderr starts: %r)"
                            % (name, p.returncode, p.stderr[:200]))

    # The front door: a compiled main executable that loads nothing but system libraries,
    # the launcher script beside it, the manifest in Resources, and its own checks passing
    # from inside the bundle (against a scratch support folder, never the player's own).
    frontdoor = contents / "MacOS" / LAUNCHER_NAME
    if not frontdoor.is_file():
        problems.append("the front door (%s) is missing" % LAUNCHER_NAME)
    else:
        for dep in otool_deps(frontdoor):
            if not is_system(dep):
                problems.append("the front door loads %s, which is not a system library" % dep)
        with tempfile.TemporaryDirectory(prefix="bw-frontdoor-check-") as tmp:
            env = dict(os.environ, BW_APP_SUPPORT_DIR=tmp)
            p = subprocess.run([str(frontdoor), "--selftest"], capture_output=True, text=True, timeout=120, env=env)
            if p.returncode != 0 or "all checks passed" not in p.stdout:
                problems.append("the front door --selftest from inside the app: exit %s\n%s%s"
                                % (p.returncode, p.stdout[-600:], p.stderr[-300:]))
    if not (contents / "Resources" / (LAUNCHER_SCRIPT_NAME + ".sh")).is_file():
        problems.append("the launcher script (%s.sh) is missing from Resources" % LAUNCHER_SCRIPT_NAME)
    pictures = contents / "Resources" / "control-pictures"
    for set_name in CONTROL_PICTURE_SETS:
        for leaf, size in CONTROL_PICTURE_FILES:
            path = pictures / set_name / leaf
            if not path.is_file() or path.stat().st_size != size:
                problems.append("the control pictures of the %s set: %s is missing or is not %d bytes" % (set_name, leaf, size))
    extra = sorted(p.name for p in pictures.iterdir() if p.name not in CONTROL_PICTURE_SETS) if pictures.is_dir() else []
    if extra:
        problems.append("Resources/control-pictures holds more than the three sets: %s" % ", ".join(extra))
    import json
    for manifest_name, kit_name, want_files in MANIFESTS:
        manifest_path = contents / "Resources" / manifest_name
        if not manifest_path.is_file():
            problems.append("%s is missing from Resources" % manifest_name)
            continue
        manifest = json.loads(manifest_path.read_text())
        files = manifest.get("files", [])
        if manifest.get("format") != 2 or len(manifest.get("program", [])) != 5 \
                or (want_files is not None and len(files) != want_files) or not files:
            problems.append("%s does not list its content files and 5 program files" % manifest_name)
        kit = contents / "Resources" / kit_name
        if kit_name in FROM_PLAYER_KITS:
            # Only the patch: no program file of the game may be in this kit.
            carried = sorted(p.name for p in kit.iterdir()) if kit.is_dir() else []
            patches = sorted(p.name for p in kit.glob(PATCH_GLOB))
            if not patches or carried != patches:
                problems.append("the program kit %s must hold only program patches (it holds %s)" % (kit_name, carried))
                continue
            program = {e["dest"].rsplit("/", 1)[-1]: e for e in manifest.get("program", [])}
            sources = set()
            for name in patches:
                header = program_patch.read_header((kit / name).read_bytes())[0]
                leaf = name.split(".bwpatch")[0].rsplit(".", 1)[0]
                if leaf == "runblack.exe":
                    sources.add(header.get("source_sha256"))
                entry = program.get(leaf)
                if entry is None or header.get("target_sha256") != entry["sha256"] \
                        or name != patch_name(leaf, header.get("source_sha256", "")):
                    problems.append("%s in %s does not turn its pressing's %s into the one %s names"
                                    % (name, kit_name, leaf, manifest_name))
            what, wanted, _how = REQUIRED_SOURCE[kit_name]
            if wanted not in sources:
                problems.append("the program kit %s has no patch for the %s" % (kit_name, what))
            continue
        for entry in manifest.get("program", []):
            leaf = entry["dest"].rsplit("/", 1)[-1]
            if not (kit / leaf).is_file():
                problems.append("the program kit %s has no %s" % (kit_name, leaf))

    # unshield must run from inside the app (its library found through its own run-path).
    unshield = contents / "Helpers" / "unshield"
    if not unshield.is_file():
        problems.append("unshield is missing from Helpers")
    else:
        p = subprocess.run([str(unshield), "-V"], capture_output=True, text=True, timeout=60)
        if p.returncode != 0 or "Unshield version" not in p.stdout:
            problems.append("unshield from inside the app: exit %s (stdout starts: %r)" % (p.returncode, p.stdout[:120]))

    # The Settings program inside the app is what the launcher looks for first, so the game's Options
    # screen has its Screen and Resolution rows wherever the app is put. It must load nothing but
    # system libraries and, run from there against a scratch support folder (never the player's own),
    # print the list the launcher hands to the game: the screens, the sizes and the current choices.
    bundled_settings = contents / "Helpers" / SETTINGS_EXECUTABLE
    if not bundled_settings.is_file():
        problems.append("the Settings program is missing from Helpers")
    else:
        for dep in otool_deps(bundled_settings):
            if not is_system(dep):
                problems.append("the Settings program in Helpers loads %s, which is not a system library" % dep)
        with tempfile.TemporaryDirectory(prefix="bw-settings-helper-check-") as tmp:
            env = dict(os.environ, BW_APP_SUPPORT_DIR=tmp)
            p = subprocess.run([str(bundled_settings), "--game-menu"], capture_output=True, text=True,
                               timeout=60, env=env)
            kinds = {line.split("\t", 1)[0] for line in p.stdout.splitlines() if line}
            if p.returncode != 0 or not {"screen", "resolution", "current"} <= kinds:
                problems.append("the Settings program in Helpers: --game-menu exit %s, no list "
                                "(stdout starts: %r)" % (p.returncode, p.stdout[:120]))

    # A release names no folder of the Mac it was built on, so its first start is always
    # the add-your-disc step, and no file in it says where it was made.
    if release:
        defaults = (contents / "Resources" / "defaults.conf").read_text()
        if "GAME_DIR=" in defaults or "DISC_DIR=" in defaults:
            problems.append("a release defaults.conf names a game folder or disc copy of this Mac")
        problems += release_path_problems(app, private)
        problems += original_program_problems(app)
    return problems


def original_program_problems(app):
    """A release holds no program file of the game: none of the files it was built from or patches, no
    Windows program of any kind, no run of 512 bytes taken from one (no_program_files.py explains each test).
    The programs the build was made from are read from where the packager found them."""
    import no_program_files
    originals = [p for p in ORIGINAL_PROGRAM_FILES if Path(p).is_file()]
    originals += [p for p in (DISC_EXE, PRESSINGS_DIR, PRESSINGS_DIR_142) if Path(p).exists()]
    if not originals:
        return ["the check for program files of the game had none to look for"]
    manifests = sorted(str(p) for p in (app / "Contents" / "Resources").glob("game-manifest*.json"))
    found, summary = no_program_files.check(app, originals, manifests)
    print("no program file of the game in the app: %d files (%.0f MiB) against %d originals, %d finding(s), %.0f s"
          % (summary["files"], summary["bytes"] / 2**20, summary["originals"], len(found), summary["seconds"]))
    return ["the app holds a program file of the game: " + p for p in found]


def release_path_problems(app, private):
    """What a release says about the Mac it was built on: one line per file that names its folders."""
    return ["a release names a folder of the Mac it was built on: %s holds %s" % (path.relative_to(app.parent), folder)
            for path, folder in files_naming(private, app)]


if __name__ == "__main__":
    main()
