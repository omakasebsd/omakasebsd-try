#!/usr/bin/env python3

from __future__ import annotations

import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPOSITORY = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("stage_factory", REPOSITORY / "scripts/stage-factory.py")
assert SPEC is not None and SPEC.loader is not None
stage_factory = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(stage_factory)


def gpt_disk(path: Path, sectors: int = 2048) -> bytes:
    data = bytearray(sectors * 512)
    data[510:512] = b"\x55\xaa"
    data[512:520] = b"EFI PART"
    data[4096:4100] = b"data"
    path.write_bytes(bytes(data))
    return bytes(data)


@unittest.skipUnless(shutil.which("zstd"), "zstd is required")
class StageFactoryTests(unittest.TestCase):
    def test_raw_and_compressed_images_give_the_same_manifest(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary)
            raw = work / "test-disk.img"
            disk = gpt_disk(raw)
            output = work / "dist/guest"
            stage_factory.stage(raw, output)
            manifest = json.loads((output / "factory.json").read_text())
            self.assertEqual(manifest["kind"], "omakasebsd-factory")
            self.assertEqual(manifest["format"], 1)
            self.assertEqual(manifest["boot"], "uefi")
            self.assertEqual(manifest["disk"]["bytes"], len(disk))
            # Blocks 0 (the MBR and GPT header) and 1 (the "data" at 4096).
            self.assertEqual(manifest["disk"]["data_bytes"], 2 * 4096)
            self.assertEqual(manifest["disk"]["sha256"], hashlib.sha256(disk).hexdigest())
            compressed = output / manifest["compressed"]["path"]
            self.assertEqual(compressed.name, "test-disk.img.zst")
            self.assertEqual(manifest["compressed"]["sha256"], hashlib.sha256(compressed.read_bytes()).hexdigest())
            sums = (output / "SHA256SUMS").read_text()
            self.assertIn("  factory.json\n", sums)
            self.assertIn("  test-disk.img.zst\n", sums)

            separate = work / "zst"
            separate.mkdir()
            shutil.copy(compressed, separate / compressed.name)
            second = work / "second"
            stage_factory.stage(separate / compressed.name, second)
            again = json.loads((second / "factory.json").read_text())
            self.assertEqual(again["disk"], manifest["disk"])

    def test_an_unchanged_image_is_not_staged_again(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary)
            raw = work / "disk.img"
            gpt_disk(raw)
            output = work / "out"
            stage_factory.stage(raw, output)
            before = (output / "disk.img.zst").stat().st_mtime_ns
            stage_factory.stage(raw, output)
            self.assertEqual(before, (output / "disk.img.zst").stat().st_mtime_ns)

    def test_non_gpt_and_badly_named_images_are_refused(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary)
            plain = work / "plain.img"
            plain.write_bytes(bytes(4096))
            with self.assertRaisesRegex(stage_factory.StageError, "not a GPT disk"):
                stage_factory.stage(plain, work / "out")
            other = work / "disk.raw"
            other.write_bytes(bytes(4096))
            with self.assertRaisesRegex(stage_factory.StageError, "NAME.img"):
                stage_factory.stage(other, work / "out")

    def test_the_launcher_accepts_what_is_staged(self) -> None:
        launcher = (REPOSITORY / "macos/run-qemu-gpu.sh").read_text()
        self.assertIn("$(factory_field kind) == omakasebsd-factory", launcher)
        self.assertIn("$(factory_field boot) == uefi ]]", launcher)
        swift = (REPOSITORY / "macos/Sources/OmarchyVMHelper/QEMUGPULauncher.swift").read_text()
        self.assertIn('manifest["kind"] as? String == "omakasebsd-factory"', swift)


if __name__ == "__main__":
    unittest.main()
