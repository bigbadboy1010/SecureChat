from __future__ import annotations

import importlib.util
import json
import pathlib
import tempfile
import unittest
from unittest import mock

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "crypto-artifacts.py"
SPEC = importlib.util.spec_from_file_location("crypto_artifacts", SCRIPT)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("Cannot import crypto artifact verifier")
crypto_artifacts = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(crypto_artifacts)


class CryptoArtifactBindingTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temporary.name)
        for relative in crypto_artifacts.SOURCE_FILES:
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("synthetic build source\n", encoding="utf-8")
        (self.root / crypto_artifacts.BRIDGE / "Cargo.toml").write_text(
            'vodozemac = { version = "=0.11.2" }\n', encoding="utf-8")
        for name in (
            "Info.plist", "ios-arm64/libprivateroom_olm.a", "ios-arm64/Headers/PrivateRoomOlm.h",
            "ios-arm64/Headers/module.modulemap", "ios-arm64_x86_64-simulator/libprivateroom_olm.a",
            "ios-arm64_x86_64-simulator/Headers/PrivateRoomOlm.h",
            "ios-arm64_x86_64-simulator/Headers/module.modulemap",
        ):
            path = self.root / crypto_artifacts.FRAMEWORK / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"synthetic artifact")
        with mock.patch.object(crypto_artifacts.subprocess, "check_output", side_effect=["rustc 1.90.0 (synthetic)", "Xcode synthetic"]):
            crypto_artifacts.record(self.root)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def test_exact_recorded_sources_and_artifacts_are_accepted(self) -> None:
        self.assertEqual(crypto_artifacts.verify(self.root), 7)

    def test_changed_rust_source_cannot_use_an_old_binary(self) -> None:
        path = self.root / crypto_artifacts.BRIDGE / "src/lib.rs"
        path.parent.mkdir(parents=True)
        path.write_text("changed bridge", encoding="utf-8")
        with self.assertRaisesRegex(crypto_artifacts.VerificationError, "sources changed"):
            crypto_artifacts.verify(self.root)

    def test_modified_binary_is_rejected(self) -> None:
        (self.root / crypto_artifacts.FRAMEWORK / "ios-arm64/libprivateroom_olm.a").write_bytes(b"modified")
        with self.assertRaisesRegex(crypto_artifacts.VerificationError, "does not match"):
            crypto_artifacts.verify(self.root)

    def test_pre_source_binding_manifest_is_rejected(self) -> None:
        manifest_path = self.root / crypto_artifacts.MANIFEST
        data = json.loads(manifest_path.read_text())
        data.pop("sourceSHA256")
        data.pop("schemaVersion")
        manifest_path.write_text(json.dumps(data))
        with self.assertRaisesRegex(crypto_artifacts.VerificationError, "schema v2"):
            crypto_artifacts.verify(self.root)


if __name__ == "__main__":
    unittest.main()
