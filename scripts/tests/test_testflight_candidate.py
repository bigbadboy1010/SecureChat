"""Portable guards for the pinned candidate helper; no native signing is simulated."""

from __future__ import annotations

import copy
import importlib.util
import io
import json
import pathlib
import stat
import sys
import tempfile
import unittest
import zipfile
from typing import Dict, List, cast
from unittest import mock


SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "build-testflight-candidate.py"
SPEC = importlib.util.spec_from_file_location("testflight_candidate", SCRIPT)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("Cannot import the pinned TestFlight candidate helper")
candidate = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = candidate
SPEC.loader.exec_module(candidate)


def successful_run() -> Dict[str, object]:
    return {
        "id": candidate.WORKFLOW_RUN_ID,
        "name": "ios-ci",
        "path": ".github/workflows/e2e.yml",
        "head_sha": candidate.SOURCE_COMMIT,
        "head_branch": "fix/privateroom-review-20261213",
        "repository": {"full_name": candidate.REPOSITORY},
        "head_repository": {"full_name": candidate.REPOSITORY},
        "status": "completed",
        "conclusion": "success",
        "event": "pull_request",
        "run_attempt": 1,
        "html_url": (
            "https://github.com/" + candidate.REPOSITORY
            + "/actions/runs/" + str(candidate.WORKFLOW_RUN_ID)
        ),
        "updated_at": "2026-12-13T21:45:00Z",
    }


def successful_jobs() -> Dict[str, object]:
    names = (
        "Build all crypto libraries from pinned reviewed sources",
        "Compile the app and tests before simulator startup",
        "Release compile gate",
        "Run the compiled simulator tests",
    )
    steps: List[Dict[str, object]] = [
        {"name": name, "status": "completed", "conclusion": "success", "number": number}
        for number, name in enumerate(names, start=1)
    ]
    return {
        "total_count": 1,
        "jobs": [{
            "id": 151140000000,
            "run_id": candidate.WORKFLOW_RUN_ID,
            "head_sha": candidate.SOURCE_COMMIT,
            "name": "iOS build + unit tests",
            "status": "completed",
            "conclusion": "success",
            "steps": steps,
        }],
    }


def release_settings() -> List[Dict[str, object]]:
    return [{
        "target": "PrivateChat",
        "action": "build",
        "buildSettings": {
            "CONFIGURATION": "Release",
            "PRODUCT_BUNDLE_IDENTIFIER": candidate.BUNDLE_ID,
            "DEVELOPMENT_TEAM": candidate.TEAM_ID,
            "MARKETING_VERSION": candidate.VERSION,
            "CURRENT_PROJECT_VERSION": candidate.BUILD,
            "CODE_SIGN_STYLE": "Automatic",
            "CODE_SIGNING_ALLOWED": "YES",
            "CODE_SIGNING_REQUIRED": "YES",
            "SDKROOT": "iphoneos",
            "PLATFORM_NAME": "iphoneos",
            "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
            "PRODUCT_NAME": "PrivateChat",
            "PRODUCT_TYPE": "com.apple.product-type.application",
        },
    }]


def app_info() -> Dict[str, object]:
    return {
        "CFBundleIdentifier": candidate.BUNDLE_ID,
        "CFBundleShortVersionString": candidate.VERSION,
        "CFBundleVersion": candidate.BUILD,
        "CFBundlePackageType": "APPL",
        "ITSAppUsesNonExemptEncryption": True,
    }


def distribution_entitlements() -> Dict[str, object]:
    return {
        "application-identifier": candidate.TEAM_ID + "." + candidate.BUNDLE_ID,
        "com.apple.developer.team-identifier": candidate.TEAM_ID,
        "get-task-allow": False,
        "aps-environment": "production",
    }


class WorkflowEvidenceTests(unittest.TestCase):
    def test_exact_completed_successful_run_is_accepted(self) -> None:
        candidate.validate_run_metadata(successful_run())
        candidate.validate_ci_jobs(successful_jobs())

    def test_another_commit_run_or_workflow_cannot_supply_the_gate(self) -> None:
        changes = {
            "id": candidate.WORKFLOW_RUN_ID + 1,
            "head_sha": "0" * 40,
            "path": ".github/workflows/unrelated.yml",
            "name": "unrelated-ci",
        }
        for key, value in changes.items():
            with self.subTest(field=key):
                payload = successful_run()
                payload[key] = value
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_run_metadata(payload)

    def test_a_fork_or_another_repository_cannot_supply_the_gate(self) -> None:
        for key in ("repository", "head_repository"):
            with self.subTest(field=key):
                payload = successful_run()
                payload[key] = {"full_name": "other-owner/SecureChat"}
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_run_metadata(payload)

    def test_pending_failed_cancelled_or_skipped_run_blocks(self) -> None:
        outcomes = (
            ("in_progress", None),
            ("queued", None),
            ("completed", "failure"),
            ("completed", "cancelled"),
            ("completed", "skipped"),
            ("completed", "neutral"),
            ("in_progress", "success"),
        )
        for status, conclusion in outcomes:
            with self.subTest(status=status, conclusion=conclusion):
                payload = successful_run()
                payload["status"] = status
                payload["conclusion"] = conclusion
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_run_metadata(payload)

    def test_malformed_ci_evidence_fails_closed(self) -> None:
        for key in ("id", "head_sha", "repository", "run_attempt", "path"):
            with self.subTest(missing=key):
                payload = successful_run()
                payload.pop(key)
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_run_metadata(payload)

    def test_run_attempt_must_be_a_positive_integer(self) -> None:
        for value in (0, -1, "1", True):
            with self.subTest(value=value):
                payload = successful_run()
                payload["run_attempt"] = value
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_run_metadata(payload)

    def test_successful_unrelated_job_is_not_native_test_evidence(self) -> None:
        payload = successful_jobs()
        jobs = cast(List[Dict[str, object]], payload["jobs"])
        jobs[0]["name"] = "Documentation lint"
        with self.assertRaises(candidate.CandidateError):
            candidate.validate_ci_jobs(payload)

    def test_failed_cancelled_and_skipped_native_job_block(self) -> None:
        for conclusion in ("failure", "cancelled", "skipped", None):
            with self.subTest(conclusion=conclusion):
                payload = successful_jobs()
                jobs = cast(List[Dict[str, object]], payload["jobs"])
                jobs[0]["conclusion"] = conclusion
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_ci_jobs(payload)

    def test_missing_native_job_blocks(self) -> None:
        with self.assertRaises(candidate.CandidateError):
            candidate.validate_ci_jobs({"total_count": 0, "jobs": []})

    def test_ambiguous_duplicate_native_jobs_block(self) -> None:
        payload = successful_jobs()
        jobs = cast(List[Dict[str, object]], payload["jobs"])
        jobs.append(copy.deepcopy(jobs[0]))
        payload["total_count"] = 2
        with self.assertRaises(candidate.CandidateError):
            candidate.validate_ci_jobs(payload)

    def test_skipped_or_failed_critical_step_cannot_hide_behind_green_job(self) -> None:
        for index in range(4):
            for conclusion in ("skipped", "failure", None):
                with self.subTest(step=index, conclusion=conclusion):
                    payload = successful_jobs()
                    jobs = cast(List[Dict[str, object]], payload["jobs"])
                    steps = cast(List[Dict[str, object]], jobs[0]["steps"])
                    steps[index]["conclusion"] = conclusion
                    with self.assertRaises(candidate.CandidateError):
                        candidate.validate_ci_jobs(payload)

    def test_missing_test_execution_step_blocks(self) -> None:
        payload = successful_jobs()
        jobs = cast(List[Dict[str, object]], payload["jobs"])
        steps = cast(List[Dict[str, object]], jobs[0]["steps"])
        steps.pop()
        with self.assertRaises(candidate.CandidateError):
            candidate.validate_ci_jobs(payload)


class CandidateIdentityTests(unittest.TestCase):
    def test_exact_release_build_configuration_is_accepted(self) -> None:
        candidate.validate_build_settings(release_settings())

    def test_release_identity_signing_or_configuration_drift_blocks(self) -> None:
        changes = {
            "CONFIGURATION": "Debug",
            "PRODUCT_BUNDLE_IDENTIFIER": "example.other.App",
            "DEVELOPMENT_TEAM": "OTHERTEAM1",
            "MARKETING_VERSION": "1.5.4",
            "CURRENT_PROJECT_VERSION": "21",
            "CODE_SIGN_STYLE": "Manual",
            "CODE_SIGNING_ALLOWED": "NO",
        }
        for key, value in changes.items():
            with self.subTest(field=key):
                payload = release_settings()
                settings = cast(Dict[str, object], payload[0]["buildSettings"])
                settings[key] = value
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_build_settings(payload)

    def test_missing_or_ambiguous_app_target_blocks(self) -> None:
        payloads = ([], [{"target": "PrivateChatTests", "buildSettings": {}}],
                    release_settings() + copy.deepcopy(release_settings()))
        for payload in payloads:
            with self.subTest(payload=payload):
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_build_settings(payload)

    def test_exact_app_metadata_is_accepted(self) -> None:
        candidate.validate_app_info(app_info())

    def test_bundle_version_build_or_encryption_drift_blocks(self) -> None:
        changes = {
            "CFBundleIdentifier": "example.other.App",
            "CFBundleShortVersionString": "1.5.2",
            "CFBundleVersion": "21",
            "ITSAppUsesNonExemptEncryption": False,
            "ITSEncryptionExportComplianceCode": "NOT-AN-APPROVAL",
        }
        for key, value in changes.items():
            with self.subTest(field=key):
                payload = app_info()
                payload[key] = value
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_app_info(payload)

    def test_missing_encryption_declaration_and_truthy_substitutes_block(self) -> None:
        for value in (None, "true", 1):
            with self.subTest(value=value):
                payload = app_info()
                if value is None:
                    payload.pop("ITSAppUsesNonExemptEncryption")
                else:
                    payload["ITSAppUsesNonExemptEncryption"] = value
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_app_info(payload)

    def test_distribution_entitlements_are_accepted(self) -> None:
        candidate.validate_entitlements(distribution_entitlements(), distribution=True)

    def test_distribution_identity_or_debug_entitlement_drift_blocks(self) -> None:
        changes = {
            "application-identifier": "OTHERTEAM1." + candidate.BUNDLE_ID,
            "com.apple.developer.team-identifier": "OTHERTEAM1",
            "get-task-allow": True,
        }
        for key, value in changes.items():
            with self.subTest(field=key):
                payload = distribution_entitlements()
                payload[key] = value
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_entitlements(payload, distribution=True)

    def test_distribution_debug_entitlement_requires_boolean_false(self) -> None:
        for value in (None, "false", 0):
            with self.subTest(value=value):
                payload = distribution_entitlements()
                if value is None:
                    payload.pop("get-task-allow")
                else:
                    payload["get-task-allow"] = value
                with self.assertRaises(candidate.CandidateError):
                    candidate.validate_entitlements(payload, distribution=True)

    def test_archive_can_be_development_signed_before_distribution_export(self) -> None:
        payload = distribution_entitlements()
        payload["get-task-allow"] = True
        payload["aps-environment"] = "development"
        candidate.validate_entitlements(payload, distribution=False)

    def test_both_export_modes_preserve_the_fixed_build_and_team(self) -> None:
        for destination in ("export", "upload"):
            with self.subTest(destination=destination):
                options = candidate.export_options(destination)
                self.assertEqual(options["destination"], destination)
                self.assertEqual(options["method"], "app-store-connect")
                self.assertEqual(options["teamID"], candidate.TEAM_ID)
                self.assertEqual(options["signingStyle"], "automatic")
                self.assertIs(options["manageAppVersionAndBuildNumber"], False)

    def test_unknown_export_destination_blocks(self) -> None:
        with self.assertRaises(candidate.CandidateError):
            candidate.export_options("testflight-without-validation")


class ExplicitAuthenticationTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.key_path = pathlib.Path(self.temporary.name) / "explicit-key.p8"
        self.key_path.write_text("synthetic fixture; not a credential\n", encoding="utf-8")
        self.key_id = "ABC1234567"
        self.issuer_id = "11111111-2222-4333-8444-555555555555"

    def test_absent_explicit_credentials_use_existing_xcode_account(self) -> None:
        self.assertIsNone(candidate.credentials_from_inputs(None, None, None, {}))

    def test_complete_cli_credentials_are_accepted_without_reading_key(self) -> None:
        with mock.patch.object(pathlib.Path, "read_bytes", side_effect=AssertionError("key was read")):
            auth = candidate.credentials_from_inputs(
                self.key_id, self.issuer_id, str(self.key_path), {}
            )
        self.assertIsNotNone(auth)

    def test_complete_explicit_environment_credentials_are_accepted(self) -> None:
        auth = candidate.credentials_from_inputs(None, None, None, {
            "ASC_KEY_ID": self.key_id,
            "ASC_ISSUER_ID": self.issuer_id,
            "ASC_KEY_PATH": str(self.key_path),
        })
        self.assertIsNotNone(auth)

    def test_partial_cli_or_environment_groups_block(self) -> None:
        cli_groups = (
            (self.key_id, None, None),
            (None, self.issuer_id, None),
            (None, None, str(self.key_path)),
            (self.key_id, self.issuer_id, None),
        )
        for key_id, issuer_id, key_path in cli_groups:
            with self.subTest(cli=(key_id, issuer_id, key_path)):
                with self.assertRaises(candidate.CandidateError):
                    candidate.credentials_from_inputs(key_id, issuer_id, key_path, {})
        with self.assertRaises(candidate.CandidateError):
            candidate.credentials_from_inputs(None, None, None, {"ASC_KEY_ID": self.key_id})

    def test_cli_and_environment_cannot_silently_complete_each_other(self) -> None:
        with self.assertRaises(candidate.CandidateError):
            candidate.credentials_from_inputs(self.key_id, None, None, {
                "ASC_ISSUER_ID": self.issuer_id,
                "ASC_KEY_PATH": str(self.key_path),
            })

    def test_missing_explicit_key_path_blocks(self) -> None:
        with self.assertRaises(candidate.CandidateError):
            candidate.credentials_from_inputs(
                self.key_id, self.issuer_id,
                str(self.key_path.with_name("not-present.p8")), {},
            )

    def test_unrelated_environment_credentials_are_not_discovered(self) -> None:
        self.assertIsNone(candidate.credentials_from_inputs(None, None, None, {
            "API_KEY_ID": self.key_id,
            "API_ISSUER_ID": self.issuer_id,
            "API_KEY_PATH": str(self.key_path),
            "APPLE_ID": "synthetic@example.invalid",
        }))


class ArtifactIntegrityTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = pathlib.Path(self.temporary.name) / "archive"
        self.root.mkdir()
        self.app = self.root / "Products" / "Applications" / "PrivateChat.app"
        self.app.mkdir(parents=True)
        (self.app / "PrivateChat").write_bytes(b"synthetic app bytes")
        (self.app / "Info.plist").write_bytes(b"synthetic metadata")

    def test_tree_digest_is_stable_without_mutation(self) -> None:
        self.assertEqual(candidate.sha256_tree(self.root), candidate.sha256_tree(self.root))

    def test_changed_same_size_artifact_changes_digest(self) -> None:
        before = candidate.sha256_tree(self.root)
        executable = self.app / "PrivateChat"
        executable.write_bytes(b"Synthetic app bytes")
        self.assertNotEqual(before, candidate.sha256_tree(self.root))

    def test_added_removed_or_renamed_artifact_changes_digest(self) -> None:
        original = candidate.sha256_tree(self.root)
        additional = self.app / "extra-resource"
        additional.write_bytes(b"additional bytes")
        self.assertNotEqual(original, candidate.sha256_tree(self.root))
        additional.unlink()
        self.assertEqual(original, candidate.sha256_tree(self.root))
        (self.app / "Info.plist").rename(self.app / "Renamed.plist")
        self.assertNotEqual(original, candidate.sha256_tree(self.root))

    def test_escaping_symlink_cannot_be_a_resume_artifact(self) -> None:
        outside = pathlib.Path(self.temporary.name) / "outside"
        outside.write_text("outside artifact", encoding="utf-8")
        (self.app / "escape").symlink_to(outside)
        with self.assertRaises(candidate.CandidateError):
            candidate.sha256_tree(self.root)

    def test_regular_ipa_members_are_accepted(self) -> None:
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, "w") as archive:
            archive.writestr("Payload/PrivateChat.app/Info.plist", b"synthetic plist")
            archive.writestr("Payload/PrivateChat.app/PrivateChat", b"synthetic app")
        buffer.seek(0)
        with zipfile.ZipFile(buffer) as archive:
            candidate.validate_ipa_members(archive)

    def test_ipa_traversal_absolute_and_backslash_paths_block(self) -> None:
        names = (
            "../outside",
            "Payload/../../outside",
            "/absolute/path",
            "Payload\\..\\outside",
        )
        for name in names:
            with self.subTest(name=name):
                buffer = io.BytesIO()
                with zipfile.ZipFile(buffer, "w") as archive:
                    archive.writestr(name, b"synthetic data")
                buffer.seek(0)
                with zipfile.ZipFile(buffer) as archive:
                    with self.assertRaises(candidate.CandidateError):
                        candidate.validate_ipa_members(archive)

    def test_ipa_symlink_cannot_redirect_extraction(self) -> None:
        buffer = io.BytesIO()
        entry = zipfile.ZipInfo("Payload/PrivateChat.app/escape")
        entry.create_system = 3
        entry.external_attr = (stat.S_IFLNK | 0o777) << 16
        with zipfile.ZipFile(buffer, "w") as archive:
            archive.writestr(entry, "../../../outside")
        buffer.seek(0)
        with zipfile.ZipFile(buffer) as archive:
            with self.assertRaises(candidate.CandidateError):
                candidate.validate_ipa_members(archive)


class UploadResumeTests(unittest.TestCase):
    def test_fresh_verified_archive_can_proceed_to_upload(self) -> None:
        self.assertEqual(candidate.resume_upload_action("not_started", False), "upload")

    def test_confirmed_upload_is_never_repeated_even_with_retry_flag(self) -> None:
        for retry in (False, True):
            with self.subTest(retry=retry):
                self.assertEqual(candidate.resume_upload_action("uploaded", retry), "skip")

    def test_failed_upload_requires_explicit_retry(self) -> None:
        with self.assertRaises(candidate.CandidateError):
            candidate.resume_upload_action("failed", False)
        self.assertEqual(candidate.resume_upload_action("failed", True), "upload")

    def test_interrupted_or_ambiguous_upload_cannot_retry_automatically(self) -> None:
        for status in ("uploading", "uncertain"):
            for retry in (False, True):
                with self.subTest(status=status, retry=retry):
                    with self.assertRaises(candidate.CandidateError):
                        candidate.resume_upload_action(status, retry)

    def test_unknown_resume_state_fails_closed(self) -> None:
        for status in ("", "success", "processing", "ready-for-testers"):
            with self.subTest(status=status):
                with self.assertRaises(candidate.CandidateError):
                    candidate.resume_upload_action(status, False)


class DefiniteAppleRejectionTests(unittest.TestCase):
    def test_exact_export_compliance_diagnostic_is_a_definite_rejection(self) -> None:
        output = 'ERROR ITMS-90592: "Invalid Export Compliance Code. The supplied code is invalid."\n'
        self.assertTrue(candidate.definite_export_compliance_rejection(output))

    def test_known_timestamp_and_tag_prefixes_preserve_explicit_diagnostic(self) -> None:
        diagnostic = 'ERROR ITMS-90592: "Invalid Export Compliance Code. The supplied code is invalid."'
        prefixes = (
            "2026-12-13 21:45:00.123+0000 ",
            "[Transporter Error Output] ",
            "2026-12-13T21:45:00.123+0000 [Transporter Error Output] ",
        )
        for prefix in prefixes:
            with self.subTest(prefix=prefix):
                self.assertTrue(candidate.definite_export_compliance_rejection(
                    "Preparing upload\n" + prefix + diagnostic + "\nUpload rejected\n"
                ))

    def test_number_in_path_plus_network_error_is_not_a_definite_rejection(self) -> None:
        output = (
            "Archive: /Users/90592/Library/Application Support/PrivateRoom/PrivateRoom.xcarchive\n"
            "ERROR: Connection to App Store Connect lost during upload; transport disconnected.\n"
        )
        self.assertFalse(candidate.definite_export_compliance_rejection(output))

    def test_number_or_diagnostic_in_json_command_echo_is_not_a_definite_rejection(self) -> None:
        commands = (
            ["/usr/bin/xcodebuild", "-exportArchive", "-archivePath", "/Users/90592/PrivateRoom.xcarchive"],
            ["/usr/bin/xcodebuild", 'ERROR ITMS-90592: "Invalid Export Compliance Code. Historical note."'],
        )
        for command in commands:
            with self.subTest(command=command):
                output = json.dumps(command) + "\nNetwork connection closed unexpectedly.\n"
                self.assertFalse(candidate.definite_export_compliance_rejection(output))

    def test_neutral_numbers_and_transport_failures_remain_uncertain(self) -> None:
        messages = (
            "90592",
            "Uploaded 90592 bytes before transport disconnected.",
            "The historical rejection code was 90592; the current result is unknown.",
            "ERROR ITMS-90592: Transport disconnected before validation completed.",
            "Connection reset by peer during upload.",
            "Previous attempt: ERROR ITMS-90592: Invalid Export Compliance Code.",
        )
        for output in messages:
            with self.subTest(output=output):
                self.assertFalse(candidate.definite_export_compliance_rejection(output))

    def test_unknown_apple_diagnostic_formats_remain_uncertain(self) -> None:
        messages = (
            "ERROR 90592: Invalid Export Compliance Code.",
            "ERROR ITMS-90592: An export declaration could not be verified.",
            "ERROR ITMS-90593: Invalid Export Compliance Code.",
            '{"code": 90592, "message": "Invalid Export Compliance Code."}',
            "<error>ERROR ITMS-90592: Invalid Export Compliance Code.</error>",
            "*** Error: Asset validation failed (90592).",
        )
        for output in messages:
            with self.subTest(output=output):
                self.assertFalse(candidate.definite_export_compliance_rejection(output))


class PreservedStateTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = pathlib.Path(self.temporary.name) / "candidate"
        self.root.mkdir()
        self.source = self.root / "source"
        self.source.mkdir()
        (self.source / "App.swift").write_text("synthetic source\n", encoding="utf-8")
        self.archive = self.root / "attempts" / "archive" / "PrivateRoom.xcarchive"
        self.archive.mkdir(parents=True)
        (self.archive / "app.bin").write_bytes(b"synthetic signed archive fixture")
        self.ipa = self.root / "attempts" / "export" / "PrivateRoom.ipa"
        self.ipa.parent.mkdir(parents=True)
        self.ipa.write_bytes(b"synthetic distribution bytes; not a native IPA")
        (self.root / "logs").mkdir()
        (self.root / "logs" / "upload.log").write_text("synthetic upload proof\n", encoding="utf-8")
        self.state = candidate.BuildState(
            run_attempt=1,
            toolchain="Xcode synthetic fixture",
            source_sha256=candidate.sha256_tree(self.source),
            archive=candidate.ArtifactRecord(
                self.archive.relative_to(self.root).as_posix(),
                candidate.sha256_tree(self.archive),
            ),
            ipa=candidate.ArtifactRecord(
                self.ipa.relative_to(self.root).as_posix(),
                candidate.sha256_file(self.ipa),
            ),
        )
        candidate.save_state(self.root, self.state)

    def payload(self) -> Dict[str, object]:
        return cast(Dict[str, object], json.loads((self.root / "state.json").read_text(encoding="utf-8")))

    def write_payload(self, payload: object) -> None:
        (self.root / "state.json").write_text(json.dumps(payload), encoding="utf-8")

    def uploaded_payload(self) -> Dict[str, object]:
        payload = self.payload()
        payload.update({
            "upload_status": "uploaded",
            "upload_log": "logs/upload.log",
            "uploaded_at": "2026-12-13T21:45:00+00:00",
        })
        return payload

    def test_round_trip_verifies_exact_source_archive_and_ipa(self) -> None:
        state = candidate.load_state(self.root)
        self.assertEqual(state.source_sha256, self.state.source_sha256)
        self.assertEqual(state.archive, self.state.archive)
        self.assertEqual(state.ipa, self.state.ipa)
        self.assertEqual(state.run_attempt, 1)
        self.assertEqual(state.upload_status, "not_started")
        candidate.verify_preserved_artifacts(self.root, state)

    def test_missing_state_in_used_workspace_does_not_allow_a_fresh_upload(self) -> None:
        (self.root / "state.json").unlink()
        with self.assertRaises(candidate.CandidateError):
            candidate.load_state(self.root)

    def test_missing_state_with_source_or_previous_attempt_fails_closed(self) -> None:
        for index, relative in enumerate(("source/App.swift", "attempts/archive/app.bin", "logs/upload.log")):
            with self.subTest(evidence=relative):
                root = pathlib.Path(self.temporary.name) / ("used-workspace-" + str(index))
                proof = root / relative
                proof.parent.mkdir(parents=True)
                proof.write_bytes(b"synthetic existing operation evidence")
                with self.assertRaises(candidate.CandidateError):
                    candidate.load_state(root)

    def test_fresh_workspace_with_empty_support_directories_is_allowed(self) -> None:
        root = pathlib.Path(self.temporary.name) / "fresh-workspace"
        root.mkdir()
        state = candidate.load_state(root)
        self.assertEqual(state.upload_status, "not_started")
        self.assertIsNone(state.archive)
        (root / "logs").mkdir()
        (root / "attempts").mkdir()
        (root / "candidate.lock").touch()
        state = candidate.load_state(root)
        self.assertEqual(state.upload_status, "not_started")
        self.assertIsNone(state.archive)

    def test_modified_source_blocks_preserved_archive_resume(self) -> None:
        (self.source / "App.swift").write_text("modified source\n", encoding="utf-8")
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_preserved_artifacts(self.root, candidate.load_state(self.root))

    def test_modified_archive_blocks_resume(self) -> None:
        (self.archive / "app.bin").write_bytes(b"changed archive fixture")
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_preserved_artifacts(self.root, candidate.load_state(self.root))

    def test_modified_ipa_blocks_resume(self) -> None:
        self.ipa.write_bytes(b"changed distribution fixture")
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_preserved_artifacts(self.root, candidate.load_state(self.root))

    def test_missing_preserved_artifact_does_not_trigger_silent_rebuild(self) -> None:
        self.ipa.unlink()
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_preserved_artifacts(self.root, candidate.load_state(self.root))

    def test_saved_artifact_path_cannot_redirect_to_an_external_symlink(self) -> None:
        outside = pathlib.Path(self.temporary.name) / "outside.ipa"
        outside.write_bytes(self.ipa.read_bytes())
        self.ipa.unlink()
        self.ipa.symlink_to(outside)
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_preserved_artifacts(self.root, candidate.load_state(self.root))

    def test_invalid_state_document_fails_closed(self) -> None:
        for value in (None, [], "not a state", 17):
            with self.subTest(value=value):
                self.write_payload(value)
                with self.assertRaises(candidate.CandidateError):
                    candidate.load_state(self.root)
        (self.root / "state.json").write_text('{"schema":', encoding="utf-8")
        with self.assertRaises(candidate.CandidateError):
            candidate.load_state(self.root)

    def test_unknown_or_wrongly_typed_state_schema_fails_closed(self) -> None:
        original = self.payload()
        for value in (2, True, "1", None):
            with self.subTest(value=value):
                payload = copy.deepcopy(original)
                payload["schema"] = value
                self.write_payload(payload)
                with self.assertRaises(candidate.CandidateError):
                    candidate.load_state(self.root)

    def test_state_from_another_candidate_or_run_fails_closed(self) -> None:
        original = self.payload()
        for key, value in (("source_commit", "0" * 40), ("workflow_run_id", candidate.WORKFLOW_RUN_ID + 1)):
            with self.subTest(field=key):
                payload = copy.deepcopy(original)
                payload[key] = value
                self.write_payload(payload)
                with self.assertRaises(candidate.CandidateError):
                    candidate.load_state(self.root)

    def test_unknown_saved_upload_state_fails_closed(self) -> None:
        original = self.payload()
        for value in ("success", "ready-for-testers", None, 1):
            with self.subTest(value=value):
                payload = copy.deepcopy(original)
                payload["upload_status"] = value
                self.write_payload(payload)
                with self.assertRaises(candidate.CandidateError):
                    candidate.load_state(self.root)

    def test_malformed_source_or_artifact_digest_fails_closed(self) -> None:
        original = self.payload()
        for key in ("source_sha256", "archive", "ipa"):
            for value in ("", "0" * 63, "not-a-sha256", 123):
                with self.subTest(field=key, value=value):
                    payload = copy.deepcopy(original)
                    if key == "source_sha256":
                        payload[key] = value
                    else:
                        record = cast(Dict[str, object], payload[key])
                        record["sha256"] = value
                    self.write_payload(payload)
                    with self.assertRaises(candidate.CandidateError):
                        candidate.load_state(self.root)

    def test_unsafe_saved_archive_or_ipa_path_fails_closed(self) -> None:
        original = self.payload()
        for key in ("archive", "ipa"):
            for value in ("/outside", "../outside", "attempts/../../outside", ".", "", None):
                with self.subTest(field=key, value=value):
                    payload = copy.deepcopy(original)
                    record = cast(Dict[str, object], payload[key])
                    record["relative_path"] = value
                    self.write_payload(payload)
                    with self.assertRaises(candidate.CandidateError):
                        candidate.load_state(self.root)

    def test_saved_ipa_requires_its_corresponding_archive(self) -> None:
        payload = self.payload()
        payload["archive"] = None
        self.write_payload(payload)
        with self.assertRaises(candidate.CandidateError):
            candidate.load_state(self.root)

    def test_saved_archive_requires_source_proof(self) -> None:
        payload = self.payload()
        payload["source_sha256"] = None
        self.write_payload(payload)
        with self.assertRaises(candidate.CandidateError):
            candidate.load_state(self.root)

    def test_uploaded_state_requires_artifacts_log_and_completion_time(self) -> None:
        original = self.uploaded_payload()
        for key in ("archive", "ipa", "upload_log", "uploaded_at"):
            with self.subTest(missing=key):
                payload = copy.deepcopy(original)
                payload[key] = None
                self.write_payload(payload)
                with self.assertRaises(candidate.CandidateError):
                    candidate.load_state(self.root)

    def test_valid_uploaded_state_preserves_no_second_upload_decision(self) -> None:
        self.write_payload(self.uploaded_payload())
        state = candidate.load_state(self.root)
        candidate.verify_preserved_artifacts(self.root, state)
        self.assertEqual(candidate.resume_upload_action(state.upload_status, True), "skip")

    def test_state_file_cannot_be_a_symbolic_link(self) -> None:
        outside = pathlib.Path(self.temporary.name) / "outside-state.json"
        outside.write_text(json.dumps(self.payload()), encoding="utf-8")
        (self.root / "state.json").unlink()
        (self.root / "state.json").symlink_to(outside)
        with self.assertRaises(candidate.CandidateError):
            candidate.load_state(self.root)

    def test_failed_atomic_state_replace_preserves_previous_upload_confirmation(self) -> None:
        self.write_payload(self.uploaded_payload())
        before = (self.root / "state.json").read_bytes()
        with mock.patch.object(candidate.os, "replace", side_effect=OSError("synthetic disk failure")):
            with self.assertRaises(OSError):
                candidate.save_state(self.root, self.state)
        self.assertEqual((self.root / "state.json").read_bytes(), before)
        self.assertEqual(candidate.load_state(self.root).upload_status, "uploaded")
        self.assertEqual(list(self.root.glob("state.json.tmp-*")), [])

    def test_workspace_lock_blocks_concurrent_candidate_operations(self) -> None:
        with candidate.workspace_lock(self.root):
            with self.assertRaises(candidate.CandidateError):
                with candidate.workspace_lock(self.root):
                    self.fail("A second operation acquired the same workspace lock")
        with candidate.workspace_lock(self.root):
            self.assertTrue((self.root / "candidate.lock").exists())


if __name__ == "__main__":
    unittest.main()
