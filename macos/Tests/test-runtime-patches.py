#!/usr/bin/env python3
"""The runtime build applies every pinned patch, in order, and nothing else."""

from __future__ import annotations

import hashlib
from pathlib import Path
import re
import unittest

MACOS = Path(__file__).resolve().parents[1]
BUILDER = (MACOS / "build-qemu-gpu-runtime.sh").read_text(encoding="utf-8")


def table(function: str) -> list[tuple[str, str]]:
    match = re.search(function + r"\(\) \{\n  cat <<'EOF'\n(.*?)\nEOF\n\}", BUILDER, re.S)
    assert match, function
    return [tuple(line.split()) for line in match.group(1).splitlines()]


class RuntimePatchTests(unittest.TestCase):
    def test_every_pinned_patch_exists_with_its_digest(self) -> None:
        for name, digest in table("qemu_patches") + table("slirp_patches"):
            with self.subTest(patch=name):
                path = MACOS / "patches" / name
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), digest)

    def test_every_runtime_patch_is_pinned(self) -> None:
        pinned = {name for name, _ in table("qemu_patches") + table("slirp_patches")}
        present = {path.name for path in (MACOS / "patches").glob("*.patch")
                   if path.name.startswith(("qemu-", "libslirp-"))}
        self.assertEqual(present, pinned)

    def test_the_omakasebsd_patches_come_last(self) -> None:
        names = [name for name, _ in table("qemu_patches")]
        self.assertEqual(names[-7:], ["qemu-cocoa-without-opengl.patch", "qemu-omakasebsd-identity.patch",
                                      "qemu-cocoa-quit-powers-down.patch",
                                      "qemu-bochs-display-follows-window.patch",
                                      "qemu-cocoa-whole-pixel-scaling.patch",
                                      "qemu-cocoa-guest-draws-pointer.patch",
                                      "qemu-cocoa-top-bar.patch"])
        self.assertLess(names.index("qemu-cocoa-full-grab-focus.patch"), names.index("qemu-cocoa-full-grab-reenable.patch"))
        self.assertLess(names.index("qemu-hvf-free-page-reclaim.patch"), names.index("qemu-hvf-mapped-sections.patch"))
        self.assertEqual(names.index("qemu-cocoa-release-key.patch"), len(names) - 8)

    def test_no_virgl_audio_or_9p(self) -> None:
        names = " ".join(name for name, _ in table("qemu_patches"))
        for dropped in ("virgl", "sdl-audio", "hda", "9p", "fence-poll"):
            self.assertNotIn(dropped, names)
        self.assertIn("--disable-opengl", BUILDER)
        self.assertIn("--audio-drv-list=", BUILDER)


if __name__ == "__main__":
    unittest.main()
