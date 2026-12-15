#!/usr/bin/env python3
"""Generate a CycloneDX inventory from Cargo's actual locked dependency graph."""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import pathlib
import re
import subprocess
import sys
import uuid
from urllib.parse import quote

ROOT = pathlib.Path(__file__).resolve().parents[1]
BRIDGE = ROOT / "Crypto/PrivateRoomOlm"


def generate(metadata: dict[str, object]) -> dict[str, object]:
    packages = metadata.get("packages")
    resolve = metadata.get("resolve")
    if not isinstance(packages, list) or not packages or not isinstance(resolve, dict):
        raise ValueError("Cargo metadata has no resolved dependency graph")
    nodes = resolve.get("nodes")
    if not isinstance(nodes, list):
        raise ValueError("Cargo metadata has no resolved nodes")
    references: dict[str, str] = {}
    components: list[dict[str, object]] = []
    for package in packages:
        if not isinstance(package, dict):
            raise ValueError("Invalid Cargo package")
        name, version, identifier = package.get("name"), package.get("version"), package.get("id")
        if not all(isinstance(value, str) and value for value in (name, version, identifier)):
            raise ValueError("Cargo package is missing its identity")
        reference = f"pkg:cargo/{quote(str(name), safe='')}@{quote(str(version), safe='')}"
        references[str(identifier)] = reference
        component: dict[str, object] = {"type": "library", "name": name, "version": version, "bom-ref": reference, "purl": reference}
        license_expression = package.get("license")
        if isinstance(license_expression, str) and license_expression:
            component["licenses"] = [{"expression": license_expression.replace("/", " OR ")}]
        repository = package.get("repository")
        if isinstance(repository, str) and repository.startswith("https://"):
            component["externalReferences"] = [{"type": "vcs", "url": repository}]
        components.append(component)
    dependencies: list[dict[str, object]] = []
    for node in nodes:
        if not isinstance(node, dict) or not isinstance(node.get("dependencies"), list):
            raise ValueError("Invalid resolved dependency node")
        identifier = str(node.get("id"))
        if identifier not in references:
            raise ValueError("Unknown resolved package")
        dependencies.append({"ref": references[identifier], "dependsOn": sorted(references[str(value)] for value in node["dependencies"])})
    lock_digest = hashlib.sha256((BRIDGE / "Cargo.lock").read_bytes()).hexdigest()
    project = (ROOT / "PrivateChat.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    version_match = re.search(r"MARKETING_VERSION\s*=\s*([^;]+);", project)
    if version_match is None:
        raise ValueError("Missing application version")
    application_ref = "PrivateRoom-iOS"
    root_package = resolve.get("root")
    if not isinstance(root_package, str) or root_package not in references:
        raise ValueError("Missing bridge root in Cargo graph")
    dependencies.append({"ref": application_ref, "dependsOn": [references[root_package]]})
    return {
        "bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1,
        "serialNumber": f"urn:uuid:{uuid.uuid5(uuid.NAMESPACE_URL, 'https://github.com/bigbadboy1010/SecureChat/' + lock_digest)}",
        "metadata": {
            "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "component": {"type": "application", "name": "PrivateRoom-iOS", "version": version_match.group(1).strip().strip('"'), "bom-ref": application_ref},
            "properties": [{"name": "privateroom.cargoLockSHA256", "value": lock_digest}],
        },
        "components": sorted(components, key=lambda value: str(value["bom-ref"])),
        "dependencies": sorted(dependencies, key=lambda value: str(value["ref"])),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--metadata", type=pathlib.Path)
    parser.add_argument("--output", type=pathlib.Path, default=ROOT / "build/sbom/privateroom-ios.cdx.json")
    args = parser.parse_args()
    try:
        raw = args.metadata.read_text(encoding="utf-8") if args.metadata else subprocess.check_output(
            ["cargo", "+1.90.0", "metadata", "--locked", "--format-version", "1", "--manifest-path", str(BRIDGE / "Cargo.toml")], text=True)
        metadata = json.loads(raw)
        if not isinstance(metadata, dict):
            raise ValueError("Cargo metadata must be an object")
        packages = metadata.get("packages")
        if not isinstance(packages, list):
            raise ValueError("Cargo packages are missing")
        expected_inventory = sorted(
            ({key: package.get(key) for key in ("name", "version", "license", "repository")}
             for package in packages if isinstance(package, dict) and package.get("source")),
            key=lambda package: (str(package["name"]), str(package["version"])))
        inventory = json.loads((BRIDGE / "DEPENDENCIES.json").read_text(encoding="utf-8"))
        if inventory != expected_inventory:
            raise ValueError("Reviewed dependency/license inventory differs from the locked Cargo graph")
        result = generate(metadata)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
        print(f"Generated complete Cargo dependency SBOM: {args.output}")
        return 0
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f"SBOM generation failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
