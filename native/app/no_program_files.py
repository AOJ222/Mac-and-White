#!/usr/bin/env python3
"""Checks that a download holds no program file of the game.

    python3 native/app/no_program_files.py check <folder> --originals <file-or-folder>...
                                            [--manifest <game-manifest.json>...] [--list-longest N]
    python3 native/app/no_program_files.py selftest

<folder> is what a person gets: the built apps, or the unpacked zip. --originals names the game's
program files as they exist on the building Mac: every form the app is built from or patches
(a folder is searched for .exe and .dll files). --manifest names the manifests of the app; the
checksum of every content file they list counts as a file of the game too.

A folder passes only when none of these is true of any file in it:

  copy      its sha256 is the sha256 of one of the originals, or of a file a manifest lists (content
            files under 512 bytes are left out of that list: an empty or tiny file means nothing);
  program   it is a Windows program of any kind (a "MZ" header with a PE signature after it);
  run       it holds a run of 512 or more identical bytes found in one of the originals, at any place
            and in any file (a copy of a program, or of a large part of one, inside a bigger file);
  patch     a patch file carries, as its starting point, a file that is itself in the folder.

The run test indexes 16-byte windows of the originals, every 128 bytes, and looks for each of them at every
byte of every file; a candidate is then compared byte for byte in both directions. Windows of fewer than
10 different bytes (padding, zeros) are not used, so a run made only of such bytes is not found. A run
shorter than 512 bytes is not reported, but the longest one found in each file can be listed
(--list-longest): it is a lower bound, because a run shorter than about 150 bytes may hold no window.

The check proves the absence of copies; it does not decide what counts as a copy of the game in law.
Exit status 0 when nothing is found, 1 otherwise.
"""
import argparse
import hashlib
import json
import os
import sys
import tempfile
import time
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import program_patch  # noqa: E402

RUN_MIN = 512             # bytes: a run this long, identical to one in an original, is a copy
STRIDE = 128              # a window of each original is indexed every STRIDE bytes
KEY_LEN = 16              # bytes in a window
MIN_DISTINCT = 10         # a window with fewer different byte values is padding and is not used
CONTENT_MIN_SIZE = 512    # content files smaller than this are not matched by checksum
CHUNK = 1 << 21           # windows looked up at a time
VERIFY_CAP = 8 << 20      # a candidate run is measured up to this many bytes each way
MAX_VERIFY = 400_000      # candidates measured in one file, at most (a file past it is reported as such)
SHOW_RUNS = 3             # runs listed for one file (the longest); the rest are counted in one line
PROGRAM_SUFFIXES = (".exe", ".dll")
MIX = np.uint64(0x9E3779B97F4A7C15)


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def is_windows_program(path):
    """A Windows program or library of any kind: "MZ", and the PE signature where the header points."""
    try:
        with open(path, "rb") as f:
            head = f.read(64)
            if len(head) < 64 or head[:2] != b"MZ":
                return False
            offset = int.from_bytes(head[60:64], "little")
            f.seek(offset)
            return f.read(4) == b"PE\0\0"
    except OSError:
        return False


def expand_originals(paths):
    """Files named, and the .exe and .dll files inside folders named, without repeats."""
    found, seen = [], set()
    for raw in paths:
        p = Path(raw)
        if p.is_dir():
            files = sorted(f for f in p.rglob("*") if f.is_file() and f.suffix.lower() in PROGRAM_SUFFIXES)
        elif p.is_file():
            files = [p]
        else:
            raise SystemExit("an original named for the check is not there: %s" % p)
        for f in files:
            key = f.resolve()
            if key not in seen:
                seen.add(key)
                found.append(f)
    return found


def manifest_hashes(paths):
    """sha256 -> a name, for the content and program files the manifests list (and the forms they accept)."""
    found = {}
    for raw in paths:
        manifest = json.loads(Path(raw).read_text())
        for entry in list(manifest.get("files", [])) + list(manifest.get("program", [])):
            for sha, size in [(entry.get("sha256"), entry.get("size", 0))] + \
                             [(v.get("sha256"), v.get("size", 0)) for v in entry.get("variants", [])]:
                if sha and size >= CONTENT_MIN_SIZE:
                    found.setdefault(sha, "%s (%s)" % (entry.get("dest", "?"), Path(raw).name))
    return found


class Index:
    """The windows of the originals, sorted by fingerprint."""

    def __init__(self, originals):
        self.names, self.data, self.shas = [], [], {}
        keys, forms, places = [], [], []
        for path in originals:
            data = Path(path).read_bytes()
            sha = hashlib.sha256(data).hexdigest()
            if sha in self.shas:
                continue
            number = len(self.data)
            self.names.append(Path(path).name)
            self.data.append(np.frombuffer(data, dtype=np.uint8))
            self.shas[sha] = Path(path).name
            m = (len(data) - KEY_LEN) // STRIDE + 1
            if m <= 0:
                continue
            k0 = np.ndarray(shape=(m,), dtype=np.uint64, buffer=data, offset=0, strides=(STRIDE,))
            k1 = np.ndarray(shape=(m,), dtype=np.uint64, buffer=data, offset=8, strides=(STRIDE,))
            window = np.ndarray(shape=(m, KEY_LEN), dtype=np.uint8, buffer=data, offset=0, strides=(STRIDE, 1))
            ordered = np.sort(window, axis=1)
            distinct = 1 + (ordered[:, 1:] != ordered[:, :-1]).sum(axis=1)
            good = distinct >= MIN_DISTINCT
            keys.append(np.multiply(k0[good], MIX, dtype=np.uint64) + k1[good])
            places.append(np.nonzero(good)[0].astype(np.int64) * STRIDE)
            forms.append(np.full(int(good.sum()), number, dtype=np.int32))
        if keys:
            keys, forms, places = np.concatenate(keys), np.concatenate(forms), np.concatenate(places)
            order = np.argsort(keys, kind="stable")
            self.keys, self.forms, self.places = keys[order], forms[order], places[order]
        else:
            self.keys = np.zeros(0, dtype=np.uint64)
            self.forms = np.zeros(0, dtype=np.int32)
            self.places = np.zeros(0, dtype=np.int64)

    def __len__(self):
        return len(self.keys)


def equal_bytes(a, a_at, b, b_at, limit, step):
    """How many bytes, up to limit, a[a_at], a[a_at + step], ... and b[b_at], ... have in common, from the start.

    The comparison goes in blocks that double in size, so a run that ends after a few bytes costs a few bytes.
    """
    done, block = 0, 64
    while done < limit:
        k = min(block, limit - done)
        if step > 0:
            x, y = a[a_at + done:a_at + done + k], b[b_at + done:b_at + done + k]
        else:
            x = a[a_at - done - k + 1:a_at - done + 1][::-1]
            y = b[b_at - done - k + 1:b_at - done + 1][::-1]
        different = np.flatnonzero(np.asarray(x) != np.asarray(y))
        if len(different):
            return done + int(different[0])
        done += k
        block = min(block * 2, 1 << 20)
    return done


def common_run(form, place, mm, offset):
    """The length of the run of equal bytes that holds form[place] and mm[offset], and how far back it starts."""
    ahead = equal_bytes(form, place, mm, offset, min(VERIFY_CAP, len(form) - place, len(mm) - offset), 1)
    back = equal_bytes(form, place - 1, mm, offset - 1, min(VERIFY_CAP, place, offset), -1)
    return ahead + back, back


def scan_file(path, index):
    """(runs of RUN_MIN bytes or more, longest run seen, whether the candidate limit was hit).

    A run is (offset in the file, name of the original, offset in it, length).
    """
    size = os.path.getsize(path)
    if size < RUN_MIN or not len(index):
        return [], 0, False
    mm = np.memmap(path, dtype=np.uint8, mode="r")
    runs, longest, covered, verified, capped = [], 0, {}, 0, False
    for start in range(0, size - KEY_LEN + 1, CHUNK):
        count = min(CHUNK, size - KEY_LEN + 1 - start)
        w0 = np.array(np.ndarray(shape=(count,), dtype=np.uint64, buffer=mm, offset=start, strides=(1,)))
        w1 = np.array(np.ndarray(shape=(count,), dtype=np.uint64, buffer=mm, offset=start + 8, strides=(1,)))
        query = np.multiply(w0, MIX, dtype=np.uint64) + w1
        at = np.searchsorted(index.keys, query)
        at[at == len(index.keys)] = 0
        for h in np.nonzero(index.keys[at] == query)[0]:
            offset = start + int(h)
            lo = int(np.searchsorted(index.keys, query[h], "left"))
            hi = int(np.searchsorted(index.keys, query[h], "right"))
            for j in range(lo, hi):
                form, place = int(index.forms[j]), int(index.places[j])
                diagonal = (form, offset - place)
                if covered.get(diagonal, -1) > offset:
                    continue
                if verified >= MAX_VERIFY:
                    capped = True
                    break
                verified += 1
                length, back = common_run(index.data[form], place, mm, offset)
                longest = max(longest, length)
                covered[diagonal] = offset - back + length
                if length >= RUN_MIN:
                    runs.append((offset - back, index.names[form], place - back, length))
            if capped:
                break
        if capped:
            break
    del mm
    return runs, longest, capped


def check(root, originals, manifests=(), list_longest=0, out=print):
    """Problems (one line each) for the files under root, and a summary dictionary."""
    root = Path(root)
    problems = []
    started = time.time()
    forms = expand_originals(originals)
    index = Index(forms)
    content = manifest_hashes(manifests)
    files = sorted(p for p in root.rglob("*") if p.is_file() and not p.is_symlink())
    scanned = 0
    longest = []
    hashes = {}
    copies = set()
    for path in files:
        rel = path.relative_to(root)
        sha = sha256_of(path)
        hashes[path] = sha
        if sha in index.shas:
            problems.append("copy: %s is the original %s, byte for byte" % (rel, index.shas[sha]))
            copies.add(path)
        elif sha in content and path.stat().st_size >= CONTENT_MIN_SIZE:
            problems.append("copy: %s is the game file %s, byte for byte" % (rel, content[sha]))
            copies.add(path)
        if is_windows_program(path):
            problems.append("program: %s is a Windows program or library" % rel)
    for path in files:
        rel = path.relative_to(root)
        scanned += path.stat().st_size
        if path in copies:
            continue  # the copy finding already says the whole file is the original's
        runs, longest_here, capped = scan_file(path, index)
        if longest_here:
            longest.append((longest_here, str(rel)))
        best = {}  # one run per place in the file: the longest any original gives
        for run in runs:
            if run[0] not in best or run[3] > best[run[0]][3]:
                best[run[0]] = run
        runs = sorted(best.values(), key=lambda r: r[3], reverse=True)
        for offset, name, place, length in runs[:SHOW_RUNS]:
            problems.append("run: %s holds %d identical bytes from %s (at 0x%x, in the original at 0x%x)"
                            % (rel, length, name, offset, place))
        if len(runs) > SHOW_RUNS:
            problems.append("run: %s holds %d more runs of %d bytes or more from the originals (%d bytes in all)"
                            % (rel, len(runs) - SHOW_RUNS, RUN_MIN, sum(r[3] for r in runs[SHOW_RUNS:])))
        if capped:
            problems.append("run: %s had more candidates than the check measures (%d); inspect it" % (rel, MAX_VERIFY))
    on_disk = set(hashes.values())
    for path in files:
        if path.name.endswith(".bwpatch"):
            rel = path.relative_to(root)
            try:
                header = program_patch.read_header(path.read_bytes())[0]
            except Exception as error:  # a patch that cannot be read is a finding in itself
                problems.append("patch: %s cannot be read (%s)" % (rel, error))
                continue
            if header.get("source_sha256") in on_disk:
                problems.append("patch: %s starts from a file that is itself in the folder" % rel)
            if header.get("target_sha256") in on_disk:
                problems.append("patch: %s makes a file that is itself in the folder" % rel)
    longest.sort(reverse=True)
    summary = {
        "files": len(files), "bytes": scanned, "originals": len(forms),
        "original_bytes": sum(len(d) for d in index.data), "windows": len(index),
        "manifest_hashes": len(content), "seconds": round(time.time() - started, 1),
        "longest": longest[:list_longest],
    }
    return problems, summary


def selftest():
    """Seeded controls: a clean folder passes, and each kind of copy is caught on its own."""
    import random
    import shutil
    failures = []

    def expect(label, condition):
        print("  %s  %s" % ("ok  " if condition else "FAIL", label))
        if not condition:
            failures.append(label)

    rng = random.Random(7)

    def noise(n):
        return bytes(rng.getrandbits(8) for _ in range(n))

    def program(n):
        body = bytearray(noise(n))
        body[0:2] = b"MZ"
        body[60:64] = (128).to_bytes(4, "little")
        body[128:132] = b"PE\0\0"
        return bytes(body)

    with tempfile.TemporaryDirectory(prefix="bw-no-program-files-") as tmp:
        tmp = Path(tmp)
        orig = tmp / "orig"
        orig.mkdir()
        exe, dll = program(300_000), program(120_000)
        (orig / "game.exe").write_bytes(exe)
        (orig / "lib.dll").write_bytes(dll)
        newer = bytearray(exe)
        for at in range(1000, len(newer) - 5000, 20_000):
            newer[at:at + 400] = noise(400)
        manifest = tmp / "manifest.json"
        content_file = noise(4000)
        manifest.write_text(json.dumps({"format": 2, "files": [
            {"dest": "Data/thing.raw", "size": len(content_file), "sha256": hashlib.sha256(content_file).hexdigest()}],
            "program": []}))

        def fresh(name):
            d = tmp / name
            d.mkdir()
            (d / "blob.bin").write_bytes(noise(2_000_000))
            (d / "notes.txt").write_text("nothing of the game is here\n")
            (d / "game.exe.bwpatch").write_bytes(program_patch.make(exe, bytes(newer)))
            return d

        def run(d):
            problems, _ = check(d, [orig], [manifest])
            return problems

        clean = fresh("clean")
        expect("a clean folder, with a patch made from an original, passes", run(clean) == [])

        d = fresh("copy")
        shutil.copy(orig / "lib.dll", d / "libfoo.dylib")
        found = run(d)
        expect("a renamed copy of an original is found by its checksum", any(p.startswith("copy:") and "lib.dll" in p for p in found))
        expect("...and as a Windows program", any(p.startswith("program:") for p in found))
        expect("...and its runs are not listed again", not any(p.startswith("run:") for p in found))

        d = fresh("pieces")
        blob = bytearray((d / "blob.bin").read_bytes())
        for k in range(12):
            blob[50_000 + k * 20_000:50_000 + k * 20_000 + 700] = exe[10_000 + k * 9_000:10_000 + k * 9_000 + 700]
        (d / "blob.bin").write_bytes(bytes(blob))
        found = run(d)
        expect("twelve separate pieces of an original are a finding", len(found) > 0 and all(p.startswith("run:") for p in found))
        expect("...listed as three runs and a count of the other nine",
               len(found) == SHOW_RUNS + 1 and "9 more runs" in found[-1])

        d = fresh("slice")
        blob = bytearray((d / "blob.bin").read_bytes())
        blob[100_003:100_003 + 4096] = exe[50_000:50_000 + 4096]
        (d / "blob.bin").write_bytes(bytes(blob))
        found = run(d)
        expect("4096 bytes of an original inside a bigger file are found", any(p.startswith("run:") and "game.exe" in p for p in found))
        expect("...and nothing else is reported for it", all(p.startswith("run:") for p in found))

        d = fresh("short")
        blob = bytearray((d / "blob.bin").read_bytes())
        blob[100_003:100_003 + 300] = exe[50_000:50_000 + 300]
        (d / "blob.bin").write_bytes(bytes(blob))
        expect("300 bytes of an original (under the 512 limit) are not a finding", run(d) == [])

        d = fresh("program")
        (d / "tool.bin").write_bytes(program(50_000))
        found = run(d)
        expect("a Windows program of any origin is found", any(p.startswith("program:") for p in found))

        d = fresh("content")
        (d / "Data").mkdir()
        (d / "Data" / "other.raw").write_bytes(content_file)
        found = run(d)
        expect("a content file of the game is found by the manifest's checksum", any("Data/thing.raw" in p for p in found))

        d = fresh("source")
        (d / "kept.bin").write_bytes(exe)
        found = run(d)
        expect("a patch shipped beside its own starting point is found", any(p.startswith("patch:") for p in found))
    print("selftest: %s" % ("all seeded controls behaved" if not failures else "%d failed" % len(failures)))
    return 1 if failures else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="command", required=True)
    c = sub.add_parser("check")
    c.add_argument("folder")
    c.add_argument("--originals", nargs="+", required=True)
    c.add_argument("--manifest", nargs="+", default=[])
    c.add_argument("--list-longest", type=int, default=0)
    sub.add_parser("selftest")
    args = ap.parse_args()
    if args.command == "selftest":
        sys.exit(selftest())
    problems, summary = check(args.folder, args.originals, args.manifest, args.list_longest)
    print("%d files, %.0f MiB scanned against %d original files (%.1f MiB, %d windows) and %d manifest checksums, %.0f s"
          % (summary["files"], summary["bytes"] / 2**20, summary["originals"], summary["original_bytes"] / 2**20,
             summary["windows"], summary["manifest_hashes"], summary["seconds"]))
    for length, name in summary["longest"]:
        print("  longest shared run found in %s: %d bytes" % (name, length))
    for p in problems:
        print("FAIL " + p)
    print("RESULT: %s" % ("no program file of the game is in the folder" if not problems else "%d finding(s)" % len(problems)))
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
