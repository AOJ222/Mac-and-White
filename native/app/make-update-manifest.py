#!/usr/bin/env python3
"""Makes and signs the update manifest of a release (update.json and update.json.sig) from its zip.

    python3 native/app/make-update-manifest.py ZIP --out DIR
            [--version X.Y.Z] [--released YYYY-MM-DD] [--notes-file FILE]
            [--key FILE] [--trusted-key-file FILE] [--sign-tool PATH] [--also-check-with SETTINGS_APP ...] [--force]

The Settings app's Updates section (settings/BlackWhiteSettings.swift) installs an update only when the
newest release carries two extra files besides its zip: update.json, which names the zip, its size and its
SHA-256, and update.json.sig, an Ed25519 signature of those exact bytes made with the key whose public
half is built into the apps (update-public-key.txt). This makes both from the finished zip, so the
numbers in the manifest are the zip's own, and then asks the Settings app that is in the zip whether it
would accept the result:

  1. The zip's name, size and SHA-256 are taken from the file as it will be uploaded.
  2. The zip is unpacked in a scratch folder and both apps are read: their identifiers, the release
     number they were built as (--version must agree, or is taken from them), the macOS they need and,
     in the Settings app, the key and the releases page it looks at (the key must be the one in
     update-public-key.txt and the one the signing key file makes).
  3. update.json is written (the same text every time for the same inputs) and signed.
  4. Checks, none of which is skipped: update-sign verifies the signature; the Settings app in the zip
     (--update-verify) says the signature is valid under the key it has and reads the same zip name, size
     and SHA-256 back; and it unpacks the zip the way an update does and checks the apps in it
     (--update-inspect). --also-check-with runs the last two with the Settings app of an earlier release
     as well: that is the app that will have to accept this one.

Nothing is uploaded and nothing outside --out and a scratch folder is touched. The private key is read by
update-sign only and is never printed; a key file inside a git work tree is refused (by this and by update-sign). Build update-sign by hand with
    swiftc -O native/app/update-sign.swift -o update-sign
or let this script do it (into the scratch folder) when --sign-tool is not given.
"""
import argparse
import datetime
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
import importlib.util  # noqa: E402

_spec = importlib.util.spec_from_file_location("build_app", HERE / "build-app.py")
build_app = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(build_app)  # constants and helpers only: build-app.py runs nothing on import

PRODUCT = "black-and-white-macos"
SCHEMA = 1
APPS = (("Black & White.app", "local.blackandwhite.native"),
        ("Black & White Settings.app", "local.blackandwhite.native.settings"))
SETTINGS_EXE = "BlackWhiteSettings"
ZIP_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,98}\.zip")
NOTES_LIMIT = 4000
DEFAULT_KEY = Path.home() / ".bw-port" / "update-signing-key"


def die(message):
    print("make-update-manifest: " + message, file=sys.stderr)
    raise SystemExit(1)


def run(*args, check=True, env=None):
    p = subprocess.run([str(a) for a in args], capture_output=True, text=True, env=env)
    if check and p.returncode != 0:
        die("%s failed (exit %d):\n%s%s" % (args[0], p.returncode, p.stdout[-800:], p.stderr[-800:]))
    return p


def clean_env():
    """The environment a check runs in: nothing that points the Settings app at a test feed."""
    return {k: v for k, v in os.environ.items() if not k.startswith("BW_UPDATE_")}


def git_work_tree(path):
    """The git work tree a file is in (a folder above it holds a .git), or None."""
    folder = Path(path).resolve().parent
    for candidate in (folder, *folder.parents):
        if (candidate / ".git").exists():
            return candidate
    return None


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def number_tuple(text):
    return tuple(int(x) for x in text.split("."))


def read_plist(app):
    path = app / "Contents" / "Info.plist"
    if not path.is_file():
        die("%s has no Info.plist" % app.name)
    return plistlib.loads(path.read_bytes())


def kv(output):
    return dict(line.split("=", 1) for line in output.splitlines() if "=" in line)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[1], formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("zip", help="the release's zip, as it will be uploaded")
    ap.add_argument("--out", required=True, help="where update.json and update.json.sig are written")
    ap.add_argument("--version", help="the release number (read from the apps in the zip when not given)")
    ap.add_argument("--released", help="the release date, YYYY-MM-DD (today when not given)")
    ap.add_argument("--notes-file", help="plain text shown under \"What's new\" (at most %d characters)" % NOTES_LIMIT)
    ap.add_argument("--key", default=str(DEFAULT_KEY), help="the signing key file (default %s)" % DEFAULT_KEY)
    ap.add_argument("--trusted-key-file", help="the file holding the public key the apps must carry (default: "
                                                "update-public-key.txt; another one is for tests)")
    ap.add_argument("--sign-tool", help="a built update-sign (built here from update-sign.swift when not given)")
    ap.add_argument("--also-check-with", action="append", default=[], metavar="SETTINGS_APP",
                    help="also have this Settings app (an earlier release's) check the signature and the zip")
    ap.add_argument("--force", action="store_true", help="replace update.json and update.json.sig in --out")
    args = ap.parse_args()

    zip_path = Path(args.zip).resolve()
    if not zip_path.is_file():
        die("%s is not a file" % zip_path)
    if not ZIP_NAME.fullmatch(zip_path.name) or ".." in zip_path.name:
        die("the zip's name %r is not a plain file name (letters, digits, dot, dash, underscore; ends .zip)" % zip_path.name)
    out = Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    manifest_path, sig_path = out / "update.json", out / "update.json.sig"
    if (manifest_path.exists() or sig_path.exists()) and not args.force:
        die("%s or %s is already there (--force replaces them)" % (manifest_path.name, sig_path.name))
    key_path = Path(args.key)
    if not key_path.is_file():
        die("the signing key %s is missing" % key_path)
    tree = git_work_tree(key_path)
    if tree:
        die("the signing key %s is inside a git work tree (%s). A private key must never be in a repository: "
            "keep it in a folder outside every one, for example ~/.bw-port." % (key_path, tree))
    notes = ""
    if args.notes_file:
        notes = Path(args.notes_file).read_text().strip()
        if len(notes) > NOTES_LIMIT:
            die("the notes are %d characters; the limit is %d" % (len(notes), NOTES_LIMIT))
    released = args.released or datetime.date.today().isoformat()
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", released):
        die("--released must be YYYY-MM-DD")

    scratch = Path(tempfile.mkdtemp(prefix="bw-update-manifest."))
    try:
        # the signing tool
        if args.sign_tool:
            tool = Path(args.sign_tool)
        else:
            tool = scratch / "update-sign"
            run("/usr/bin/swiftc", "-O", HERE / "update-sign.swift", "-o", tool)
        pub = kv(run(tool, "public", key_path).stdout)
        trusted = build_app.read_update_key(args.trusted_key_file)
        if pub.get("public") != trusted:
            die("the signing key %s makes the public key %s, but the key the apps should trust is %s: they would "
                "not trust what this signs" % (key_path, pub.get("public"), trusted))

        # the zip, read as it will be uploaded
        size, digest = zip_path.stat().st_size, sha256_of(zip_path)
        names = run("/usr/bin/zipinfo", "-1", zip_path).stdout.splitlines()
        bad = [n for n in names if n.startswith("/") or ".." in n.split("/") or "\\" in n]
        if bad:
            die("the zip has entries that leave their folder: %s" % bad[:3])
        unpacked = scratch / "unpacked"
        unpacked.mkdir()
        run("/usr/bin/ditto", "-x", "-k", zip_path, unpacked)
        plists = {}
        for name, ident in APPS:
            app = unpacked / name
            if not app.is_dir():
                die("%s is not in the zip" % name)
            plist = read_plist(app)
            if plist.get("CFBundleIdentifier") != ident:
                die("%s has identifier %r, not %s" % (name, plist.get("CFBundleIdentifier"), ident))
            plists[name] = plist
        versions = {n: p.get("BWReleaseVersion") for n, p in plists.items()}
        if len(set(versions.values())) != 1 or None in versions.values():
            die("the apps in the zip do not carry one release number: %s (build with --release-version)" % versions)
        version = next(iter(versions.values()))
        if not build_app.valid_release_number(version):
            die("%r is not a release number" % version)
        if args.version and number_tuple(args.version) != number_tuple(version):
            die("--version %s, but the apps in the zip are %s" % (args.version, version))
        settings_plist = plists[APPS[1][0]]
        if settings_plist.get("BWUpdatePublicKey") != trusted:
            die("the Settings app in the zip trusts a different key than the one it should (%s)" % trusted)
        if settings_plist.get("BWUpdateRepository") != build_app.UPDATE_REPOSITORY:
            die("the Settings app in the zip looks at %r, not %s" % (settings_plist.get("BWUpdateRepository"), build_app.UPDATE_REPOSITORY))
        needs = [p["LSMinimumSystemVersion"] for p in plists.values() if p.get("LSMinimumSystemVersion")]
        minimum = max(needs, key=number_tuple) if needs else None
        expected_name = "Black-and-White-macOS-v%s.zip" % version
        if not zip_path.name.startswith(expected_name[:-4]):
            print("note: the zip is named %s; the usual name for %s is %s" % (zip_path.name, version, expected_name))

        manifest = {
            "schema": SCHEMA,
            "product": PRODUCT,
            "version": version,
            "released": released,
            "zip": {"name": zip_path.name, "size": size, "sha256": digest},
            "notes": notes,
        }
        if minimum:
            manifest["minimumSystemVersion"] = minimum
        text = json.dumps(manifest, indent=2, sort_keys=True) + "\n"
        staged_manifest, staged_sig = scratch / "update.json", scratch / "update.json.sig"
        staged_manifest.write_text(text)
        run(tool, "sign", key_path, staged_manifest, staged_sig)

        # the checks
        v = kv(run(tool, "verify", trusted, staged_manifest, staged_sig).stdout)
        if v.get("signature") != "valid":
            die("update-sign does not accept its own signature")
        apps_to_ask = [("the Settings app in the zip", unpacked / APPS[1][0])]
        for extra in args.also_check_with:
            apps_to_ask.append(("the Settings app " + extra, Path(extra)))
        for label, app in apps_to_ask:
            exe = app / "Contents" / "MacOS" / SETTINGS_EXE
            if not exe.is_file():
                die("%s: %s has no program" % (label, app))
            got = run(exe, "--update-verify", staged_manifest, staged_sig, check=False, env=clean_env())
            said = kv(got.stdout)
            if got.returncode != 0 or said.get("signature") != "valid":
                die("%s does not accept the signature:\n%s%s" % (label, got.stdout, got.stderr))
            if (said.get("version"), said.get("zip"), said.get("size"), said.get("sha256")) != (version, zip_path.name, str(size), digest):
                die("%s reads other numbers than were written: %s" % (label, said))
            looked = run(exe, "--update-inspect", zip_path, version, check=False, env=clean_env())
            if looked.returncode != 0 or kv(looked.stdout).get("inspect") != "ok":
                die("%s would refuse the zip:\n%s%s" % (label, looked.stdout, looked.stderr))
            print("ok: %s accepts the signature and the zip" % label)

        shutil.copyfile(staged_manifest, manifest_path)
        shutil.copyfile(staged_sig, sig_path)
        print("version %s, %s, %d bytes, sha256 %s" % (version, zip_path.name, size, digest))
        print("minimum macOS %s, released %s, notes %d characters" % (minimum or "none", released, len(notes)))
        print("signing key fingerprint %s" % pub.get("fingerprint"))
        print("wrote %s (sha256 %s)" % (manifest_path, sha256_of(manifest_path)))
        print("wrote %s (sha256 %s)" % (sig_path, sha256_of(sig_path)))
        print("upload both beside the zip when the release is created; nothing has been uploaded")
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


if __name__ == "__main__":
    main()
