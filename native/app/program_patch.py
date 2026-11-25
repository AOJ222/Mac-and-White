#!/usr/bin/env python3
"""Make or apply the program patch that turns the player's own runblack.exe into the one the build runs.

    python3 native/app/program_patch.py make  <disc runblack.exe> <build's runblack.exe> <out.bwpatch>
    python3 native/app/program_patch.py apply <disc runblack.exe> <in.bwpatch> <out runblack.exe>
    python3 native/app/program_patch.py show  <in.bwpatch>
    python3 native/app/program_patch.py name  <disc runblack.exe>      # the patch's file name for it

The program file on the game's disc is in a form the native build cannot run. The app does not
carry the program the build runs: it carries this patch, and the front door applies it at set-up
to the program file taken from the player's own disc or installed copy. The result is checked
against the build's program, byte for byte.

Format (the front door reads the same):
    b"BWPATCH1\\n"
    one line of JSON, then b"\\n": source_sha256, source_size, target_sha256, target_size
    raw DEFLATE (RFC 1951) of the byte-wise XOR of source and target, the source first cut or
    zero-padded to the target's size (another disc pressing's file may differ in size)

One patch serves one pressing. The app carries one per pressing it supports, named
runblack.exe.<first 12 hex digits of the pressing's sha256>.bwpatch.

The patch alone is not the program: it holds the difference between the two files, so it
gives the program only together with the file from the player's copy.
"""
import hashlib
import json
import sys
import zlib
from pathlib import Path

MAGIC = b"BWPATCH1\n"


def _xor(a, b):
    return (int.from_bytes(a, "little") ^ int.from_bytes(b, "little")).to_bytes(len(a), "little")


def _fit(source, size):
    """source cut or zero-padded to size bytes (pressings may differ in size from the target)."""
    return source[:size] + b"\0" * max(0, size - len(source))


def make(source, target):
    """The patch bytes that turn source into target (bytes in, bytes out)."""
    header = {
        "source_sha256": hashlib.sha256(source).hexdigest(),
        "source_size": len(source),
        "target_sha256": hashlib.sha256(target).hexdigest(),
        "target_size": len(target),
    }
    deflate = zlib.compressobj(9, zlib.DEFLATED, -15)
    body = deflate.compress(_xor(_fit(source, len(target)), target)) + deflate.flush()
    return MAGIC + json.dumps(header, sort_keys=True).encode() + b"\n" + body


def read_header(patch):
    """(header dict, offset of the compressed body) of a patch's bytes."""
    if not patch.startswith(MAGIC):
        raise ValueError("not a program patch")
    end = patch.index(b"\n", len(MAGIC))
    return json.loads(patch[len(MAGIC):end]), end + 1


def apply(source, patch):
    """The target bytes from source and a patch; checks both ends against the patch's header."""
    header, at = read_header(patch)
    if len(source) != header["source_size"] or hashlib.sha256(source).hexdigest() != header["source_sha256"]:
        raise ValueError("this program file is not the one the patch was made for")
    delta = zlib.decompress(patch[at:], -15)
    if len(delta) != header["target_size"]:
        raise ValueError("the patch is damaged")
    target = _xor(_fit(source, len(delta)), delta)
    if len(target) != header["target_size"] or hashlib.sha256(target).hexdigest() != header["target_sha256"]:
        raise ValueError("the patched program is not the expected one")
    return target


def main(argv):
    try:
        if len(argv) == 5 and argv[1] == "make":
            Path(argv[4]).write_bytes(make(Path(argv[2]).read_bytes(), Path(argv[3]).read_bytes()))
        elif len(argv) == 5 and argv[1] == "apply":
            Path(argv[4]).write_bytes(apply(Path(argv[2]).read_bytes(), Path(argv[3]).read_bytes()))
        elif len(argv) == 3 and argv[1] == "name":
            print("runblack.exe.%s.bwpatch" % hashlib.sha256(Path(argv[2]).read_bytes()).hexdigest()[:12])
        elif len(argv) == 3 and argv[1] == "show":
            print(json.dumps(read_header(Path(argv[2]).read_bytes())[0], indent=1, sort_keys=True))
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except ValueError as e:
        print("program_patch: %s" % e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
