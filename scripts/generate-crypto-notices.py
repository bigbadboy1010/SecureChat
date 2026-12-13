#!/usr/bin/env python3
"""Keep the bundled notices consistent with the reviewed dependency inventory."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
BRIDGE = ROOT / "Crypto/PrivateRoomOlm"
OUTPUT = ROOT / "PrivateChat/Resources/ThirdPartyCryptoNotices.txt"


def expected_notices() -> str:
    dependencies = json.loads((BRIDGE / "DEPENDENCIES.json").read_text(encoding="utf-8"))
    if not isinstance(dependencies, list) or not dependencies:
        raise ValueError("Missing dependency inventory")
    sections: list[str] = []
    olm_version: str | None = None
    seen: set[str] = set()
    for dependency in dependencies:
        if not isinstance(dependency, dict):
            raise ValueError("Invalid dependency record")
        name, version = dependency.get("name"), dependency.get("version")
        license_expression, repository = dependency.get("license"), dependency.get("repository")
        if not all(isinstance(value, str) and value for value in (name, version, license_expression)):
            raise ValueError("Dependency identity or license is missing")
        identity = f"{name}-{version}"
        if not re.fullmatch(r"[A-Za-z0-9._+-]+", identity) or identity in seen:
            raise ValueError("Unsafe or repeated dependency identity")
        seen.add(identity)
        content = (BRIDGE / "licenses" / f"{identity}.txt").read_text(encoding="utf-8").strip()
        if not content:
            raise ValueError(f"Empty upstream license: {identity}")
        if not content.startswith(identity + "\n"):
            content = f"{identity}\nLicense: {license_expression}\nRepository: {repository or 'Not declared by upstream'}\n\n" + content
        sections.append(content)
        if name == "vodozemac":
            olm_version = str(version)
    if olm_version is None:
        raise ValueError("Missing vodozemac dependency")
    header = ("PrivateRoom: third-party cryptographic components\n\n"
              f"Olm implementation: vodozemac {olm_version}, Apache-2.0.\n"
              "The upstream audit does not audit PrivateRoom or its application bridge.\n\n")
    return header + "\n\n".join(sections) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail if the bundled notices need regeneration")
    args = parser.parse_args()
    try:
        content = expected_notices()
        if args.check:
            if OUTPUT.read_text(encoding="utf-8") != content:
                raise ValueError("Bundled crypto notices are stale; run scripts/generate-crypto-notices.py")
            print("Bundled crypto notices match the reviewed dependency inventory")
        else:
            OUTPUT.write_text(content, encoding="utf-8")
            print("Regenerated bundled crypto notices from complete upstream license texts")
        return 0
    except (OSError, ValueError, TypeError) as error:
        print(f"Crypto notice validation failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
