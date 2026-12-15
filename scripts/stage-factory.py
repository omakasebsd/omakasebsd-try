#!/usr/bin/env python3
"""Stage a factory image for the app: dist/guest/factory.json, the image, SHA256SUMS.

The image is a raw disk (NAME.img) or its zstd compression (NAME.img.zst); see
docs/factory-image.md. A raw image is compressed here. Nothing is rewritten
when the output already describes the same image.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

CHUNK = 8 << 20
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
SECTOR = 512
PAGE = 4096


class StageError(RuntimeError):
    pass


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(CHUNK), b""):
            digest.update(block)
    return digest.hexdigest()


def zstd_tool() -> str:
    tool = shutil.which("zstd")
    bundled = Path(__file__).resolve().parents[1] / "macos/.build/qemu-gpu-runtime/bin/zstd"
    if bundled.is_file():
        tool = str(bundled)
    if not tool:
        raise StageError("zstd is required")
    return tool


def raw_digest(zstd: str, compressed: Path) -> tuple[str, int, int, bytes]:
    """The decompressed disk's digest, size, data bytes and first two sectors.

    Data bytes count the 4 KiB blocks that are not all zeros: what the disk
    occupies once decompressed sparsely.
    """
    digest = hashlib.sha256()
    size = 0
    data = 0
    head = b""
    process = subprocess.Popen([zstd, "-q", "-d", "-c", str(compressed)], stdout=subprocess.PIPE)
    assert process.stdout is not None
    for block in iter(lambda: process.stdout.read(CHUNK), b""):
        if len(head) < 2 * SECTOR:
            head += block[: 2 * SECTOR - len(head)]
        digest.update(block)
        size += len(block)
        if block.count(0) != len(block):
            data += sum(
                len(page) for page in (block[i : i + PAGE] for i in range(0, len(block), PAGE))
                if page.count(0) != len(page)
            )
    if process.wait() != 0:
        raise StageError(f"cannot decompress {compressed}")
    return digest.hexdigest(), size, data, head


def check_disk(head: bytes, size: int) -> None:
    if size <= 0 or size % SECTOR:
        raise StageError("the disk size is not a whole number of 512-byte sectors")
    if len(head) < 2 * SECTOR or head[510:512] != b"\x55\xaa" or head[SECTOR : SECTOR + 8] != b"EFI PART":
        raise StageError("the image is not a GPT disk")


def stage(image: Path, output: Path) -> Path:
    image = image.resolve()
    if not image.is_file():
        raise StageError(f"the factory image is missing: {image}")
    if image.name.endswith(".img.zst"):
        stem = image.name[: -len(".img.zst")]
    elif image.name.endswith(".img"):
        stem = image.name[: -len(".img")]
    else:
        raise StageError("the factory image must be named NAME.img or NAME.img.zst")
    if not NAME.fullmatch(stem):
        raise StageError(f"unsupported image name: {image.name}")
    compressed_name = f"{stem}.img.zst"
    manifest_path = output / "factory.json"

    source_stat = image.stat()
    # The app carries factory.json, so the image's path goes in only hashed.
    source_key = hashlib.sha256(
        f"{image}:{source_stat.st_size}:{source_stat.st_mtime_ns}".encode()
    ).hexdigest()
    if manifest_path.is_file():
        try:
            previous = json.loads(manifest_path.read_text())
        except (OSError, json.JSONDecodeError):
            previous = {}
        if previous.get("source") == source_key and (output / compressed_name).is_file():
            return manifest_path

    zstd = zstd_tool()
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".stage-factory.") as scratch_text:
        scratch = Path(scratch_text)
        compressed = scratch / compressed_name
        if image.name.endswith(".img.zst"):
            subprocess.run(["cp", "-c", str(image), str(compressed)], check=True)
        else:
            print(f"[factory] Compressing {image.name}...", file=sys.stderr)
            subprocess.run([zstd, "-q", "-T0", "-10", str(image), "-o", str(compressed)], check=True)
        disk_sha, disk_bytes, data_bytes, head = raw_digest(zstd, compressed)
        check_disk(head, disk_bytes)
        manifest = {
            "format": 1,
            "kind": "omakasebsd-factory",
            "platform": "aarch64",
            "boot": "uefi",
            "source": source_key,
            "disk": {"path": f"{stem}.img", "bytes": disk_bytes, "data_bytes": data_bytes, "sha256": disk_sha},
            "compressed": {
                "path": compressed_name,
                "bytes": compressed.stat().st_size,
                "sha256": sha256_file(compressed),
            },
        }
        (scratch / "factory.json").write_text(json.dumps(manifest, indent=2) + "\n")
        sums = "".join(
            f"{sha256_file(scratch / name)}  {name}\n" for name in (compressed_name, "factory.json")
        )
        (scratch / "SHA256SUMS").write_text(sums)
        for stale in output.iterdir():
            if stale.is_file() or stale.is_symlink():
                stale.unlink()
        for name in (compressed_name, "factory.json", "SHA256SUMS"):
            os.replace(scratch / name, output / name)
    print(f"[factory] Staged {output / compressed_name} (disk {disk_sha[:12]}, {disk_bytes} bytes)", file=sys.stderr)
    return manifest_path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    arguments = parser.parse_args()
    try:
        stage(arguments.image, arguments.output)
    except (StageError, OSError, subprocess.CalledProcessError) as error:
        print(f"stage-factory: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
