#!/usr/bin/env python3

from __future__ import annotations

from contextlib import redirect_stdout
import hashlib
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


REPOSITORY = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPOSITORY / "scripts"))
SPEC = importlib.util.spec_from_file_location(
    "omakasebsd_build_cache", REPOSITORY / "scripts/build-cache.py"
)
assert SPEC is not None and SPEC.loader is not None
build_cache = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(build_cache)


def make_inputs(root: Path, component: str) -> None:
    for path in build_cache.component_files(root, component):
        if not path.exists():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("fixture\n")


class BuildCacheTests(unittest.TestCase):
    def test_app_fingerprint_tracks_the_factory_and_firmware(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            image = root / "dist/guest/omakasebsd.img.zst"
            firmware = root / "macos/.build/firmware/edk2-aarch64-code.fd"
            for path in (image, firmware):
                path.parent.mkdir(parents=True)
                path.write_text("initial\n")
            make_inputs(root, "app")
            with patch.object(build_cache, "context", return_value={}), \
                    patch.object(build_cache, "build_version", return_value={}), \
                    patch.object(build_cache, "app_external_files", return_value=[]):
                previous = build_cache.fingerprint(root, "app", ["build-app"])
                for path in (image, firmware):
                    path.write_text("updated\n")
                    current = build_cache.fingerprint(root, "app", ["build-app"])
                    self.assertNotEqual(previous, current, path.name)
                    previous = current

    def test_runtime_fingerprint_tracks_patches(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            patch_file = root / "macos/patches/qemu-example.patch"
            patch_file.parent.mkdir(parents=True)
            patch_file.write_text("initial\n")
            make_inputs(root, "runtime")
            with patch.object(build_cache, "context", return_value={}):
                previous = build_cache.fingerprint(root, "runtime", ["build-runtime"])
                patch_file.write_text("updated\n")
                current = build_cache.fingerprint(root, "runtime", ["build-runtime"])
            self.assertNotEqual(previous, current)

    def test_make_orders_components_and_propagates_force(self) -> None:
        def dry_run(*arguments: str) -> str:
            return subprocess.run(
                ["make", "-n", "build", "FACTORY_IMAGE=/nonexistent/test.img.zst", *arguments],
                cwd=REPOSITORY, check=True, text=True,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            ).stdout

        plain = dry_run()
        factory = plain.index("stage-factory.py")
        runtime = plain.index(" runtime --")
        app = plain.index(" app --")
        self.assertLess(factory, app)
        self.assertLess(runtime, app)
        self.assertIn('OMAKASEBSD_DOWNLOAD_CACHE="' + str(REPOSITORY / ".build/downloads") + '"', plain)
        self.assertIn(str(REPOSITORY / "dist/app.noindex/Try OmakaseBSD.app"), plain)
        self.assertNotIn("docker", plain)

        forced = dry_run("FORCE=1")
        self.assertEqual(2, forced.count('OMAKASEBSD_FORCE_BUILD="1"'))
        self.assertIn("build-uefi-firmware.sh", forced)

    def test_development_app_is_excluded_from_spotlight(self) -> None:
        build_script = (REPOSITORY / "macos/build-app.sh").read_text()
        open_script = (REPOSITORY / "macos/open-qemu-gpu.sh").read_text()
        expected = 'app="$repo_dir/dist/app.noindex/Try OmakaseBSD.app"'
        self.assertIn(expected, build_script)
        self.assertIn(expected, open_script)
        self.assertNotIn(".metadata_never_index", build_script)

    def test_runtime_file_manifest_is_the_single_validated_closure(self) -> None:
        manifest = REPOSITORY / "macos/runtime-files.txt"
        expected = frozenset(manifest.read_text(encoding="ascii").splitlines())
        self.assertEqual(expected, build_cache.RUNTIME_FILES)
        self.assertIn("bin/qemu-system-aarch64", expected)
        self.assertIn("bin/zstd", expected)
        self.assertIn("lib/libusb-1.0.0.dylib", expected)
        self.assertFalse(any("SDL" in name or "epoxy" in name for name in expected))

        with tempfile.TemporaryDirectory() as temporary:
            invalid = Path(temporary) / "runtime-files.txt"
            for contents in ("", "bin/tool\nbin/tool\n", "../outside\n", "bin//tool\n", "lib/nested/tool\n"):
                invalid.write_text(contents, encoding="ascii")
                with self.assertRaises(RuntimeError):
                    build_cache.read_runtime_manifest(invalid)

    def test_pinned_downloads_are_kept_and_verified(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary)
            archive = work / "fresh/qemu-1.tar.gz"
            archive.parent.mkdir()
            archive.write_bytes(b"pinned archive\n")
            pin = hashlib.sha256(b"pinned archive\n").hexdigest()
            script = f"""
                set -euo pipefail
                log() {{ :; }}; die() {{ echo "$*" >&2; exit 1; }}
                source "{REPOSITORY / 'macos/pinned-runtime-bottles.sh'}"
                pinned_download_to_cache "{archive}"
                mkdir -p "{work}/out"
                pinned_download_from_cache {pin} "{work}/out/qemu-1.tar.gz" && echo hit
                pinned_download_from_cache {'0' * 64} "{work}/out/other.tar.gz" || echo "wrong pin misses"
            """
            environment = {**os.environ, "OMAKASEBSD_DOWNLOAD_CACHE": str(work / "cache")}
            result = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=True, env=environment)
            self.assertEqual(result.stdout.split("\n")[:2], ["hit", "wrong pin misses"])
            (work / "cache/qemu-1.tar.gz").write_bytes(b"tampered\n")
            missed = subprocess.run(["bash", "-c", script.replace("pinned_download_to_cache", ": ")],
                                    capture_output=True, text=True, check=True, env=environment)
            self.assertNotIn("hit", missed.stdout)

    def test_app_validation_requires_packaged_icon(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            app = root / "dist/app.noindex/Try OmakaseBSD.app"
            for relative in (
                "Contents/MacOS/omakasebsd-vm-helper",
                "Contents/Resources/runtime/bin/Try OmakaseBSD",
                "Contents/Resources/guest/factory.json",
                "Contents/Resources/firmware/edk2-aarch64-code.fd",
            ):
                path = app / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"fixture\n")
            with self.assertRaisesRegex(build_cache.CacheError, "app bundle is missing or unsafe"):
                build_cache.validate_app(root, None)

    def test_state_write_is_readable_and_replaces_old_state(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            state = Path(temporary) / "state/component.json"
            first = {"schemaVersion": build_cache.SCHEMA_VERSION, "fingerprint": "one"}
            second = {"schemaVersion": build_cache.SCHEMA_VERSION, "fingerprint": "two"}
            build_cache.write_state(state, first)
            self.assertEqual(first, build_cache.read_state(state))
            build_cache.write_state(state, second)
            self.assertEqual(second, build_cache.read_state(state))

    def test_cached_runner_skips_rebuilds_and_never_stamps_bad_builds(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "macos").mkdir()
            (root / "macos/Info.plist").write_text("fixture\n")
            make_inputs(root, "app")
            state_dir = root / ".build/state"
            counter = root / "build-count"
            builder = (
                "import sys; from pathlib import Path; p = Path(sys.argv[1]); "
                "p.write_text(str(int(p.read_text()) + 1 if p.exists() else 1)); "
                "raise SystemExit(23 if sys.argv[2] == 'fail' else 0)"
            )

            def invoke(mode: str = "good", *, force: bool = False) -> None:
                command = [sys.executable, "-c", builder, str(counter), mode]
                with redirect_stdout(io.StringIO()), \
                        patch.object(build_cache, "context", return_value={}), \
                        patch.object(build_cache, "build_version", return_value={}), \
                        patch.object(build_cache, "app_external_files", return_value=[]), \
                        patch.object(build_cache, "validate_outputs", return_value={}):
                    build_cache.run(root, state_dir, "app", command, force)

            invoke()
            invoke()
            self.assertEqual("1", counter.read_text())
            (root / "macos/Info.plist").write_text("edited\n")
            invoke()
            self.assertEqual("2", counter.read_text())
            invoke(force=True)
            self.assertEqual("3", counter.read_text())
            with self.assertRaisesRegex(build_cache.CacheError, "exit status 23"):
                invoke("fail")
            self.assertFalse((state_dir / "app.json").exists())


if __name__ == "__main__":
    unittest.main()
