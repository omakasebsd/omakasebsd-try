#!/usr/bin/env python3
"""Resolve the Git version used by app stamping and build caching."""

from __future__ import annotations

import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import sys

TAG_PREFIX = "omakasebsd-v"


def build_version(root: Path) -> dict[str, str] | None:
    def git(*arguments: str) -> str:
        return subprocess.check_output(
            ["git", "-C", str(root), *arguments],
            text=True,
            stderr=subprocess.PIPE,
        ).strip()

    try:
        inside = git("rev-parse", "--is-inside-work-tree")
    except (FileNotFoundError, subprocess.CalledProcessError):
        return None
    if inside != "true":
        return None

    # Only our own release tags count; the history also carries Try Omarchy's
    # v* tags.
    describe = git("describe", "--tags", "--match", f"{TAG_PREFIX}[0-9]*", "--always")
    # Unlike `git describe --dirty`, status also detects untracked source files.
    if git("status", "--porcelain", "--untracked-files=all"):
        describe += "-dirty"
    version = {
        "CFBundleVersion": git("rev-list", "--count", "HEAD"),
        "TryOmakaseBSDBuildDescribe": describe,
    }
    release = re.fullmatch(re.escape(TAG_PREFIX) + r"([0-9]+\.[0-9]+\.[0-9]+)", describe)
    if release:
        version["CFBundleShortVersionString"] = release.group(1)
    return version


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", required=True, type=Path)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--plist", type=Path)
    action.add_argument("--require-release", action="store_true")
    args = parser.parse_args()
    version = build_version(args.root)

    if args.require_release:
        if version and version["TryOmakaseBSDBuildDescribe"].endswith("-dirty"):
            raise ValueError("the worktree must be clean before building a signed app")
        if not version or re.fullmatch(
            re.escape(TAG_PREFIX) + r"[0-9]+\.[0-9]+\.[0-9]+", version["TryOmakaseBSDBuildDescribe"]
        ) is None:
            raise ValueError(f"HEAD must carry an exact {TAG_PREFIX}X.Y.Z release tag")
    elif version is None:
        print(
            f"warning: {args.root} is not a git checkout; "
            "keeping the checked-in Info.plist version",
            file=sys.stderr,
        )
    else:
        value = plistlib.loads(args.plist.read_bytes())
        value.update(version)
        args.plist.write_bytes(plistlib.dumps(value))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"app-version: {error}", file=sys.stderr)
        raise SystemExit(1)
