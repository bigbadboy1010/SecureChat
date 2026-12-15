"""Signing invocation and failure-boundary regression tests.

Native codesign requirement semantics are exercised by the separate macOS
integration probe. These portable tests never sign an app or use a keychain.
"""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import plistlib
import sys
import tempfile
from typing import Dict, List, Mapping, Optional, Sequence, Tuple
import unittest
from unittest import mock


SCRIPT = Path(__file__).resolve().parents[1] / "build-testflight-candidate.py"
SPEC = importlib.util.spec_from_file_location("testflight_signing_candidate", SCRIPT)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("Cannot import the pinned TestFlight candidate helper")
candidate = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = candidate
SPEC.loader.exec_module(candidate)


def app_info() -> Dict[str, object]:
    return {
        "CFBundleIdentifier": candidate.BUNDLE_ID,
        "CFBundleShortVersionString": candidate.VERSION,
        "CFBundleVersion": candidate.BUILD,
        "CFBundlePackageType": "APPL",
        "ITSAppUsesNonExemptEncryption": True,
    }


def archive_entitlements() -> Dict[str, object]:
    return {
        "application-identifier": candidate.TEAM_ID + "." + candidate.BUNDLE_ID,
        "com.apple.developer.team-identifier": candidate.TEAM_ID,
        "get-task-allow": True,
    }


class SigningInvocationTests(unittest.TestCase):
    def test_requirements_are_one_explicit_inline_argument_for_both_modes(self) -> None:
        app = Path("/synthetic path/Private Room.app")
        for distribution in (False, True):
            with self.subTest(distribution=distribution):
                body = candidate.code_signing_requirement(distribution=distribution)
                arguments = candidate.codesign_verification_arguments(app, body)
                position = arguments.index("-R")
                self.assertEqual(arguments[position + 1], "=" + body)
                self.assertEqual(sum(value.startswith("=") for value in arguments), 1)
                self.assertEqual(arguments[-1], str(app))
                self.assertEqual(arguments[0], "/usr/bin/codesign")
                for guard in ("--verify", "--deep", "--strict"):
                    self.assertIn(guard, arguments)

    def test_empty_prefixed_or_null_containing_requirement_is_rejected(self) -> None:
        for body in ("", " \t\n", "=", "=anchor apple generic", "  =anchor apple generic", "anchor\0apple"):
            with self.subTest(requirement=body):
                with self.assertRaises(candidate.CandidateError):
                    candidate.codesign_verification_arguments(Path("/synthetic.app"), body)

    def test_archive_and_distribution_keep_their_distinct_trust_rules(self) -> None:
        archive = candidate.code_signing_requirement(distribution=False)
        distribution = candidate.code_signing_requirement(distribution=True)
        for body in (archive, distribution):
            self.assertFalse(body.startswith("="))
            self.assertIn("anchor apple generic", body)
            self.assertIn('certificate leaf[subject.OU] = "' + candidate.TEAM_ID + '"', body)
        oid = "certificate leaf[field.1.2.840.113635.100.6.1.4] exists"
        self.assertNotIn(oid, archive)
        self.assertIn(oid, distribution)


class SigningFailureTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="privateroom-signing-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name) / "candidate"
        self.root.mkdir()
        (self.root / "logs").mkdir()
        (self.root / "attempts").mkdir()
        self.app = self.root / "fixture" / "PrivateChat.app"
        self.app.mkdir(parents=True)
        (self.app / "Info.plist").write_bytes(plistlib.dumps(app_info()))

    def logged_output(self, app: Path, diagnostic: str) -> str:
        header = candidate.codesign_verification_arguments(
            app, candidate.code_signing_requirement(distribution=False))
        return "2026-12-13T17:59:05+00:00\n" + json.dumps(header) + "\n" + diagnostic

    def test_diagnostic_strips_headers_controls_and_private_paths(self) -> None:
        output = self.logged_output(self.app,
            "\x1b[31m" + str(self.app) + ": code object is not signed at all\x1b[0m\n"
            + "Related evidence: " + str(self.root / "logs" / "signature.log") + "\n"
            + "Local path: " + str(Path.home() / "Downloads" / "example") + "\x00\x07\n")
        diagnostic = candidate.signature_failure_diagnostic(output, self.root, self.app)
        self.assertIn("code object is not signed at all", diagnostic)
        self.assertIn("<APP>", diagnostic)
        self.assertIn("<WORKSPACE>", diagnostic)
        self.assertIn("<HOME>", diagnostic)
        for omitted in (str(self.app), str(self.root), str(Path.home()),
                        "2026-12-13T17:59:05+00:00", "/usr/bin/codesign", "\x1b", "\x00", "\x07"):
            self.assertNotIn(omitted, diagnostic)

    def test_diagnostic_is_bounded_even_for_large_or_multiline_failures(self) -> None:
        for detail in ("x" * 12000, "\n".join("diagnostic-" + str(index) for index in range(50))):
            with self.subTest(multiline="\n" in detail):
                diagnostic = candidate.signature_failure_diagnostic(
                    self.logged_output(self.app, detail), self.root, self.app)
                self.assertLessEqual(len(diagnostic), 4096)
                self.assertLessEqual(len(diagnostic.splitlines()), 12)
                self.assertTrue(diagnostic.strip())
        fallback = candidate.signature_failure_diagnostic(
            self.logged_output(self.app, "\n \n"), self.root, self.app)
        self.assertTrue(fallback.strip())
        self.assertNotIn("2026-12-13T17:59:05", fallback)

    def test_codesign_failure_reports_reason_and_stops_before_entitlements(self) -> None:
        log = self.root / "logs" / "verification.log"
        raw_output = self.logged_output(self.app, str(self.app) + ": invalid signature\n")
        failure = candidate.CommandFailure("Command failed (exit 1)", log=log,
                                           output=raw_output, started=True)
        with mock.patch.object(candidate, "logged_command", side_effect=failure):
            with mock.patch.object(candidate, "signed_entitlements") as entitlements:
                with self.assertRaises(candidate.CommandFailure) as raised:
                    candidate.verify_signed_app(self.root, self.app, distribution=False)
        self.assertIn("invalid signature", str(raised.exception))
        self.assertIn("<APP>", str(raised.exception))
        self.assertNotIn(str(self.app), str(raised.exception))
        self.assertEqual(raised.exception.log, log)
        self.assertEqual(raised.exception.output, raw_output)
        self.assertTrue(raised.exception.started)
        entitlements.assert_not_called()

    def test_successful_signature_still_validates_archive_entitlements(self) -> None:
        with mock.patch.object(candidate, "logged_command", return_value="valid on disk") as command:
            with mock.patch.object(candidate, "signed_entitlements", return_value=archive_entitlements()) as entitlements:
                candidate.verify_signed_app(self.root, self.app, distribution=False)
        command.assert_called_once()
        entitlements.assert_called_once_with(self.app)

    def test_successful_signature_does_not_override_wrong_entitlements(self) -> None:
        wrong = archive_entitlements()
        wrong["com.apple.developer.team-identifier"] = "OTHERTEAM1"
        with mock.patch.object(candidate, "logged_command", return_value="valid on disk"):
            with mock.patch.object(candidate, "signed_entitlements", return_value=wrong):
                with self.assertRaises(candidate.CandidateError):
                    candidate.verify_signed_app(self.root, self.app, distribution=False)

    def test_failed_archive_signature_does_not_register_artifacts_or_start_export(self) -> None:
        source = self.root / "source"
        source.mkdir()
        (source / "App.swift").write_text("synthetic pinned source\n", encoding="utf-8")
        state = candidate.BuildState(source_sha256=candidate.sha256_tree(source))
        candidate.save_state(self.root, state)
        original_state = (self.root / "state.json").read_bytes()
        commands: List[Tuple[str, ...]] = []

        def run_command(command: Sequence[str], log: Path, *, cwd: Optional[Path] = None,
                        environment: Optional[Mapping[str, str]] = None, timeout: int = 3600) -> str:
            commands.append(tuple(command))
            if command[0] == "/usr/bin/xcodebuild" and "-archivePath" in command:
                archive = Path(command[command.index("-archivePath") + 1])
                archived_app = archive / "Products" / "Applications" / "PrivateChat.app"
                archived_app.mkdir(parents=True)
                (archived_app / "Info.plist").write_bytes(plistlib.dumps(app_info()))
                (archive / "Info.plist").write_bytes(plistlib.dumps({"ApplicationProperties": {
                    "CFBundleIdentifier": candidate.BUNDLE_ID,
                    "CFBundleShortVersionString": candidate.VERSION,
                    "CFBundleVersion": candidate.BUILD,
                    "Team": candidate.TEAM_ID,
                }}))
                return "synthetic archive command completed; not a native signing result"
            if command[0] == "/usr/bin/codesign":
                archived_app = Path(command[-1])
                raise candidate.CommandFailure("Command failed (exit 1)", log=log,
                    output=self.logged_output(archived_app, str(archived_app) + ": invalid signature\n"))
            raise AssertionError("Unexpected operation after failed archive verification: " + command[0])

        with mock.patch.object(candidate, "logged_command", side_effect=run_command):
            with mock.patch.object(candidate, "signed_entitlements") as entitlements:
                with mock.patch.object(candidate, "write_export_options") as export_options:
                    with self.assertRaises(candidate.CommandFailure):
                        candidate.build_artifacts(self.root, source, state, None)

        self.assertEqual([command[0] for command in commands], ["/usr/bin/xcodebuild", "/usr/bin/codesign"])
        self.assertFalse(any("-exportArchive" in command for command in commands))
        self.assertIsNone(state.archive)
        self.assertIsNone(state.ipa)
        self.assertEqual(state.upload_status, "not_started")
        self.assertEqual((self.root / "state.json").read_bytes(), original_state)
        entitlements.assert_not_called()
        export_options.assert_not_called()


if __name__ == "__main__":
    unittest.main()
