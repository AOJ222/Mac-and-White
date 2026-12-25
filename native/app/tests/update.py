#!/usr/bin/env python3
"""Checks the Updates part of the Settings app (settings/BlackWhiteSettings.swift) end to end, without the
game, without the network and without touching anything of the player's.

    python3 native/app/tests/update.py [--only NAME ...] [--keep] [--list]
    BW_SETTINGS_BIN=/path/to/BlackWhiteSettings   use a Settings program already built (else it is compiled)

What it builds, in a scratch folder:
  * stand-in apps: real bundles (Info.plist with the identifiers and BWReleaseVersion the updater reads,
    a program, a link inside, signed ad hoc), the Settings stand-in holding the real compiled program;
  * a pretend releases page, as a folder (file:) and as a small web server on this Mac, laid out the way
    GitHub's is (releases/latest/download/..., releases/download/vX/...), with knobs to send a redirect,
    an error, a slow or an oversized answer;
  * a key pair of its own (update-sign), so the key the real releases use is never needed.
Each scenario runs the INSTALLED stand-in's Settings program with --update-check / --update and then looks
at the disk: which versions are installed, whether what must not change did not change, where the old apps
went, that nothing was left behind. The player's folders are never used: the Settings app is pointed at
scratch ones (BW_APP_SUPPORT_DIR, BW_APP_LOGS_DIR, BW_SETTINGS_GAME_APP, BW_UPDATE_BACKUP_DIR).
"""
import argparse
import base64
import hashlib
import http.server
import importlib.util
import json
import os
import plistlib
import shutil
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import zipfile
from pathlib import Path
from urllib.parse import urlparse

HERE = Path(__file__).resolve().parent
APP_DIR = HERE.parent
SETTINGS_SOURCE = APP_DIR / "settings" / "BlackWhiteSettings.swift"
SIGN_SOURCE = APP_DIR / "update-sign.swift"
MANIFEST_TOOL = APP_DIR / "make-update-manifest.py"

GAME_NAME, GAME_ID = "Black & White.app", "local.blackandwhite.native"
SET_NAME, SET_ID = "Black & White Settings.app", "local.blackandwhite.native.settings"
SET_EXE = "BlackWhiteSettings"
REPO = "AOJ222/Mac-and-White"
PRODUCT = "black-and-white-macos"

WORK = None
SETTINGS_BIN = None
SIGN_TOOL = None
KEY = KEY2 = None  # (private key file, public key base64)
failures = 0
passes = 0


# ----------------------------------------------------------------------------------------------- reporting
def ok(text):
    global passes
    passes += 1
    print("ok    " + text, flush=True)


def bad(text, wanted=None, got=None):
    global failures
    failures += 1
    print("FAIL  " + text, flush=True)
    if wanted is not None or got is not None:
        print("        wanted: %s\n        got:    %s" % (wanted, got), flush=True)


def check(text, wanted, got):
    if wanted == got:
        ok(text)
    else:
        bad(text, wanted, got)


def truth(text, condition, detail=None):
    if condition:
        ok(text)
    else:
        bad(text, None, detail)


# ------------------------------------------------------------------------------------------------- helpers
def sh(*args, check_rc=True, cwd=None, env=None, timeout=300):
    p = subprocess.run([str(a) for a in args], capture_output=True, text=True, cwd=cwd, env=env, timeout=timeout)
    if check_rc and p.returncode != 0:
        raise RuntimeError("%s failed (%d): %s%s" % (args[0], p.returncode, p.stdout[-600:], p.stderr[-600:]))
    return p


def kv(text):
    out = {}
    for line in text.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out.setdefault(k, v)
    return out


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def tree_hash(path):
    """One hash of everything under `path`: names, file bytes, link targets and file modes."""
    path = Path(path)
    h = hashlib.sha256()
    if not (path.exists() or path.is_symlink()):
        return "absent"
    for root, dirs, files in os.walk(path, followlinks=False):
        dirs.sort()
        for name in sorted(dirs + files):
            full = Path(root) / name
            rel = str(full.relative_to(path))
            h.update(rel.encode() + b"\0")
            if full.is_symlink():
                h.update(b"L" + os.readlink(full).encode())
            elif full.is_file():
                h.update(b"F%o" % (full.stat().st_mode & 0o777) + sha256_file(full).encode())
            else:
                h.update(b"D")
    return h.hexdigest()


def hidden_leftovers(folder):
    return sorted(p.name for p in Path(folder).iterdir() if p.name.startswith(".bw-"))


def app_version(app):
    try:
        return plistlib.loads((Path(app) / "Contents/Info.plist").read_bytes()).get("BWReleaseVersion")
    except Exception:
        return None


def marker(app):
    try:
        return (Path(app) / "Contents/Resources/VERSION").read_text().strip()
    except Exception:
        return None


# ------------------------------------------------------------------------------------------ stand-in apps
def make_game_app(parent, version, *, ident=GAME_ID, minimum="13.0", with_link=True, release_version=True, declared=None,
                  links=()):
    app = Path(parent) / GAME_NAME
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Resources").mkdir(parents=True)
    exe = app / "Contents/MacOS/BlackWhite"
    exe.write_text("#!/bin/sh\nexit 0\n")
    exe.chmod(0o755)
    (app / "Contents/Resources/VERSION").write_text(version + "\n")
    # big enough that the zip clears the app's "a believable size" floor (1 MB); random so it does not compress
    (app / "Contents/Resources/payload.bin").write_bytes(os.urandom(1_300_000))
    if with_link:
        os.symlink("VERSION", app / "Contents/Resources/current")
    for name, target in links:  # made before the app is signed, so its code seal covers them
        os.symlink(target, app / "Contents/Resources" / name)
    plist = {"CFBundleName": "Black & White", "CFBundleIdentifier": ident, "CFBundleExecutable": "BlackWhite",
             "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "LSMinimumSystemVersion": minimum}
    if release_version:
        plist["BWReleaseVersion"] = declared or version
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(plist))
    sh("/usr/bin/codesign", "--force", "--sign", "-", app)
    return app


def make_settings_app(parent, version, *, pub=None, repo=REPO, ident=SET_ID, release_version=True, minimum="13.0"):
    app = Path(parent) / SET_NAME
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Resources").mkdir(parents=True)
    shutil.copy2(SETTINGS_BIN, app / "Contents/MacOS" / SET_EXE)
    (app / "Contents/Resources/VERSION").write_text(version + "\n")
    plist = {"CFBundleName": "Black & White Settings", "CFBundleIdentifier": ident, "CFBundleExecutable": SET_EXE,
             "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "LSMinimumSystemVersion": minimum}
    if release_version:
        plist["BWReleaseVersion"] = version
        plist["BWUpdateRepository"] = repo
        plist["BWUpdatePublicKey"] = pub or KEY[1]
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(plist))
    sh("/usr/bin/codesign", "--force", "--sign", "-", app)
    return app


def make_stage(folder, version, *, game=None, settings=None, extra=None, readme="stand-in\n"):
    """A folder laid out like the release zip: both apps and a read-me. `game` and `settings` override how
    each is made; `extra(stage)` may add or break things (before nothing is zipped)."""
    folder = Path(folder)
    folder.mkdir(parents=True)
    if game is not False:
        make_game_app(folder, version, **(game or {}))
    else:  # without the game app the zip would be under the program's "believable size" floor
        (folder / "Licenses").mkdir()
        (folder / "Licenses/pad.bin").write_bytes(os.urandom(1_300_000))
    if settings is not False:
        make_settings_app(folder, version, **(settings or {}))
    (folder / "READ-ME-FIRST.txt").write_text(readme)
    if extra:
        extra(folder)
    return folder


def zip_stage(stage, dest):
    """zip -qryX, as make-zip does: names relative to the folder, links kept as links."""
    items = sorted(p.name for p in Path(stage).iterdir())
    dest = Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists():
        dest.unlink()
    sh("/usr/bin/zip", "-qryX", dest, *items, cwd=stage)
    return dest


def make_release_zip(name_dir, version, **kw):
    stage = make_stage(Path(WORK) / ("stage-%s-%s" % (name_dir, version)), version, **kw)
    return zip_stage(stage, Path(WORK) / ("zips-%s" % name_dir) / ("Black-and-White-macOS-v%s.zip" % version))


def make_twin_zip(name_dir, version):
    """(zip, twin bytes): a release zip and a different, perfectly good one with exactly the same size and
    the same apps (only a word in the read-me differs), so only the SHA-256 can tell them apart."""
    stage = make_stage(Path(WORK) / ("stage-%s-%s" % (name_dir, version)), version)
    original = zip_stage(stage, Path(WORK) / ("zips-%s" % name_dir) / ("Black-and-White-macOS-v%s.zip" % version))
    twin_stage = stage.with_name(stage.name + "-twin")
    shutil.copytree(stage, twin_stage, symlinks=True)
    (twin_stage / "READ-ME-FIRST.txt").write_text("stand-on\n")
    twin = zip_stage(twin_stage, Path(WORK) / ("zips-%s-twin" % name_dir) / original.name)
    if twin.stat().st_size != original.stat().st_size or sha256_file(twin) == sha256_file(original):
        raise RuntimeError("the twin zip is not a same-size, different-bytes copy")
    return original, twin.read_bytes()


# ----------------------------------------------------------------------------------------- the releases page
def manifest_text(ver, zip_path, **over):
    m = {
        "schema": 1, "product": PRODUCT, "version": ver, "released": "2026-11-30", "minimumSystemVersion": "13.0",
        "zip": {"name": Path(zip_path).name, "size": Path(zip_path).stat().st_size, "sha256": sha256_file(zip_path)},
        "notes": "A stand-in release.",
    }
    for k, v in over.items():
        if k.startswith("zip_"):
            m["zip"][k[4:]] = v
        elif v is None:
            m.pop(k, None)
        else:
            m[k] = v
    return json.dumps(m, indent=2, sort_keys=True) + "\n"


class Feed:
    """The pretend releases page on disk: releases/latest/download/{update.json,update.json.sig} and
    releases/download/v<version>/<zip> (+ the same two small files, for a server that redirects)."""

    def __init__(self, root):
        self.root = Path(root)
        self.root.mkdir(parents=True)
        self.version = None

    def publish(self, version, zip_path=None, *, key=None, sign=True, manifest=None, sig_text=None, tamper_manifest=False,
                zip_bytes=None):
        key = key or KEY
        self.version = version
        latest = self.root / "releases/latest/download"
        versioned = self.root / ("releases/download/v%s" % version)
        latest.mkdir(parents=True, exist_ok=True)
        versioned.mkdir(parents=True, exist_ok=True)
        if zip_path is not None:
            shutil.copyfile(zip_path, versioned / Path(zip_path).name)
            if zip_bytes is not None:
                (versioned / Path(zip_path).name).write_bytes(zip_bytes)
        text = manifest if manifest is not None else manifest_text(version, zip_path)
        staged = self.root / "_manifest.json"
        staged.write_text(text)
        sig_file = self.root / "_manifest.sig"
        if sig_text is not None:
            sig_file.write_text(sig_text)
        elif sign:
            sh(SIGN_TOOL, "sign", key[0], staged, sig_file)
        if tamper_manifest:
            staged.write_text(text.replace(version, "9.9.9"))
        for folder in (latest, versioned):
            shutil.copyfile(staged, folder / "update.json")
            if sig_file.exists():
                shutil.copyfile(sig_file, folder / "update.json.sig")
            elif (folder / "update.json.sig").exists():
                (folder / "update.json.sig").unlink()
        sig_file.unlink(missing_ok=True)
        staged.unlink()

    @property
    def url(self):
        return self.root.resolve().as_uri().rstrip("/")


class Pretend(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        if isinstance(sys.exc_info()[1], (ConnectionResetError, BrokenPipeError)):
            return  # the program under test hung up (a cancel, a download it refused): expected
        super().handle_error(request, client_address)


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_GET(self):
        st = self.server.state
        path = urlparse(self.path).path
        st["requests"].append(path)
        rule = st["rules"].get(path)
        if rule and rule[0] == "status":
            body = b"nope"
            self.send_response(rule[1])
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if rule and rule[0] == "redirect":
            self.send_response(302)
            self.send_header("Location", rule[1])
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if rule and rule[0] == "huge":
            self.send_response(200)
            self.send_header("Content-Length", str(rule[1]))
            self.end_headers()
            try:
                sent = 0
                while sent < rule[1]:
                    n = min(65536, rule[1] - sent)
                    self.wfile.write(b"x" * n)
                    sent += n
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        # the way GitHub's "latest" works: a redirect to the release's own file
        prefix = "/releases/latest/download/"
        if path.startswith(prefix) and st["version"]:
            self.send_response(302)
            self.send_header("Location", "/releases/download/v%s/%s" % (st["version"], path[len(prefix):]))
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        full = Path(st["root"]) / path.lstrip("/")
        if not full.is_file():
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        data = full.read_bytes()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            if rule and rule[0] == "slow":
                chunk, delay = rule[1], rule[2]
                for i in range(0, len(data), chunk):
                    self.wfile.write(data[i:i + chunk])
                    self.wfile.flush()
                    time.sleep(delay)
            else:
                self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass


class Server:
    def __init__(self, root, version):
        self.state = {"root": str(root), "rules": {}, "requests": [], "version": version}
        self.httpd = Pretend(("127.0.0.1", 0), Handler)
        self.httpd.state = self.state
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    @property
    def url(self):
        return "http://127.0.0.1:%d" % self.httpd.server_address[1]

    def stop(self):
        self.httpd.shutdown()
        self.httpd.server_close()


# ----------------------------------------------------------------------------------------- one scenario world
class World:
    """A pretend Mac: an Applications folder holding the installed game and Settings stand-ins, the player's
    own folders (with a saved game and a settings file that must never change) and somewhere for old apps."""

    def __init__(self, name, installed="0.4.0", game=None, settings=None):
        self.root = Path(WORK) / ("world-" + name)
        self.apps = self.root / "Applications"
        self.apps.mkdir(parents=True)
        self.support = self.root / "support"
        self.logs = self.root / "logs"
        self.backup = self.root / "backup"
        (self.support / "Saves").mkdir(parents=True)
        (self.support / "Saves/slot1.sav").write_bytes(os.urandom(2048))
        (self.support / "settings.conf").write_text("SCREEN_MODE=window\nSOUND=on\n")
        self.logs.mkdir()
        self.game = make_game_app(self.apps, installed, **(game or {}))
        self.settings = make_settings_app(self.apps, installed, **(settings or {}))
        self.version = installed
        self.player = tree_hash(self.support)

    def env(self, feed_url=None, pub=None, extra=None, remove=()):
        env = {k: v for k, v in os.environ.items() if not k.startswith("BW_")}
        env.update({
            "BW_APP_SUPPORT_DIR": str(self.support), "BW_APP_LOGS_DIR": str(self.logs),
            "BW_SETTINGS_GAME_APP": str(self.game), "BW_UPDATE_BACKUP_DIR": str(self.backup),
        })
        if feed_url:
            env["BW_UPDATE_BASE_URL"] = feed_url
            env["BW_UPDATE_PUBLIC_KEY"] = pub or KEY[1]
        env.update(extra or {})
        for r in remove:
            env.pop(r, None)
        return env

    def run(self, *args, feed_url=None, pub=None, extra=None, remove=(), app=None, timeout=180):
        exe = Path(app or self.settings) / "Contents/MacOS" / SET_EXE
        p = subprocess.run([str(exe), *args], capture_output=True, text=True, env=self.env(feed_url, pub, extra, remove),
                           timeout=timeout)
        return p, kv(p.stdout)

    def apps_hash(self):
        return (tree_hash(self.game), tree_hash(self.settings))

    def installed(self):
        return (app_version(self.game), app_version(self.settings), marker(self.game), marker(self.settings))

    def player_untouched(self):
        return tree_hash(self.support) == self.player

    def retired(self):
        return sorted(p.name for p in self.backup.iterdir()) if self.backup.exists() else []


def unchanged(world, before, text):
    check(text, before, world.apps_hash())


# ============================================================================================== scenarios
SCENARIOS = []


def scenario(fn):
    SCENARIOS.append(fn)
    return fn


@scenario
def s01_happy_path():
    """A newer signed release: found, downloaded, checked, installed; old apps moved aside; player's files untouched."""
    print("\n== the update that works (a folder as the releases page) ==")
    w = World("happy")
    zip5 = make_release_zip("happy", "0.5.0")
    feed = Feed(Path(WORK) / "feed-happy")
    feed.publish("0.5.0", zip5)
    p, out = w.run("--update-info", feed_url=feed.url)
    check("--update-info reports the installed release number and a test feed", ("0.4.0", "available", "test"),
          (out.get("installed"), out.get("update"), out.get("feed")))
    before = w.apps_hash()
    p, out = w.run("--update-check", feed_url=feed.url)
    check("--update-check finds 0.5.0 and says so", (0, "newer", "0.5.0", str(zip5.stat().st_size)),
          (p.returncode, out.get("result"), out.get("latest"), out.get("size")))
    unchanged(w, before, "checking changes nothing on disk")
    p, out = w.run("--update", feed_url=feed.url)
    check("--update installs it", (0, "updated", "0.5.0"), (p.returncode, out.get("result"), out.get("updated")))
    check("both installed apps are 0.5.0 (number and contents)", ("0.5.0", "0.5.0", "0.5.0", "0.5.0"), w.installed())
    truth("the installed apps still pass codesign --verify --deep --strict",
          all(sh("/usr/bin/codesign", "--verify", "--deep", "--strict", a, check_rc=False).returncode == 0 for a in (w.game, w.settings)))
    check("the previous apps are in the backup folder, both of them", sorted([GAME_NAME, SET_NAME]), w.retired())
    check("what moved aside is the old version", ("0.4.0", "0.4.0"),
          (marker(w.backup / GAME_NAME), marker(w.backup / SET_NAME)))
    check("nothing hidden is left beside the apps", [], hidden_leftovers(w.apps))
    truth("saved games and settings are byte for byte what they were", w.player_untouched())
    check("the link inside the new app is still a link", "VERSION", os.readlink(w.game / "Contents/Resources/current"))
    # the new Settings app runs and knows it is 0.5.0
    p, out = w.run("--update-info", feed_url=feed.url)
    check("the new Settings app runs and reports 0.5.0", "0.5.0", out.get("installed"))
    p, out = w.run("--update-check", feed_url=feed.url)
    check("and finds nothing newer", (0, "current"), (p.returncode, out.get("result")))
    p, out = w.run("--update", feed_url=feed.url)
    check("--update with nothing newer installs nothing", (0, "current"), (p.returncode, out.get("result")))
    check("and no second set of old apps appears", sorted([GAME_NAME, SET_NAME]), w.retired())


@scenario
def s02_versions():
    """Equal and older releases are never installed; a missing release is not an error."""
    print("\n== which releases are offered ==")
    w = World("versions")
    before = w.apps_hash()
    for published, wanted in (("0.4.0", "current"), ("0.4", "current"), ("0.3.9", "current"), ("0.0.1", "current")):
        zip_ = make_release_zip("versions-" + published, published)
        feed = Feed(Path(WORK) / ("feed-versions-" + published))
        feed.publish(published, zip_)
        p, out = w.run("--update", feed_url=feed.url)
        check("a published %s is not installed over 0.4.0" % published, (0, wanted), (p.returncode, out.get("result")))
    unchanged(w, before, "none of them changed anything on disk")
    zip_ = make_release_zip("versions-patch", "0.4.1")
    feed = Feed(Path(WORK) / "feed-versions-patch")
    feed.publish("0.4.1", zip_)
    p, out = w.run("--update-check", feed_url=feed.url)
    check("0.4.1 is newer than 0.4.0", "newer", out.get("result"))
    zip_ = make_release_zip("versions-ten", "0.10.0")
    feed = Feed(Path(WORK) / "feed-versions-ten")
    feed.publish("0.10.0", zip_)
    p, out = w.run("--update-check", feed_url=feed.url)
    check("0.10.0 is newer than 0.4.0 (numbers, not text)", "newer", out.get("result"))
    empty = Feed(Path(WORK) / "feed-versions-empty")
    p, out = w.run("--update-check", feed_url=empty.url)
    check("a releases page with nothing published says so, and is not an error", (0, "not-published"),
          (p.returncode, out.get("result")))
    p, out = w.run("--update", feed_url=empty.url)
    check("--update with nothing published changes nothing", (0, "not-published", before), (p.returncode, out.get("result"), w.apps_hash()))


@scenario
def s03_signature():
    """Nothing is fetched or installed unless update.json is signed by the key the app was built with."""
    print("\n== the signature ==")
    w = World("signature")
    zip5 = make_release_zip("signature", "0.5.0")
    before = w.apps_hash()
    cases = [
        ("signed with another key", dict(key=KEY2)),
        ("with no signature file", dict(sign=False)),
        ("with a signature file that is not a signature", dict(sig_text="not a signature\n")),
        ("changed after it was signed", dict(tamper_manifest=True)),
    ]
    for label, kw in cases:
        feed = Feed(Path(WORK) / ("feed-signature-" + str(abs(hash(label)))))
        feed.publish("0.5.0", zip5, **kw)
        p, out = w.run("--update", feed_url=feed.url)
        check("a manifest %s is refused" % label, (1, "error"), (p.returncode, out.get("result")))
        truth("  ... and the message says it was the signature", "signature" in out.get("error", ""), out.get("error"))
        unchanged(w, before, "  ... and nothing changed on disk")
    check("  ... and no hidden folder was made", [], hidden_leftovers(w.apps))
    feed = Feed(Path(WORK) / "feed-signature-ok")
    feed.publish("0.5.0", zip5)
    p, out = w.run("--update-check", feed_url=feed.url, pub=KEY2[1])
    check("a good signature is refused too when the app trusts another key", (1, "error"), (p.returncode, out.get("result")))


@scenario
def s04_manifest():
    """A signed manifest that says something the app will not act on is refused before any download."""
    print("\n== what a signed manifest may say ==")
    w = World("manifest")
    zip5 = make_release_zip("manifest", "0.5.0")
    before = w.apps_hash()
    cases = [
        ("another schema", dict(schema=2)),
        ("another product", dict(product="something-else")),
        ("a version that is not a number", dict(version="v0.5")),
        ("a zip name that climbs out", dict(zip_name="../x.zip")),
        ("a zip name with a folder", dict(zip_name="a/b.zip")),
        ("a zero size", dict(zip_size=0)),
        ("a checksum of the wrong shape", dict(zip_sha256="XYZ")),
    ]
    for i, (label, over) in enumerate(cases):
        feed = Feed(Path(WORK) / ("feed-manifest-%d" % i))
        feed.publish("0.5.0", zip5, manifest=manifest_text("0.5.0", zip5, **over))
        p, out = w.run("--update", feed_url=feed.url)
        check("a signed manifest with %s is refused" % label, (1, "error"), (p.returncode, out.get("result")))
        unchanged(w, before, "  ... and nothing changed on disk")
    check("  ... and no hidden folder was made", [], hidden_leftovers(w.apps))


@scenario
def s05_download_integrity():
    """The zip must be the size and the SHA-256 the signed manifest names."""
    print("\n== the download must be what was announced ==")
    w = World("integrity")
    zip5, twin_bytes = make_twin_zip("integrity", "0.5.0")
    data = zip5.read_bytes()
    before = w.apps_hash()
    flipped = bytearray(data)
    flipped[len(flipped) // 2] ^= 0x01
    cases = [
        ("one byte changed", dict(zip_bytes=bytes(flipped)), "SHA-256"),
        ("shorter than announced", dict(zip_bytes=data[:-100]), "bytes arrived"),
        ("longer than announced", dict(zip_bytes=data + b"extra bytes after the end"), "bytes arrived"),
        ("other contents but exactly the announced size", dict(zip_bytes=twin_bytes), "SHA-256"),
    ]
    for i, (label, kw, words) in enumerate(cases):
        feed = Feed(Path(WORK) / ("feed-integrity-%d" % i))
        feed.publish("0.5.0", zip5, **kw)
        p, out = w.run("--update", feed_url=feed.url)
        check("a zip with %s is refused" % label, (1, "error"), (p.returncode, out.get("result")))
        truth("  ... for the right reason", words in out.get("error", ""), out.get("error"))
        unchanged(w, before, "  ... and nothing changed on disk")
        check("  ... and the hidden folder is gone", [], hidden_leftovers(w.apps))
    feed = Feed(Path(WORK) / "feed-integrity-missing")
    feed.publish("0.5.0", zip5)
    (feed.root / "releases/download/v0.5.0" / zip5.name).unlink()
    p, out = w.run("--update", feed_url=feed.url)
    check("a release whose zip is missing is refused", (1, "error"), (p.returncode, out.get("result")))
    unchanged(w, before, "  ... and nothing changed on disk")
    check("  ... and the hidden folder is gone", [], hidden_leftovers(w.apps))


def add_entry(zip_path, name, data=b"x", symlink_to=None):
    with zipfile.ZipFile(zip_path, "a") as z:
        info = zipfile.ZipInfo(name)
        if symlink_to is not None:
            info.external_attr = (0o120777 << 16)
            data = symlink_to.encode()
        z.writestr(info, data)


@scenario
def s06_hostile_zips():
    """A zip whose manifest is perfectly signed can still be one the app must not unpack or install."""
    print("\n== zips that must not be installed even though their numbers match ==")
    outside = Path(WORK) / "outside-marker"
    outside.mkdir()
    cases = []
    # (label, how to make the zip, words the refusal should contain)
    cases.append(("an entry that climbs out of the folder",
                  lambda z: add_entry(z, "../outside-marker/escaped.txt"), "leaves the folder"))
    cases.append(("an entry with an absolute path",
                  lambda z: add_entry(z, str(outside / "absolute.txt")), "absolute path"))
    cases.append(("a link where an app should be",
                  lambda z: add_entry(z, "Extra.app", symlink_to="/tmp"), "outside the apps|where an app should be"))
    # links inside an app that is signed WITH the link, so only the unpack check can notice them
    linked = [
        ("a link to an absolute path inside a signed app", dict(links=[("out", "/etc/hosts")]), "outside the apps"),
        ("a link that climbs out of its signed app", dict(links=[("up", "../../../../..")]), "outside its app"),
    ]
    for i, (label, mutate, words) in enumerate(cases):
        w = World("hostile%d" % i)
        zip5 = make_release_zip("hostile%d" % i, "0.5.0")
        mutate(zip5)
        feed = Feed(Path(WORK) / ("feed-hostile-%d" % i))
        feed.publish("0.5.0", zip5)
        before = w.apps_hash()
        p, out = w.run("--update", feed_url=feed.url)
        check("a zip with %s is refused" % label, (1, "error"), (p.returncode, out.get("result")))
        truth("  ... for the right reason", any(x in out.get("error", "") for x in words.split("|")), out.get("error"))
        unchanged(w, before, "  ... and the installed apps are untouched")
        check("  ... and the hidden folder is gone", [], hidden_leftovers(w.apps))
        truth("  ... and the player's files are untouched", w.player_untouched())
    for j, (label, kw, words) in enumerate(linked):
        w = World("linked%d" % j)
        zip5 = make_release_zip("linked%d" % j, "0.5.0", game=kw)
        feed = Feed(Path(WORK) / ("feed-linked-%d" % j))
        feed.publish("0.5.0", zip5)
        before = w.apps_hash()
        p, out = w.run("--update", feed_url=feed.url)
        check("a zip with %s is refused" % label, (1, "error"), (p.returncode, out.get("result")))
        truth("  ... for the right reason", words in out.get("error", ""), out.get("error"))
        unchanged(w, before, "  ... and the installed apps are untouched")
        check("  ... and the hidden folder is gone", [], hidden_leftovers(w.apps))
    check("nothing was written outside the places the update works in", [], sorted(p.name for p in outside.iterdir()))


@scenario
def s07_wrong_apps():
    """The apps in the zip must be the right apps, at the announced number, with a sound code seal."""
    print("\n== apps that are not what was announced ==")
    cases = [
        ("the game app with another identifier", dict(game=dict(ident="com.example.other")), "identifier"),
        ("the Settings app with another identifier", dict(settings=dict(ident="com.example.other")), "identifier"),
        ("the game app at another release number", dict(game=dict(declared="0.6.0")), "says it is version"),
        ("no Settings app", dict(settings=False), "not in the download"),
        ("no game app", dict(game=False), "not in the download"),
        ("apps that need a newer macOS than this one", dict(game=dict(minimum="99.0")), "needs macOS"),
    ]
    for i, (label, kw, words) in enumerate(cases):
        w = World("wrong%d" % i)
        zip5 = make_release_zip("wrong%d" % i, "0.5.0", **kw)
        feed = Feed(Path(WORK) / ("feed-wrong-%d" % i))
        feed.publish("0.5.0", zip5)
        before = w.apps_hash()
        p, out = w.run("--update", feed_url=feed.url)
        check("a zip with %s is refused" % label, (1, "error"), (p.returncode, out.get("result")))
        truth("  ... for the right reason", words in out.get("error", ""), out.get("error"))
        unchanged(w, before, "  ... and the installed apps are untouched")
        check("  ... and the hidden folder is gone", [], hidden_leftovers(w.apps))
    # a broken code seal: a file changed after signing
    w = World("seal")
    stage = make_stage(Path(WORK) / "stage-seal", "0.5.0")
    payload = stage / GAME_NAME / "Contents/Resources/payload.bin"
    changed = bytearray(payload.read_bytes())
    changed[100] ^= 0xFF
    payload.write_bytes(bytes(changed))  # one byte, after the app was signed
    zip5 = zip_stage(stage, Path(WORK) / "zips-seal" / "Black-and-White-macOS-v0.5.0.zip")
    feed = Feed(Path(WORK) / "feed-seal")
    feed.publish("0.5.0", zip5)
    before = w.apps_hash()
    p, out = w.run("--update", feed_url=feed.url)
    check("a zip whose app was changed after it was signed is refused", (1, "error"), (p.returncode, out.get("result")))
    truth("  ... for the right reason", "Black & White.app" in out.get("error", ""), out.get("error"))
    unchanged(w, before, "  ... and the installed apps are untouched")


@scenario
def s08_places():
    """Where the apps are decides whether an update can be made, and what is said when it cannot."""
    print("\n== places an update cannot be made ==")
    zip5 = make_release_zip("places", "0.5.0")
    feed = Feed(Path(WORK) / "feed-places")
    feed.publish("0.5.0", zip5)
    # a folder the player cannot write to
    w = World("readonly")
    os.chmod(w.apps, 0o555)
    before = w.apps_hash()
    try:
        p, out = w.run("--update", feed_url=feed.url)
    finally:
        os.chmod(w.apps, 0o755)
    check("apps in a folder that cannot be written to: refused", (1, "error"), (p.returncode, out.get("result")))
    truth("  ... with words about the folder", "cannot change the apps" in out.get("error", ""), out.get("error"))
    unchanged(w, before, "  ... and nothing changed")
    # a Settings app macOS is running from a temporary place
    w = World("translocated")
    odd = w.root / "AppTranslocation" / "ABCD" / "d"
    odd.mkdir(parents=True)
    moved = odd / SET_NAME
    shutil.move(str(w.settings), str(moved))
    w.settings = moved
    before = w.apps_hash()
    p, out = w.run("--update", feed_url=feed.url)
    check("a Settings app run from a temporary (translocated) place: refused", (1, "error"), (p.returncode, out.get("result")))
    truth("  ... with words that say to move the apps", "Applications folder" in out.get("error", ""), out.get("error"))
    check("  ... and the game app is untouched", before[0], tree_hash(w.game))
    p, out = w.run("--update", feed_url=feed.url, remove=("BW_SETTINGS_GAME_APP",))
    truth("  ... with the same words when the game app is not beside it", "temporary place" in out.get("error", ""), out.get("error"))
    # a copy built on this Mac has no release number and cannot update itself
    w = World("dev", settings=dict(release_version=False))
    p, out = w.run("--update-info")
    check("a copy with no release number says it cannot update", ("none", "unavailable"), (out.get("installed"), out.get("update")))
    p, out = w.run("--update")
    check("--update on it refuses", (1, "unavailable"), (p.returncode, out.get("result")))
    # the test-feed override cannot be used to point an update anywhere on the Internet
    w = World("override")
    for base in ("https://example.com", "http://example.com:8000", "ftp://127.0.0.1/x", "http://127.0.0.1.evil.example/x"):
        p, out = w.run("--update-check", feed_url=base)
        check("BW_UPDATE_BASE_URL=%s is refused" % base, (1, "unavailable"), (p.returncode, out.get("result")))
    p, out = w.run("--update-check", extra={"BW_UPDATE_BASE_URL": "file:///nowhere"}, remove=("BW_UPDATE_PUBLIC_KEY",))
    check("a test feed without a key is refused", (1, "unavailable"), (p.returncode, out.get("result")))


@scenario
def s09_rollback():
    """If the second app cannot be replaced, the first is put back: the player is left with the old pair."""
    print("\n== a swap that fails halfway ==")
    zip5 = make_release_zip("rollback", "0.5.0")
    feed = Feed(Path(WORK) / "feed-rollback")
    feed.publish("0.5.0", zip5)
    w = World("rollback")
    before = w.apps_hash()
    sh("/usr/bin/chflags", "uchg", w.settings)  # an immutable app cannot be swapped out
    try:
        p, out = w.run("--update", feed_url=feed.url)
    finally:
        sh("/usr/bin/chflags", "nouchg", w.settings, check_rc=False)
    check("the update fails", (1, "error"), (p.returncode, out.get("result")))
    truth("  ... and says the old apps are back", "back as they were" in out.get("error", ""), out.get("error"))
    check("  ... and both installed apps are exactly as they were", before, w.apps_hash())
    check("  ... and the player's own apps are the 0.4.0 ones", ("0.4.0", "0.4.0"), (marker(w.game), marker(w.settings)))
    check("  ... and nothing hidden is left", [], hidden_leftovers(w.apps))
    truth("  ... and the player's files are untouched", w.player_untouched())
    check("  ... and nothing went to the backup folder", [], w.retired())
    # and the same pair updates fine once the obstacle is gone
    p, out = w.run("--update", feed_url=feed.url)
    check("a second try, with the obstacle gone, works", (0, "updated"), (p.returncode, out.get("result")))
    check("  ... both apps 0.5.0", ("0.5.0", "0.5.0"), (marker(w.game), marker(w.settings)))


@scenario
def s10_stale_folders():
    """Hidden folders an earlier attempt left are cleared, but never one that holds the player's old apps."""
    print("\n== leftovers of earlier attempts ==")
    zip5 = make_release_zip("stale", "0.5.0")
    feed = Feed(Path(WORK) / "feed-stale")
    feed.publish("0.5.0", zip5)
    w = World("stale")
    old = w.apps / ".bw-update-oldjunk"
    old.mkdir()
    (old / "junk").write_text("x")
    keep = w.apps / ".bw-update-keepme"
    (keep / "previous").mkdir(parents=True)
    (keep / "previous" / "note").write_text("the player's old app")
    fresh = w.apps / ".bw-update-fresh"
    fresh.mkdir()
    long_ago = time.time() - 7200
    for p in (old, keep):
        os.utime(p, (long_ago, long_ago))
    p, out = w.run("--update", feed_url=feed.url)
    check("the update works", (0, "updated"), (p.returncode, out.get("result")))
    check("an old hidden folder with nothing of the player's was removed; one with old apps and a recent one were left",
          [".bw-update-fresh", ".bw-update-keepme"], hidden_leftovers(w.apps))


@scenario
def s11_server():
    """The same, over HTTP the way GitHub serves it: redirects, errors, slow and oversized answers."""
    print("\n== a releases page served over HTTP (redirects as GitHub's do) ==")
    zip5 = make_release_zip("server", "0.5.0")
    feed = Feed(Path(WORK) / "feed-server")
    feed.publish("0.5.0", zip5)
    srv = Server(feed.root, "0.5.0")
    try:
        w = World("server")
        p, out = w.run("--update-check", feed_url=srv.url)
        check("through the 'latest' redirect, 0.5.0 is found", (0, "newer", "0.5.0"), (p.returncode, out.get("result"), out.get("latest")))
        truth("  ... via /releases/latest/download/ and then the versioned address",
              "/releases/latest/download/update.json" in srv.state["requests"]
              and "/releases/download/v0.5.0/update.json" in srv.state["requests"], srv.state["requests"])
        p, out = w.run("--update", feed_url=srv.url)
        check("--update over HTTP installs it", (0, "updated"), (p.returncode, out.get("result")))
        check("  ... both apps 0.5.0", ("0.5.0", "0.5.0"), (marker(w.game), marker(w.settings)))
        truth("  ... the zip was fetched from the release's own address",
              "/releases/download/v0.5.0/" + zip5.name in srv.state["requests"], srv.state["requests"])

        # a server that sends the request somewhere else
        (Path(WORK) / "evil-root").mkdir(exist_ok=True)
        evil = Server(Path(WORK) / "evil-root", None)
        try:
            w2 = World("server-evil")
            before = w2.apps_hash()
            srv.state["rules"] = {"/releases/latest/download/update.json": ("redirect", evil.url + "/update.json")}
            p, out = w2.run("--update-check", feed_url=srv.url)
            check("a manifest redirected to another server is refused", (1, "error"), (p.returncode, out.get("result")))
            check("  ... and the other server was never asked", [], evil.state["requests"])
            srv.state["rules"] = {"/releases/latest/download/update.json": ("redirect", "https://example.com/update.json")}
            p, out = w2.run("--update-check", feed_url=srv.url)
            check("a manifest redirected to another site is refused", (1, "error"), (p.returncode, out.get("result")))
            srv.state["rules"] = {"/releases/download/v0.5.0/" + zip5.name: ("redirect", evil.url + "/zip")}
            p, out = w2.run("--update", feed_url=srv.url)
            check("a zip redirected to another server is refused", (1, "error"), (p.returncode, out.get("result")))
            check("  ... and the other server was never asked", [], evil.state["requests"])
            unchanged(w2, before, "  ... and nothing changed on disk")
            check("  ... and the hidden folder is gone", [], hidden_leftovers(w2.apps))
        finally:
            evil.stop()

        # errors
        w3 = World("server-errors")
        before = w3.apps_hash()
        for status, wanted in ((404, "not-published"), (500, "error"), (503, "error")):
            srv.state["rules"] = {"/releases/latest/download/update.json": ("status", status)}
            p, out = w3.run("--update-check", feed_url=srv.url)
            check("update.json answering %d: %s" % (status, wanted), wanted, out.get("result"))
        srv.state["rules"] = {"/releases/latest/download/update.json": ("huge", 30 * 1024 * 1024)}
        started = time.time()
        p, out = w3.run("--update-check", feed_url=srv.url)
        check("a 30 MB 'manifest' is refused", (1, "error"), (p.returncode, out.get("result")))
        truth("  ... without reading all of it (under 10 seconds)", time.time() - started < 10, time.time() - started)
        srv.state["rules"] = {"/releases/download/v0.5.0/" + zip5.name: ("status", 404)}
        p, out = w3.run("--update", feed_url=srv.url)
        check("a zip that is not there (404) is refused", (1, "error"), (p.returncode, out.get("result")))
        srv.state["rules"] = {}
        unchanged(w3, before, "none of those changed anything on disk")
        check("  ... and no hidden folder was left", [], hidden_leftovers(w3.apps))
        down = Server(Path(WORK) / "evil-root", None)
        url = down.url
        down.stop()
        p, out = w3.run("--update-check", feed_url=url)
        check("a server that is not there is an error, not a hang", (1, "error"), (p.returncode, out.get("result")))
    finally:
        srv.stop()


@scenario
def s12_cancel():
    """Ctrl-C during the download cancels it: no change, nothing left behind."""
    print("\n== cancelling a download ==")
    zip5 = make_release_zip("cancel", "0.5.0")
    feed = Feed(Path(WORK) / "feed-cancel")
    feed.publish("0.5.0", zip5)
    srv = Server(feed.root, "0.5.0")
    try:
        srv.state["rules"] = {"/releases/download/v0.5.0/" + zip5.name: ("slow", 16384, 0.25)}
        w = World("cancel")
        before = w.apps_hash()
        exe = w.settings / "Contents/MacOS" / SET_EXE
        proc = subprocess.Popen([str(exe), "--update"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                env=w.env(srv.url))
        deadline = time.time() + 60
        while time.time() < deadline and not hidden_leftovers(w.apps):
            time.sleep(0.1)
        time.sleep(1.0)  # let the download get going
        truth("the download is under way (a hidden working folder exists)", bool(hidden_leftovers(w.apps)))
        proc.send_signal(2)  # Ctrl-C
        try:
            stdout, stderr = proc.communicate(timeout=30)
        except subprocess.TimeoutExpired:
            proc.kill()
            stdout, stderr = proc.communicate()
            bad("the program ended after Ctrl-C")
        out = kv(stdout)
        check("Ctrl-C ends it with 'cancelled'", (1, "cancelled"), (proc.returncode, out.get("result")))
        unchanged(w, before, "  ... and nothing changed on disk")
        check("  ... and the hidden folder is gone", [], hidden_leftovers(w.apps))
        truth("  ... and the player's files are untouched", w.player_untouched())
    finally:
        srv.stop()


def start_stand_in_game(w):
    """Turn the installed game app into a stand-in that stays running, started the way Finder starts an app.
    True once it is running."""
    sleeper = w.game / "Contents/MacOS/BlackWhite"
    sleeper.write_text("#!/bin/sh\nwhile true; do /bin/sleep 1; done\n")
    sleeper.chmod(0o755)
    sh("/usr/bin/codesign", "--force", "--sign", "-", w.game)
    sh("/usr/bin/open", "-g", "-n", w.game)
    for _ in range(50):
        if sh("/usr/bin/pgrep", "-f", str(w.game / "Contents/MacOS/BlackWhite"), check_rc=False).stdout.strip():
            return True
        time.sleep(0.2)
    return False


def stop_stand_in_game(w):
    """Ends only the stand-in this scenario started (found by its own scratch path)."""
    sh("/usr/bin/pkill", "-f", str(w.game / "Contents/MacOS/BlackWhite"), check_rc=False)
    time.sleep(1.0)


@scenario
def s13_game_open():
    """While the game is open nothing is replaced."""
    print("\n== the game is open ==")
    zip5 = make_release_zip("open", "0.5.0")
    feed = Feed(Path(WORK) / "feed-open")
    feed.publish("0.5.0", zip5)
    w = World("open")
    running = start_stand_in_game(w)
    before = w.apps_hash()
    try:
        truth("the stand-in game is running", running)
        p, out = w.run("--update", feed_url=feed.url)
        check("--update refuses while the game is open", (1, "error"), (p.returncode, out.get("result")))
        truth("  ... and says to close it", "is open" in out.get("error", ""), out.get("error"))
        check("  ... and nothing changed on disk", before, w.apps_hash())
        check("  ... and no hidden folder was made", [], hidden_leftovers(w.apps))
    finally:
        stop_stand_in_game(w)
    # closed again: the same update goes through (the swap needs a game that is not running)
    p, out = w.run("--update", feed_url=feed.url)
    check("with the game closed the update goes through", (0, "updated"), (p.returncode, out.get("result")))


def mount_disk(fs):
    """A small disk image with the given file system, mounted. (mount point, None) or (None, what went wrong)."""
    image = Path(WORK) / ("disk-%s.dmg" % fs.replace("+", "plus"))
    name = "BWTEST" + fs.replace("+", "")
    made = None
    for _ in range(2):  # hdiutil sometimes fails once for no reason it gives
        made = sh("/usr/bin/hdiutil", "create", "-size", "320m", "-fs", fs, "-volname", name, "-ov", image, check_rc=False)
        if made.returncode == 0:
            break
        time.sleep(3)
    if made.returncode != 0:
        return None, "hdiutil create said %d: %s %s" % (made.returncode, made.stdout.strip()[-300:], made.stderr.strip()[-300:])
    attached = sh("/usr/bin/hdiutil", "attach", "-nobrowse", "-noverify", "-noautoopen", image, check_rc=False)
    for line in attached.stdout.splitlines():
        if "/Volumes/" in line:
            return Path(line.split("\t")[-1].strip()), None
    return None, "it did not mount: %s %s" % (attached.stdout.strip()[-300:], attached.stderr.strip()[-300:])


@scenario
def s14_other_volumes():
    """Apps on another disk (and on one that cannot swap two folders in one step) update the same way."""
    print("\n== apps on other disks ==")
    zip5 = make_release_zip("volumes", "0.5.0")
    feed = Feed(Path(WORK) / "feed-volumes")
    feed.publish("0.5.0", zip5)
    for fs in ("APFS", "HFS+"):
        mount, why = mount_disk(fs)
        if not mount:
            bad("a %s disk image could not be made and mounted" % fs, None, why)
            continue
        try:
            for which in ("game", "settings"):
                tag = "[%s, %s app on the disk image]" % (fs, which)
                w = World("volume-%s-%s" % (fs.replace("+", "plus"), which))
                holder = mount / ("Apps-" + which)
                holder.mkdir()
                app = w.game if which == "game" else w.settings
                moved = holder / app.name
                sh("/usr/bin/ditto", app, moved)
                shutil.rmtree(app)
                if which == "game":
                    w.game = moved
                else:
                    w.settings = moved
                p, out = w.run("--update", feed_url=feed.url)
                check("%s one app on each of two disks: updated" % tag, (0, "updated"), (p.returncode, out.get("result")))
                if out.get("result") != "updated":
                    print("        the program said: %s" % out.get("error"), flush=True)
                check("%s   ... both apps 0.5.0" % tag, ("0.5.0", "0.5.0"), (marker(w.game), marker(w.settings)))
                check("%s   ... nothing hidden left on either disk" % tag, ([], []), (hidden_leftovers(holder), hidden_leftovers(w.apps)))
                check("%s   ... the old apps were kept, both" % tag, 2, len(w.retired()))
                check("%s   ... the player's files untouched" % tag, True, w.player_untouched())
        finally:
            sh("/usr/bin/hdiutil", "detach", "-force", mount, check_rc=False)


@scenario
def s15_manifest_tool():
    """make-update-manifest.py makes a manifest the Settings app in the zip accepts, and refuses what it should."""
    print("\n== the release-side tool ==")
    zip5 = make_release_zip("tool", "0.5.0")
    out_dir = Path(WORK) / "tool-out"
    trusted = Path(WORK) / "trusted-key.txt"
    trusted.write_text("# test key\n" + KEY[1] + "\n")
    notes = Path(WORK) / "notes.txt"
    notes.write_text("Saved games can be renamed and deleted.\n")
    base = [sys.executable, str(MANIFEST_TOOL), str(zip5), "--out", str(out_dir), "--key", KEY[0],
            "--trusted-key-file", str(trusted), "--sign-tool", str(SIGN_TOOL), "--released", "2026-11-30",
            "--notes-file", str(notes)]
    p = subprocess.run(base, capture_output=True, text=True, env={k: v for k, v in os.environ.items() if not k.startswith("BW_")})
    check("the tool succeeds on a good zip", 0, p.returncode)
    if p.returncode != 0:
        print(p.stdout + p.stderr)
    truth("  ... and says the Settings app in the zip accepts it", "accepts the signature and the zip" in p.stdout, p.stdout)
    manifest = json.loads((out_dir / "update.json").read_text())
    check("  ... the manifest carries the zip's own size and SHA-256",
          (zip5.stat().st_size, sha256_file(zip5), zip5.name), (manifest["zip"]["size"], manifest["zip"]["sha256"], manifest["zip"]["name"]))
    check("  ... the version, date and minimum system", ("0.5.0", "2026-11-30", "13.0"),
          (manifest["version"], manifest["released"], manifest["minimumSystemVersion"]))
    p2 = subprocess.run(base, capture_output=True, text=True)
    check("it will not replace an existing manifest without --force", 1, p2.returncode)
    first_bytes = (out_dir / "update.json").read_bytes()
    p3 = subprocess.run(base + ["--force"], capture_output=True, text=True)
    check("with --force it will", 0, p3.returncode)
    check("the same inputs give the same manifest bytes", first_bytes, (out_dir / "update.json").read_bytes())
    # and the result really is installable: a feed made from the tool's own files
    w = World("tool")
    feed = Feed(Path(WORK) / "feed-tool")
    (feed.root / "releases/latest/download").mkdir(parents=True)
    (feed.root / "releases/download/v0.5.0").mkdir(parents=True)
    for f in ("update.json", "update.json.sig"):
        shutil.copyfile(out_dir / f, feed.root / "releases/latest/download" / f)
    shutil.copyfile(zip5, feed.root / "releases/download/v0.5.0" / zip5.name)
    p, out = w.run("--update", feed_url=feed.url)
    check("an update from the tool's own files installs", (0, "updated"), (p.returncode, out.get("result")))
    # things the tool must refuse
    other = Path(WORK) / "tool-refuse"
    bad_zip = make_release_zip("tool-bad", "0.5.0", settings=dict(pub=KEY2[1]))
    p4 = subprocess.run([sys.executable, str(MANIFEST_TOOL), str(bad_zip), "--out", str(other), "--key", KEY[0],
                         "--trusted-key-file", str(trusted), "--sign-tool", str(SIGN_TOOL)], capture_output=True, text=True)
    check("it refuses a zip whose Settings app trusts another key", 1, p4.returncode)
    check("  ... and writes nothing", [], sorted(os.listdir(other)) if other.exists() else [])
    nokey = make_release_zip("tool-nover", "0.5.0", game=dict(release_version=False))
    p5 = subprocess.run([sys.executable, str(MANIFEST_TOOL), str(nokey), "--out", str(other), "--key", KEY[0],
                         "--trusted-key-file", str(trusted), "--sign-tool", str(SIGN_TOOL)], capture_output=True, text=True)
    check("it refuses a zip whose apps do not carry one release number", 1, p5.returncode)
    p6 = subprocess.run([sys.executable, str(MANIFEST_TOOL), str(zip5), "--out", str(other), "--key", KEY2[0],
                         "--trusted-key-file", str(trusted), "--sign-tool", str(SIGN_TOOL)], capture_output=True, text=True)
    check("it refuses to sign with a key the apps do not trust", 1, p6.returncode)
    p7 = subprocess.run(base[:3] + ["--out", str(other), "--key", KEY[0], "--trusted-key-file", str(trusted), "--sign-tool", str(SIGN_TOOL),
                                    "--version", "0.6.0"], capture_output=True, text=True)
    check("it refuses a --version that is not the apps' number", 1, p7.returncode)
    # a private key inside a git work tree is refused, by the tool and by update-sign itself
    repo_dir = Path(WORK) / "pretend-repo"
    (repo_dir / ".git").mkdir(parents=True)
    shutil.copyfile(KEY[0], repo_dir / "key")
    shutil.copyfile(KEY[0], repo_dir / "key-link-target")
    p8 = subprocess.run(base[:3] + ["--out", str(Path(WORK) / "tool-git"), "--key", str(repo_dir / "key"), "--trusted-key-file", str(trusted),
                                    "--sign-tool", str(SIGN_TOOL)], capture_output=True, text=True)
    check("the tool refuses a signing key that sits inside a git work tree", 1, p8.returncode)
    truth("  ... and says so", "git work tree" in p8.stderr, p8.stderr)
    check("  ... and writes nothing", False, (Path(WORK) / "tool-git/update.json").exists())
    os.symlink(repo_dir / "key", Path(WORK) / "key-via-link")
    p9 = subprocess.run(base[:3] + ["--out", str(Path(WORK) / "tool-git2"), "--key", str(Path(WORK) / "key-via-link"), "--trusted-key-file", str(trusted),
                                    "--sign-tool", str(SIGN_TOOL)], capture_output=True, text=True)
    check("  ... even when the key is reached through a link", 1, p9.returncode)
    made = sh(SIGN_TOOL, "new-key", repo_dir / "new-key", check_rc=False)
    check("update-sign will not make a key inside a git work tree", (2, False), (made.returncode, (repo_dir / "new-key").exists()))
    signed = sh(SIGN_TOOL, "sign", repo_dir / "key", zip5, Path(WORK) / "x.sig", check_rc=False)
    check("update-sign will not sign with a key inside a git work tree", (2, False), (signed.returncode, (Path(WORK) / "x.sig").exists()))
    outside_key = Path(WORK) / "outside-key"
    shutil.copyfile(KEY[0], outside_key)
    okay = sh(SIGN_TOOL, "sign", outside_key, zip5, Path(WORK) / "y.sig", check_rc=False)
    check("  ... while the same key outside any repository signs", 0, okay.returncode)
    through_link = sh(SIGN_TOOL, "sign", Path(WORK) / "key-via-link", zip5, Path(WORK) / "z.sig", check_rc=False)
    check("update-sign will not sign with a key it reaches through a link into a git work tree", (2, False),
          (through_link.returncode, (Path(WORK) / "z.sig").exists()))


@scenario
def s16_mutation_check():
    """The checks above can fail: a Settings program with one safety check removed lets the bad case through."""
    print("\n== the checks have teeth (mutation) ==")
    src = SETTINGS_SOURCE.read_text()
    twin_zip, twin_bytes = make_twin_zip("mut-sha", "0.5.0")

    def feed_of(tag, zip_path, version="0.5.0", **kw):
        feed = Feed(Path(WORK) / ("feed-mut-" + tag))
        feed.publish(version, zip_path, **kw)
        return feed

    # each case: what the bad release is, how it is published, and how to tell it got through
    def signed_by_another_key(w, tag):
        return dict(url=feed_of(tag, make_release_zip("mut-" + tag, "0.5.0"), key=KEY2).url)

    def same_size_other_contents(w, tag):
        return dict(url=feed_of(tag, twin_zip, zip_bytes=twin_bytes).url)

    def links_that_escape(w, tag):
        return dict(url=feed_of(tag, make_release_zip("mut-" + tag, "0.5.0", game=dict(links=[("out", "/etc/hosts")]))).url)

    def older_release(w, tag):
        return dict(url=feed_of(tag, make_release_zip("mut-" + tag, "0.3.9"), version="0.3.9").url)

    def entry_that_climbs_out(w, tag):
        zip5 = make_release_zip("mut-" + tag, "0.5.0")
        add_entry(zip5, "../mutant-outside/escaped.txt")
        return dict(url=feed_of(tag, zip5).url)

    def game_is_open(w, tag):
        url = feed_of(tag, make_release_zip("mut-" + tag, "0.5.0")).url
        truth("  (the stand-in game is running)", start_stand_in_game(w))
        return dict(url=url, cleanup=lambda: stop_stand_in_game(w))

    def other_identifier(w, tag):
        return dict(url=feed_of(tag, make_release_zip("mut-" + tag, "0.5.0", game=dict(ident="com.example.other"))).url)

    def other_release_number(w, tag):
        return dict(url=feed_of(tag, make_release_zip("mut-" + tag, "0.5.0", game=dict(declared="0.6.0"))).url)

    def broken_seal(w, tag):
        stage = make_stage(Path(WORK) / ("stage-mut-" + tag), "0.5.0")
        payload = stage / GAME_NAME / "Contents/Resources/payload.bin"
        changed = bytearray(payload.read_bytes())
        changed[100] ^= 0xFF
        payload.write_bytes(bytes(changed))
        zip5 = zip_stage(stage, Path(WORK) / ("zips-mut-" + tag) / "Black-and-White-macOS-v0.5.0.zip")
        return dict(url=feed_of(tag, zip5).url)

    def redirect_elsewhere(w, tag):
        zip5 = make_release_zip("mut-" + tag, "0.5.0")
        feed = feed_of(tag, zip5)
        (Path(WORK) / "evil-root").mkdir(exist_ok=True)
        evil = Server(Path(WORK) / "evil-root", None)
        srv = Server(feed.root, "0.5.0")
        srv.state["rules"] = {"/releases/latest/download/update.json": ("redirect", evil.url + "/update.json")}
        return dict(url=srv.url, evil=evil, cleanup=lambda: (srv.stop(), evil.stop()))

    def got_through(w, before, ctx, p, out):
        return out.get("result") == "updated" or w.apps_hash() != before

    def evil_was_asked(w, before, ctx, p, out):
        return bool(ctx["evil"].state["requests"])

    ABSOLUTE_LINK = ('if target.hasPrefix("/") { throw UpdateError.archive("a link points outside the apps (\\(url.lastPathComponent))") }',
                     'if false { throw UpdateError.archive("x") }')
    LINK_LANDING = ('guard landing == owner || landing.hasPrefix(owner + "/") else {', 'guard true || landing == owner else {')
    CODE_SEAL = ("guard seal.status == 0 else {", "guard seal.status == 0 || true else {")

    # (what is removed, the edits, the bad release, how to tell it got through, None for "must get through" or
    #  the words a refusal must still contain when another layer is meant to stop it)
    mutations = [
        ("the signature check always passes",
         [("return k.isValidSignature(signature, for: message)", "_ = k.isValidSignature(signature, for: message); return true")],
         signed_by_another_key, got_through, None),
        ("the SHA-256 comparison is skipped",
         [("guard digest == offer.zipSHA256 else", "guard digest == digest else")],
         same_size_other_contents, got_through, None),
        ("both of the program's own link checks and the code seal check are skipped",
         [ABSOLUTE_LINK, LINK_LANDING, CODE_SEAL],
         links_that_escape, got_through, None),
        ("only the program's own link checks are skipped (the code seal check is another layer)",
         [ABSOLUTE_LINK, LINK_LANDING],
         links_that_escape, got_through, "invalid destination for symbolic link"),
        ("only the code seal check is skipped (the program's own link checks are another layer)",
         [CODE_SEAL],
         links_that_escape, got_through, "outside the apps"),
        ("the rule that only a newer release is offered is dropped",
         [("if let installed = config.installed, offer.version <= installed {",
           "if let installed = config.installed, offer.version <= installed && false {")],
         older_release, got_through, None),
        ("the check of zip entry names is skipped",
         [("static func entryProblem(_ name: String) -> String? {\n", "static func entryProblem(_ name: String) -> String? {\n        if true { return nil }\n")],
         entry_that_climbs_out, got_through, None),
        ("the check that the game is closed always says it is",
         [("@MainActor static func gameIsOpen() -> Bool { Game.isRunning }", "@MainActor static func gameIsOpen() -> Bool { false }")],
         game_is_open, got_through, None),
        ("the check of the apps' bundle identifiers is skipped",
         [('guard plist["CFBundleIdentifier"] as? String == identifier else {',
           'guard true || plist["CFBundleIdentifier"] as? String == identifier else {')],
         other_identifier, got_through, None),
        ("the check of the apps' release number is skipped",
         [("let number = ReleaseNumber(text), number == offer.version else {", "let number = ReleaseNumber(text), number == number else {")],
         other_release_number, got_through, None),
        ("the code seal check is skipped",
         [CODE_SEAL],
         broken_seal, got_through, None),
        ("a redirect to another server is followed",
         [("return !base.isFileURL && url.scheme == base.scheme && url.host == base.host && url.port == base.port",
           "return !base.isFileURL")],
         redirect_elsewhere, evil_was_asked, None),
    ]
    for i, (label, edits, prepare, through, words) in enumerate(mutations):
        mutant_src_text = src
        found = True
        for old, new in edits:
            if mutant_src_text.count(old) != 1:
                bad("mutation %r: the text to change was found %d times" % (label, mutant_src_text.count(old)), 1, mutant_src_text.count(old))
                found = False
                break
            mutant_src_text = mutant_src_text.replace(old, new)
        if not found:
            continue
        mutant_src = Path(WORK) / ("mutant-%d.swift" % i)
        mutant_src.write_text(mutant_src_text)
        mutant_bin = Path(WORK) / ("mutant-%d" % i)
        built = sh("/usr/bin/swiftc", "-O", "-parse-as-library", "-target", "arm64-apple-macos13.0", mutant_src, "-o", mutant_bin, check_rc=False)
        if built.returncode != 0:
            bad("mutation %r did not compile" % label, None, built.stderr[-600:])
            continue
        w = World("mutant-%d" % i)
        shutil.copy2(mutant_bin, w.settings / "Contents/MacOS" / SET_EXE)
        sh("/usr/bin/codesign", "--force", "--sign", "-", w.settings)
        ctx = prepare(w, "m%d" % i)
        try:
            before = w.apps_hash()
            p, out = w.run("--update", feed_url=ctx["url"])
            happened = through(w, before, ctx, p, out)
            detail = (p.returncode, out.get("result"), out.get("error"))
            if words is None:
                truth("with %s, the bad case gets through (so the real check is what stops it)" % label, happened, detail)
            else:
                truth("with %s, the bad case is still refused, with the other layer's words" % label,
                      (not happened) and words in out.get("error", ""), detail)
        finally:
            if ctx.get("cleanup"):
                ctx["cleanup"]()


@scenario
def s17_build_script_rules():
    """build-app.py stamps a release number and the public key into the apps, and refuses a release without them."""
    print("\n== the build script's release rules ==")
    script = APP_DIR / "build-app.py"

    def attempt(name, args, number=None, key=None):
        # The script is copied alone into a folder of its own, so that the two files it reads from beside itself
        # are the test's. Every case here must stop before anything is built (and --out is a scratch folder).
        folder = Path(WORK) / ("build-rules-" + name)
        folder.mkdir()
        for sibling in APP_DIR.glob("*.py"):  # the script imports its neighbours (program_patch.py)
            shutil.copyfile(sibling, folder / sibling.name)
        if number is not None:
            (folder / "RELEASE-VERSION").write_text(number + "\n")
        if key is not None:
            (folder / "update-public-key.txt").write_text("# the key the apps trust\n" + key + "\n")
        p = subprocess.run([sys.executable, str(folder / "build-app.py"), "--out", str(folder / "out")] + args,
                           capture_output=True, text=True, timeout=60)
        return p, folder

    short_key = base64.b64encode(bytes(range(16))).decode()
    refused = [
        ("a release with no release number", "no-number", ["--release"], None, KEY[1], "needs its number"),
        ("a release number that is not one (given)", "bad-given", ["--release", "--release-version", "0.4.x"], None, KEY[1],
         "is not a release number"),
        ("a release number that is not one (in RELEASE-VERSION)", "bad-file", ["--release"], "banana", KEY[1],
         "is not a release number"),
        ("a release with no public key file", "no-key", ["--release"], "0.4.0", None, "update-public-key.txt is missing"),
        ("a release whose key file holds no key", "garbage-key", ["--release"], "0.4.0", "this is not a key",
         "does not hold a public key"),
        ("a release whose key is too short", "short-key", ["--release"], "0.4.0", short_key, "does not hold a public key"),
        ("a release number given to a build that is not a release, with no key file", "number-no-key",
         ["--release-version", "0.4.0"], None, None, "update-public-key.txt is missing"),
    ]
    for label, name, args, number, key, words in refused:
        p, folder = attempt(name, args, number, key)
        check("%s: refused" % label, 1, p.returncode)
        truth("  ... with words that say why", words in p.stderr, p.stderr[-300:])
        truth("  ... and not by a crash", "Traceback" not in p.stderr, p.stderr[-300:])
        check("  ... before anything is built", False, (folder / "out").exists())

    # what the script stamps for a good number and key, and nothing when there is no number
    spec = importlib.util.spec_from_file_location("bw_build_app_rules", script)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    key_file = Path(WORK) / "build-rules-good-key.txt"
    key_file.write_text("# the key the apps trust\n" + KEY[1] + "\n")
    both, settings_only = mod.update_plist_keys("0.4.0", key_file)
    check("a build with a release number gives both apps that number and nothing else", {"BWReleaseVersion": "0.4.0"}, both)
    check("  ... and the Settings app alone the releases page and the key",
          {"BWUpdateRepository": REPO, "BWUpdatePublicKey": KEY[1]}, settings_only)
    check("a build with no release number stamps nothing", ({}, {}), mod.update_plist_keys(None))
    check("a build that is not a release and is given no number has none", None, mod.release_number(None, False))
    check("--release-version is used before RELEASE-VERSION", "0.4.1", mod.release_number("0.4.1", True))
    committed = (APP_DIR / "RELEASE-VERSION").read_text().strip()
    truth("the committed RELEASE-VERSION is a release number", mod.valid_release_number(committed), committed)
    check("  ... and --release reads exactly it", committed, mod.release_number(None, True))
    try:
        committed_key = mod.read_update_key()
        shape = len(base64.b64decode(committed_key, validate=True))
    except SystemExit as e:
        committed_key, shape = None, str(e)
    check("the committed update-public-key.txt holds a 32-byte key", 32, shape)
    shown = kv(sh(SIGN_TOOL, "public", KEY[0]).stdout)
    check("the fingerprint the build script writes for a key is the one update-sign gives it",
          shown.get("fingerprint"), mod.key_fingerprint(KEY[1]))


# ===================================================================================================== main
def build_tools():
    global SETTINGS_BIN, SIGN_TOOL, KEY, KEY2
    if os.environ.get("BW_SETTINGS_BIN"):
        SETTINGS_BIN = Path(os.environ["BW_SETTINGS_BIN"])
    else:
        SETTINGS_BIN = Path(WORK) / "BlackWhiteSettings"
        print("compiling %s ..." % SETTINGS_SOURCE, flush=True)
        sh("/usr/bin/swiftc", "-O", "-parse-as-library", "-target", "arm64-apple-macos13.0", SETTINGS_SOURCE, "-o", SETTINGS_BIN)
    SIGN_TOOL = Path(WORK) / "update-sign"
    sh("/usr/bin/swiftc", "-O", SIGN_SOURCE, "-o", SIGN_TOOL)
    keys = []
    for n in (1, 2):
        path = Path(WORK) / ("test-key-%d" % n)
        out = kv(sh(SIGN_TOOL, "new-key", path).stdout)
        keys.append((path, out["public"]))
    KEY, KEY2 = keys


def main():
    global WORK
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    ap.add_argument("--only", nargs="*", help="run only scenarios whose name contains one of these")
    ap.add_argument("--keep", action="store_true", help="keep the scratch folder")
    ap.add_argument("--list", action="store_true")
    args = ap.parse_args()
    if args.list:
        for fn in SCENARIOS:
            print(fn.__name__, "-", (fn.__doc__ or "").strip().split("\n")[0])
        return 0
    WORK = tempfile.mkdtemp(prefix="bw-update-test.")
    print("scratch folder %s" % WORK)
    started = time.time()
    try:
        build_tools()
        for fn in SCENARIOS:
            if args.only and not any(o in fn.__name__ for o in args.only):
                continue
            try:
                fn()
            except Exception as e:  # a scenario that breaks is a failure, and the rest still run
                import traceback
                traceback.print_exc()
                bad("%s raised %s: %s" % (fn.__name__, type(e).__name__, e))
    finally:
        # nothing may be left immutable or read-only, or the scratch folder could not be removed
        subprocess.run(["/usr/bin/chflags", "-R", "nouchg", WORK], capture_output=True)
        subprocess.run(["/bin/chmod", "-R", "u+rwX", WORK], capture_output=True)
        if not args.keep:
            shutil.rmtree(WORK, ignore_errors=True)
    print("\n%d checks passed, %d failed (%.0f s)" % (passes, failures, time.time() - started))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
