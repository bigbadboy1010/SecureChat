#!/usr/bin/env python3
"""Bind the checked-in Olm XCFramework to its complete reviewed source inputs."""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import subprocess
import sys

REPOSITORY = pathlib.Path(__file__).resolve().parents[1]
BRIDGE = pathlib.Path("Crypto/PrivateRoomOlm")
FRAMEWORK = pathlib.Path("Vendor/PrivateRoomOlm.xcframework")
MANIFEST = BRIDGE / "ARTIFACTS.json"
SOURCE_FILES = (
    BRIDGE / "Cargo.toml",
    BRIDGE / "Cargo.lock",
    BRIDGE / "rust-toolchain.toml",
    BRIDGE / "build-xcframework.sh",
    pathlib.Path("scripts/crypto-artifacts.py"),
)


class VerificationError(Exception):
    """The binary/source correspondence cannot be established."""


def sha256(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def source_digest(root: pathlib.Path) -> str:
    sources = set(SOURCE_FILES)
    for folder in (BRIDGE / "src", BRIDGE / "include"):
        sources.update(path.relative_to(root) for path in (root / folder).rglob("*") if path.is_file())
    digest = hashlib.sha256()
    for relative in sorted(sources):
        path = root / relative
        if not path.is_file():
            raise VerificationError(f"Missing crypto source: {relative}")
        name = relative.as_posix().encode("utf-8")
        digest.update(len(name).to_bytes(4, "big"))
        digest.update(name)
        digest.update(bytes.fromhex(sha256(path)))
    return digest.hexdigest()


def pinned_version(root: pathlib.Path) -> str:
    source = (root / BRIDGE / "Cargo.toml").read_text(encoding="utf-8")
    match = re.search(r'vodozemac\s*=\s*\{\s*version\s*=\s*"=([^\"]+)"', source)
    if match is None:
        raise VerificationError("vodozemac must have an exact version requirement")
    return match.group(1)


def framework_files(root: pathlib.Path) -> list[pathlib.Path]:
    folder = root / FRAMEWORK
    result = sorted(path.relative_to(root) for path in folder.rglob("*") if path.is_file())
    required = {
        FRAMEWORK / "Info.plist",
        FRAMEWORK / "ios-arm64/libprivateroom_olm.a",
        FRAMEWORK / "ios-arm64/Headers/PrivateRoomOlm.h",
        FRAMEWORK / "ios-arm64/Headers/module.modulemap",
        FRAMEWORK / "ios-arm64_x86_64-simulator/libprivateroom_olm.a",
        FRAMEWORK / "ios-arm64_x86_64-simulator/Headers/PrivateRoomOlm.h",
        FRAMEWORK / "ios-arm64_x86_64-simulator/Headers/module.modulemap",
    }
    if set(result) != required:
        raise VerificationError("XCFramework must contain exactly the expected iPhone and simulator libraries/headers")
    if any((root / relative).is_symlink() for relative in result):
        raise VerificationError("XCFramework artifacts cannot be symbolic links")
    return result


def record(root: pathlib.Path) -> None:
    rust = subprocess.check_output(["rustc", "+1.90.0", "--version"], text=True).strip()
    if not rust.startswith("rustc 1.90.0 "):
        raise VerificationError("The review requires Rust 1.90.0")
    xcode = subprocess.check_output(["xcodebuild", "-version"], text=True).strip()
    output = {
        "schemaVersion": 2,
        "rust": "1.90.0",
        "rustVersionOutput": rust,
        "xcodeVersionOutput": xcode,
        "vodozemac": pinned_version(root),
        "sourceSHA256": source_digest(root),
        "localBuildPathsRemapped": True,
        "artifacts": [
            {"path": relative.as_posix(), "sha256": sha256(root / relative), "bytes": (root / relative).stat().st_size}
            for relative in framework_files(root)
        ],
    }
    (root / MANIFEST).write_text(json.dumps(output, indent=2) + "\n", encoding="utf-8")


def verify(root: pathlib.Path) -> int:
    manifest = json.loads((root / MANIFEST).read_text(encoding="utf-8"))
    if not isinstance(manifest, dict) or manifest.get("schemaVersion") != 2:
        raise VerificationError("Crypto artifact manifest requires the source-bound schema v2")
    if manifest.get("vodozemac") != pinned_version(root):
        raise VerificationError("XCFramework dependency version differs from Cargo.toml")
    if manifest.get("sourceSHA256") != source_digest(root):
        raise VerificationError("Crypto sources changed after the XCFramework build")
    actual_paths = {path.as_posix() for path in framework_files(root)}
    entries = manifest.get("artifacts")
    if not isinstance(entries, list) or len(entries) != len(actual_paths):
        raise VerificationError("Invalid crypto artifact inventory")
    seen: set[str] = set()
    for entry in entries:
        if not isinstance(entry, dict):
            raise VerificationError("Invalid crypto artifact record")
        name = entry.get("path")
        if not isinstance(name, str) or name not in actual_paths or name in seen:
            raise VerificationError("Unknown or duplicate crypto artifact path")
        seen.add(name)
        path = root / name
        if entry.get("bytes") != path.stat().st_size or entry.get("sha256") != sha256(path):
            raise VerificationError(f"Crypto artifact does not match the reviewed manifest: {name}")
    return len(seen)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("record", "verify"))
    args = parser.parse_args()
    try:
        if args.action == "record":
            record(REPOSITORY)
        count = verify(REPOSITORY)
        print(f"Verified {count} Olm artifacts, source inputs and vodozemac {pinned_version(REPOSITORY)}")
        return 0
    except (OSError, ValueError, VerificationError, subprocess.SubprocessError) as error:
        print(f"error: {error}. Rebuild with Crypto/PrivateRoomOlm/build-xcframework.sh before building the app.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
