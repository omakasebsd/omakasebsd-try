#!/usr/bin/env python3
"""Run the patch's portable ICMP regression test without downloading libslirp."""
import hashlib
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

NATIVE = Path(__file__).resolve().parents[1]
PATCH = NATIVE / "patches/libslirp-darwin-icmp-matching.patch"


def added_file(name):
    lines = PATCH.read_text().splitlines(keepends=True)
    start = lines.index(f"+++ b/{name}\n") + 1
    result = []
    for line in lines[start:]:
        if line.startswith("--- ") or line.startswith("diff --git "):
            break
        if line.startswith("@@"):
            continue
        if not line.startswith("+"):
            raise AssertionError(f"expected wholly added file {name}: {line!r}")
        result.append(line[1:])
    return "".join(result)


class ICMPPatchTests(unittest.TestCase):
    def test_portable_packet_matching(self):
        with tempfile.TemporaryDirectory(prefix="omarchy-icmp-test-") as temporary:
            root = Path(temporary)
            (root / "icmp-match.h").write_text(added_file("src/icmp-match.h"))
            source = root / "icmp-match-test.c"
            source.write_text(added_file("test/icmp-match-test.c"))
            binary = root / "icmp-match-test"
            subprocess.run(["cc", "-std=c99", "-Wall", "-Wextra", "-Werror",
                            str(source), "-o", str(binary)], check=True)
            subprocess.run([str(binary)], check=True)

if __name__ == "__main__":
    unittest.main()
