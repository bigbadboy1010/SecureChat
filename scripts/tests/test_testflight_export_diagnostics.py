"""Xcode environment, export diagnostics and preserved-artifact regressions.

Harmless Python children verify the inherited subprocess environment. Native
Xcode/rsync compatibility is checked separately on macOS; these tests do not
access Apple services, a keychain or signing credentials.
"""

from __future__ import annotations

from contextlib import redirect_stdout
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import sys
import tempfile
from typing import List, Mapping, Optional, Sequence, Tuple
import unittest
from unittest import mock


SCRIPT = Path(__file__).resolve().parents[1] / "build-testflight-candidate.py"
SPEC = importlib.util.spec_from_file_location("testflight_export_candidate", SCRIPT)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("Cannot import the pinned TestFlight candidate helper")
candidate = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = candidate
SPEC.loader.exec_module(candidate)

SYSTEM_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"
INHERITED_PATH = "/opt/homebrew/bin:/synthetic-custom/bin:/usr/bin"


class WorkspaceCase(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="privateroom-export-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name) / "candidate"
        self.source = self.root / "source"
        self.source.mkdir(parents=True)
        (self.source / "App.swift").write_text("synthetic pinned source\n", encoding="utf-8")
        (self.root / "logs").mkdir()
        (self.root / "attempts").mkdir()


class XcodeEnvironmentTests(unittest.TestCase):
    def test_environment_replaces_only_path_without_mutating_the_input(self) -> None:
        supplied = {
            "PATH": INHERITED_PATH,
            "DEVELOPER_DIR": "/Applications/Selected Xcode.app/Contents/Developer",
            "TMPDIR": "/synthetic temporary directory",
            "PRIVATEROOM_ENV_MARKER": "retained account environment",
        }
        original = dict(supplied)
        environment = candidate.xcode_environment(supplied)
        self.assertEqual(environment, {**supplied, "PATH": SYSTEM_PATH})
        self.assertEqual(supplied, original)
        self.assertIsNot(environment, supplied)
        self.assertEqual(candidate.xcode_environment({}), {"PATH": SYSTEM_PATH})

    def test_native_tool_checks_pass_the_safe_environment_to_both_commands(self) -> None:
        with mock.patch.dict(os.environ, {"PATH": INHERITED_PATH,
                                         "DEVELOPER_DIR": "/synthetic selected Xcode"}):
            with mock.patch.object(candidate.sys, "platform", "darwin"):
                with mock.patch.object(Path, "is_file", return_value=True):
                    with mock.patch.object(candidate.os, "access", return_value=True):
                        with mock.patch.object(candidate, "capture_command", side_effect=[
                            "/Applications/Xcode.app/Contents/Developer\n",
                            "Xcode 27.0\nBuild version 27A266a\n",
                        ]) as command:
                            candidate.check_native_tools()
        self.assertEqual([call.args[0] for call in command.call_args_list], [
            ["/usr/bin/xcode-select", "-p"],
            ["/usr/bin/xcodebuild", "-version"],
        ])
        for call in command.call_args_list:
            self.assertEqual(call.kwargs["environment"]["PATH"], SYSTEM_PATH)
            self.assertEqual(call.kwargs["environment"]["DEVELOPER_DIR"],
                             "/synthetic selected Xcode")


class XcodeCommandTests(WorkspaceCase):
    def test_real_success_and_failure_children_receive_safe_path_and_retained_environment(self) -> None:
        program = (
            "import os, sys\n"
            "print('CHILD_PATH=' + os.environ['PATH'])\n"
            "print('CHILD_MARKER=' + os.environ['PRIVATEROOM_ENV_MARKER'])\n"
            "print('CHILD_CWD=' + os.getcwd())\n"
            "status = int(sys.argv[1])\n"
            "if status:\n"
            "    print('error: exportArchive Copy failed')\n"
            "sys.exit(status)\n"
        )
        for status in (0, 70):
            with self.subTest(exit_status=status):
                log = self.root / "logs" / ("child-" + str(status) + ".log")
                with mock.patch.dict(os.environ, {"PATH": INHERITED_PATH,
                                                 "PRIVATEROOM_ENV_MARKER": "retained"}):
                    with redirect_stdout(io.StringIO()):
                        if status:
                            with self.assertRaises(candidate.CommandFailure) as raised:
                                candidate.run_xcode_command(
                                    [sys.executable, "-c", program, str(status)], log,
                                    root=self.root, auth=None, cwd=self.source, timeout=30)
                            failure = raised.exception
                            self.assertIsInstance(failure.__cause__, candidate.CommandFailure)
                            self.assertEqual(failure.log, log)
                            self.assertTrue(failure.started)
                            self.assertEqual(failure.output, failure.__cause__.output)
                            self.assertEqual(failure.log, failure.__cause__.log)
                            self.assertEqual(failure.started, failure.__cause__.started)
                            self.assertIn("Xcode diagnostic:\nerror: exportArchive Copy failed",
                                          str(failure))
                            output = failure.output
                        else:
                            output = candidate.run_xcode_command(
                                [sys.executable, "-c", program, str(status)], log,
                                root=self.root, auth=None, cwd=self.source, timeout=30)
                self.assertEqual(output, log.read_text(encoding="utf-8"))
                self.assertIn("CHILD_PATH=" + SYSTEM_PATH, output.splitlines())
                self.assertIn("CHILD_MARKER=retained", output.splitlines())
                self.assertIn("CHILD_CWD=" + str(self.source.resolve()), output.splitlines())

    def test_process_launch_failure_preserves_the_not_started_boundary(self) -> None:
        log = self.root / "logs" / "launch-failure.log"
        with redirect_stdout(io.StringIO()):
            with self.assertRaises(candidate.CommandFailure) as raised:
                candidate.run_xcode_command(
                    [str(self.root / "nonexistent-executable")], log,
                    root=self.root, auth=None, cwd=self.source, timeout=30)
        failure = raised.exception
        self.assertFalse(failure.started)
        self.assertIsInstance(failure.__cause__, candidate.CommandFailure)
        self.assertEqual(failure.output, failure.__cause__.output)
        self.assertEqual(failure.output, log.read_text(encoding="utf-8"))
        self.assertEqual(failure.log, log)
        self.assertIn("inspect the preserved log", str(failure))

    def test_build_settings_failure_uses_safe_environment_and_stops_preflight(self) -> None:
        failure = candidate.CandidateError("synthetic build settings failure")
        with mock.patch.dict(os.environ, {"PATH": INHERITED_PATH,
                                         "PRIVATEROOM_ENV_MARKER": "retained"}):
            with mock.patch.object(candidate, "logged_command", return_value=""):
                with mock.patch.object(candidate, "capture_command", side_effect=failure) as command:
                    with self.assertRaises(candidate.CandidateError) as raised:
                        candidate.source_preflight(self.root, self.source)
        self.assertIs(raised.exception, failure)
        command.assert_called_once()
        self.assertIn("-showBuildSettings", command.call_args.args[0])
        self.assertEqual(command.call_args.kwargs["environment"]["PATH"], SYSTEM_PATH)
        self.assertEqual(command.call_args.kwargs["environment"]["PRIVATEROOM_ENV_MARKER"],
                         "retained")
        self.assertFalse((self.root / "release-build-settings.json").exists())


class XcodeDiagnosticTests(WorkspaceCase):
    def test_only_explicit_errors_and_three_context_lines_are_selected(self) -> None:
        output = "\n".join([
            "2026-12-13T18:20:00+00:00",
            json.dumps(["/usr/bin/xcodebuild", "error: command header must be excluded"]),
            "unrelated build configuration before error",
            "error: exportArchive Copy failed",
            "copy source directory",
            "",
            "rsync: --extended-attributes: unknown option",
            "rsync could not preserve extended attributes",
            "unrelated fourth context line",
            '{"error": "structured payload must be excluded"}',
            "Error Domain=NSCocoaErrorDomain Code=4",
            "local file copy could not complete",
            "Live log: /synthetic private log location",
            "unrelated content after log header",
        ])
        diagnostic = candidate.xcode_failure_diagnostic(output, self.root, None)
        for selected in ("error: exportArchive Copy failed",
                         "rsync: --extended-attributes: unknown option",
                         "rsync could not preserve extended attributes",
                         "Error Domain=NSCocoaErrorDomain Code=4",
                         "local file copy could not complete"):
            self.assertIn(selected, diagnostic)
        for excluded in ("2026-12-13", "/usr/bin/xcodebuild", "command header",
                         "unrelated", "structured payload", "Live log:"):
            self.assertNotIn(excluded, diagnostic)
        self.assertEqual(len(diagnostic.splitlines()), 6)

    def test_selected_diagnostics_redact_paths_credentials_controls_and_urls_without_reading_files(self) -> None:
        auth = candidate.ASCAuth(
            key_id="SYNTHKEY01",
            issuer_id="11111111-2222-4333-8444-555555555555",
            key_path=self.root / "credentials" / "AuthKey_SYNTHKEY01.p8",
        )
        email = "fixture.owner@example.invalid"
        home_path = Path.home() / "Downloads" / "PrivateRoom.command"
        output = "\n".join([
            json.dumps(["/usr/bin/xcodebuild", *auth.xcode_arguments()]),
            "\x1b[31merror: exportArchive Copy failed\x1b[0m\x00\x07",
            "Locations: " + str(self.root / "logs" / "failure.xcdistributionlogs")
            + " and " + str(home_path),
            "Authentication: " + str(auth.key_path) + " " + auth.key_id + " " + auth.issuer_id,
            "Account: " + email,
            "error: token=fixture-token password='fixture password'",
            "Authorization: Bearer fixture-bearer",
            "Cookie=fixture-cookie; refresh_token=fixture-refresh access-token=fixture-access secret=fixture-secret",
            "Request: https://fixture-user:fixture-password@example.invalid/copy?token=fixture-query",
        ])
        with mock.patch.object(Path, "read_text", side_effect=AssertionError("Unexpected log read")):
            with mock.patch.object(Path, "read_bytes", side_effect=AssertionError("Unexpected key/log read")):
                diagnostic = candidate.xcode_failure_diagnostic(output, self.root, auth)
        self.assertIn("exportArchive Copy failed", diagnostic)
        for marker in ("<WORKSPACE>", "<HOME>", "<ASC_KEY_PATH>", "<ASC_KEY_ID>",
                       "<ASC_ISSUER>", "<EMAIL>", "<REDACTED>", "<URL>"):
            self.assertIn(marker, diagnostic)
        for private in (str(self.root), str(Path.home()), str(auth.key_path), auth.key_id,
                        auth.issuer_id, email, "fixture-token", "fixture password",
                        "fixture-bearer", "fixture-cookie", "fixture-refresh",
                        "fixture-access", "fixture-secret", "fixture-user",
                        "fixture-password", "fixture-query", "\x1b", "\x00", "\x07"):
            self.assertNotIn(private, diagnostic)

    def test_diagnostics_are_bounded_and_unselected_output_is_not_dumped(self) -> None:
        for output in ("error: " + "x" * 12000,
                       "\n".join("error: diagnostic-" + str(index) for index in range(50))):
            with self.subTest(multiline="\n" in output):
                diagnostic = candidate.xcode_failure_diagnostic(output, self.root, None)
                self.assertTrue(diagnostic.strip())
                self.assertLessEqual(len(diagnostic), 4096)
                self.assertLessEqual(len(diagnostic.splitlines()), 12)
        fallback = candidate.xcode_failure_diagnostic(
            '["error: synthetic command header"]\nunselected confidential payload\n',
            self.root, None)
        self.assertTrue(fallback.strip())
        self.assertIn("inspect the preserved log", fallback)
        self.assertNotIn("confidential", fallback)
        self.assertNotIn("command header", fallback)


class ExportArtifactBoundaryTests(WorkspaceCase):
    def setUp(self) -> None:
        super().setUp()
        self.archive = self.root / "attempts" / "archive" / "PrivateRoom.xcarchive"
        self.archive.mkdir(parents=True)
        (self.archive / "app.bin").write_bytes(b"synthetic preserved archive fixture")
        self.ipa = self.root / "attempts" / "export" / "PrivateRoom.ipa"
        self.ipa.parent.mkdir()
        self.ipa.write_bytes(b"synthetic distribution fixture; not a native IPA")

    def preserved_state(self, *, include_ipa: bool = False) -> candidate.BuildState:
        state = candidate.BuildState(
            run_attempt=1,
            toolchain="Xcode synthetic fixture",
            source_sha256=candidate.sha256_tree(self.source),
            archive=candidate.ArtifactRecord(
                self.archive.relative_to(self.root).as_posix(),
                candidate.sha256_tree(self.archive),
            ),
            ipa=(candidate.ArtifactRecord(
                self.ipa.relative_to(self.root).as_posix(),
                candidate.sha256_file(self.ipa),
            ) if include_ipa else None),
        )
        candidate.save_state(self.root, state)
        return state

    def test_archive_failure_receives_safe_path_without_registering_an_artifact(self) -> None:
        state = candidate.BuildState(source_sha256=candidate.sha256_tree(self.source))
        candidate.save_state(self.root, state)
        original_state = (self.root / "state.json").read_bytes()
        failure = candidate.CommandFailure("Command failed (exit 65)",
                                           output="error: synthetic archive failure\n")
        with mock.patch.dict(os.environ, {"PATH": INHERITED_PATH}):
            with mock.patch.object(candidate, "logged_command", side_effect=failure) as command:
                with mock.patch.object(candidate, "verify_archive") as verification:
                    with self.assertRaises(candidate.CommandFailure):
                        candidate.build_artifacts(self.root, self.source, state, None)
        command.assert_called_once()
        self.assertEqual(command.call_args.args[0][-1], "archive")
        self.assertEqual(command.call_args.kwargs["environment"]["PATH"], SYSTEM_PATH)
        self.assertEqual(command.call_args.kwargs["timeout"], 5400)
        verification.assert_not_called()
        self.assertIsNone(state.archive)
        self.assertIsNone(state.ipa)
        self.assertEqual(state.upload_status, "not_started")
        self.assertEqual((self.root / "state.json").read_bytes(), original_state)

    def test_export_failure_reuses_the_recorded_archive_and_preserves_state_and_logs(self) -> None:
        state = self.preserved_state()
        original_state = (self.root / "state.json").read_bytes()
        original_archive = state.archive
        original_archive_bytes = (self.archive / "app.bin").read_bytes()
        old_log = self.root / "logs" / "previous-export.log"
        old_log.write_text("earlier evidence\n", encoding="utf-8")
        raw_output = ("error: exportArchive Copy failed\n"
                      "rsync: --extended-attributes: unknown option\n")
        calls: List[Tuple[str, ...]] = []
        failures: List[candidate.CommandFailure] = []

        def fail_export(arguments: Sequence[str], log: Path, *, cwd: Optional[Path] = None,
                        environment: Optional[Mapping[str, str]] = None, timeout: int = 3600) -> str:
            calls.append(tuple(arguments))
            self.assertEqual(arguments[0], "/usr/bin/xcodebuild")
            self.assertIn("-exportArchive", arguments)
            self.assertEqual(arguments[arguments.index("-archivePath") + 1], str(self.archive))
            options = Path(arguments[arguments.index("-exportOptionsPlist") + 1])
            self.assertEqual(plistlib.loads(options.read_bytes())["destination"], "export")
            self.assertEqual(cwd, self.source)
            self.assertEqual(timeout, 2700)
            self.assertIsNotNone(environment)
            self.assertEqual(dict(environment or {})["PATH"], SYSTEM_PATH)
            log.write_text(raw_output, encoding="utf-8")
            failure = candidate.CommandFailure("Command failed (exit 70)", log=log,
                                               output=raw_output, started=True)
            failures.append(failure)
            raise failure

        with mock.patch.dict(os.environ, {"PATH": INHERITED_PATH}):
            with mock.patch.object(candidate, "verify_archive") as archive_check:
                with mock.patch.object(candidate, "verify_ipa") as ipa_check:
                    with mock.patch.object(candidate, "logged_command", side_effect=fail_export):
                        with self.assertRaises(candidate.CommandFailure) as raised:
                            candidate.build_artifacts(self.root, self.source, state, None)
        self.assertEqual(len(calls), 1)
        archive_check.assert_called_once_with(self.root, self.archive)
        ipa_check.assert_not_called()
        self.assertIs(raised.exception.__cause__, failures[0])
        self.assertEqual(raised.exception.output, raw_output)
        self.assertEqual(raised.exception.log, failures[0].log)
        self.assertTrue(raised.exception.started)
        self.assertIn("exportArchive Copy failed", str(raised.exception))
        self.assertEqual(failures[0].log.read_text(encoding="utf-8"), raw_output)
        self.assertEqual(old_log.read_text(encoding="utf-8"), "earlier evidence\n")
        self.assertEqual(state.archive, original_archive)
        self.assertEqual((self.archive / "app.bin").read_bytes(), original_archive_bytes)
        self.assertIsNone(state.ipa)
        self.assertEqual(state.upload_status, "not_started")
        self.assertIsNone(state.upload_log)
        self.assertEqual((self.root / "state.json").read_bytes(), original_state)
        candidate.verify_preserved_artifacts(self.root, state)

    def test_upload_safe_path_preserves_raw_failures_and_the_existing_retry_classification(self) -> None:
        outputs = (
            ("error: transport disconnected after request\n", "uncertain"),
            ('ERROR ITMS-90592: "Invalid Export Compliance Code. The supplied code is invalid."\n',
             "failed"),
        )
        proof = candidate.CIProof(candidate.WORKFLOW_RUN_ID, 1, candidate.SOURCE_COMMIT,
                                  "https://github.com/" + candidate.REPOSITORY + "/actions/runs/"
                                  + str(candidate.WORKFLOW_RUN_ID))
        for raw_output, expected_status in outputs:
            with self.subTest(status=expected_status):
                state = self.preserved_state(include_ipa=True)
                failures: List[candidate.CommandFailure] = []

                def fail_upload(arguments: Sequence[str], log: Path, *, cwd: Optional[Path] = None,
                                environment: Optional[Mapping[str, str]] = None,
                                timeout: int = 3600) -> str:
                    self.assertIn("-exportArchive", arguments)
                    options = Path(arguments[arguments.index("-exportOptionsPlist") + 1])
                    self.assertEqual(plistlib.loads(options.read_bytes())["destination"], "upload")
                    self.assertEqual(dict(environment or {})["PATH"], SYSTEM_PATH)
                    self.assertEqual(cwd, self.source)
                    self.assertEqual(timeout, 3600)
                    log.write_text(raw_output, encoding="utf-8")
                    failure = candidate.CommandFailure("Command failed (exit 70)", log=log,
                                                       output=raw_output, started=True)
                    failures.append(failure)
                    raise failure

                with mock.patch.dict(os.environ, {"PATH": INHERITED_PATH}):
                    with mock.patch.object(candidate, "verify_ci", return_value=proof):
                        with mock.patch.object(candidate, "run_xcode_command") as diagnostic_wrapper:
                            with mock.patch.object(candidate, "logged_command", side_effect=fail_upload):
                                with self.assertRaises(candidate.CommandFailure) as raised:
                                    candidate.upload_archive(self.root, self.source, state, None, False)
                diagnostic_wrapper.assert_not_called()
                self.assertIs(raised.exception, failures[0])
                self.assertEqual(raised.exception.output, raw_output)
                self.assertEqual(state.upload_status, expected_status)
                self.assertEqual(candidate.load_state(self.root).upload_status, expected_status)
                candidate.verify_preserved_artifacts(self.root, state)
                with self.assertRaises(candidate.CandidateError):
                    candidate.resume_upload_action(state.upload_status, False)
                if expected_status == "uncertain":
                    with self.assertRaises(candidate.CandidateError):
                        candidate.resume_upload_action(state.upload_status, True)
                else:
                    self.assertEqual(candidate.resume_upload_action(state.upload_status, True), "upload")


if __name__ == "__main__":
    unittest.main()
