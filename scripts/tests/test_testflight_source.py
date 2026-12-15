"""Real-Git regressions for Xcode's empty generated SwiftPM directories.

These tests never invoke Xcode, codesign, Apple services or a remote Git host.
The synthetic preflight creates only the directory hierarchy observed in the
failing Mac workflow; archive fixtures are plain bytes, not signing evidence.
"""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
from typing import Dict, Mapping, Optional, Sequence
import unittest
from unittest import mock


SCRIPT = Path(__file__).resolve().parents[1] / "build-testflight-candidate.py"
SPEC = importlib.util.spec_from_file_location("testflight_source_candidate", SCRIPT)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("Cannot import the pinned TestFlight candidate helper")
candidate = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = candidate
SPEC.loader.exec_module(candidate)

GENERATED_ROOT = Path("PrivateChat.xcodeproj/project.xcworkspace/xcshareddata")
GENERATED_DIRECTORIES = (
    GENERATED_ROOT,
    GENERATED_ROOT / "swiftpm",
    GENERATED_ROOT / "swiftpm/configuration",
)
FIXTURE_ORIGIN = "https://example.invalid/PrivateRoom-source-fixture.git"


class SourceCheckoutTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name) / "candidate"
        self.root.mkdir(mode=0o700)
        self.source = self.root / "source"
        self.source.mkdir(mode=0o700)
        (self.root / "logs").mkdir(mode=0o700)
        (self.root / "attempts").mkdir(mode=0o700)
        self.git("init", "--quiet")
        files = {
            ".gitignore": "*.xcodeproj\nxcuserdata/\n*.log\n",
            "App.swift": "struct SyntheticApp {}\n",
            "PrivateChat.xcodeproj/project.pbxproj": "synthetic pinned project\n",
            "PrivateChat.xcodeproj/project.xcworkspace/contents.xcworkspacedata": (
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<Workspace version="1.0"><FileRef location="self:"/></Workspace>\n'
            ),
            "PrivateChat.xcodeproj/xcshareddata/xcschemes/PrivateChat.xcscheme": (
                '<Scheme version="1.3"><BuildAction/></Scheme>\n'
            ),
            "PrivateChat.xcodeproj/xcuserdata/fixture.xcuserdatad/xcschemes/xcschememanagement.plist": (
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<plist version="1.0"><dict><key>SchemeUserState</key><dict/></dict></plist>\n'
            ),
        }
        for relative, content in files.items():
            path = self.source / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content, encoding="utf-8")
        info_path = self.source / "Config/Info.plist"
        info_path.parent.mkdir()
        info_path.write_bytes(plistlib.dumps({"ITSAppUsesNonExemptEncryption": True}))
        self.git("add", "--force", "--", ".gitignore", "App.swift", "PrivateChat.xcodeproj", "Config")
        self.git("-c", "user.name=PrivateRoom Test", "-c", "user.email=test@example.invalid",
                 "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Synthetic reviewed tree")
        self.git("remote", "add", "origin", FIXTURE_ORIGIN)
        self.commit = self.git("rev-parse", "HEAD").strip()
        commit_patch = mock.patch.object(candidate, "SOURCE_COMMIT", self.commit)
        origin_patch = mock.patch.object(candidate, "GIT_URL", FIXTURE_ORIGIN)
        commit_patch.start()
        origin_patch.start()
        self.addCleanup(commit_patch.stop)
        self.addCleanup(origin_patch.stop)
        self.original_hash = candidate.sha256_tree(self.source)

    def git(self, *arguments: str) -> str:
        result = subprocess.run(
            candidate.git_arguments(*arguments), cwd=self.source,
            env=candidate.git_environment(), check=True,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        return result.stdout

    def create_generated_directories(self) -> None:
        for relative in GENERATED_DIRECTORIES:
            (self.source / relative).mkdir(parents=True, exist_ok=True)

    def assert_original_source(self) -> None:
        self.assertEqual(candidate.sha256_tree(self.source), self.original_hash)
        self.assertEqual(self.git("status", "--porcelain=v1", "--untracked-files=all", "--ignored=matching"), "")

    def test_pristine_checkout_is_accepted_without_changes(self) -> None:
        self.assertEqual(candidate.normalize_generated_xcode_directories(self.source), ())
        candidate.verify_source_checkout(self.source)
        self.assertEqual(candidate.ensure_source(self.root), self.source)
        self.assert_original_source()

    def test_empty_xcode_directory_hierarchy_reproduces_dirty_status_and_is_normalized(self) -> None:
        self.create_generated_directories()
        status = self.git("status", "--porcelain=v1", "--untracked-files=all", "--ignored=matching")
        self.assertIn("!! " + GENERATED_ROOT.as_posix() + "/", status)
        self.assertNotEqual(candidate.sha256_tree(self.source), self.original_hash)

        removed = candidate.normalize_generated_xcode_directories(self.source)

        self.assertEqual(set(removed), {path.as_posix() for path in GENERATED_DIRECTORIES})
        self.assertFalse((self.source / GENERATED_ROOT).exists())
        self.assert_original_source()
        self.assertEqual(candidate.normalize_generated_xcode_directories(self.source), ())

    def test_partial_known_empty_hierarchy_is_allowed(self) -> None:
        (self.source / GENERATED_ROOT / "swiftpm/configuration").mkdir(parents=True)
        candidate.verify_source_checkout(self.source)
        self.assert_original_source()

    def test_failed_preflight_state_with_no_source_digest_resumes_without_data_loss(self) -> None:
        state = candidate.BuildState(source_commit=self.commit)
        candidate.save_state(self.root, state)
        state_bytes = (self.root / "state.json").read_bytes()
        previous_log = self.root / "logs/previous-preflight.log"
        previous_log.write_bytes(b"preserved previous preflight evidence\n")
        self.create_generated_directories()

        restored = candidate.load_state(self.root)
        self.assertIsNone(restored.source_sha256)
        self.assertIsNone(restored.archive)
        self.assertIsNone(restored.ipa)
        self.assertEqual(restored.upload_status, "not_started")
        self.assertEqual(candidate.ensure_source(self.root), self.source)

        self.assertEqual((self.root / "state.json").read_bytes(), state_bytes)
        self.assertEqual(previous_log.read_bytes(), b"preserved previous preflight evidence\n")
        self.assert_original_source()

    def test_preflight_then_restart_preserves_original_hash_and_evidence(self) -> None:
        state = candidate.BuildState(source_commit=self.commit)
        candidate.save_state(self.root, state)
        state_bytes = (self.root / "state.json").read_bytes()
        settings: Dict[str, object] = {
            "CONFIGURATION": "Release", "PRODUCT_BUNDLE_IDENTIFIER": candidate.BUNDLE_ID,
            "DEVELOPMENT_TEAM": candidate.TEAM_ID, "MARKETING_VERSION": candidate.VERSION,
            "CURRENT_PROJECT_VERSION": candidate.BUILD, "CODE_SIGN_STYLE": "Automatic",
            "CODE_SIGNING_ALLOWED": "YES", "CODE_SIGNING_REQUIRED": "YES", "PLATFORM_NAME": "iphoneos",
        }
        original_capture = candidate.capture_command

        def capture_with_synthetic_xcode(
            command: Sequence[str], *, cwd: Optional[Path] = None,
            environment: Optional[Mapping[str, str]] = None, timeout: int = 120,
        ) -> str:
            if command[0] == "/usr/bin/xcodebuild":
                self.assertIn("-showBuildSettings", command)
                self.create_generated_directories()
                return json.dumps([{"target": candidate.SCHEME, "buildSettings": settings}])
            return original_capture(command, cwd=cwd, environment=environment, timeout=timeout)

        candidate.ensure_source(self.root)
        with mock.patch.object(candidate, "logged_command", return_value="synthetic verification passed"):
            with mock.patch.object(candidate, "capture_command", side_effect=capture_with_synthetic_xcode):
                candidate.source_preflight(self.root, self.source)
        candidate.verify_source_checkout(self.source, "After synthetic Xcode preflight")
        evidence = (self.root / "release-build-settings.json").read_bytes()
        self.assertEqual((self.root / "state.json").read_bytes(), state_bytes)
        self.assert_original_source()

        state.source_sha256 = candidate.sha256_tree(self.source)
        candidate.save_state(self.root, state)
        self.create_generated_directories()
        candidate.verify_preserved_artifacts(self.root, candidate.load_state(self.root))
        self.assertEqual(candidate.ensure_source(self.root), self.source)
        self.assertEqual((self.root / "release-build-settings.json").read_bytes(), evidence)
        self.assert_original_source()

    def test_existing_source_archive_and_ipa_digests_are_unchanged(self) -> None:
        archive = self.root / "attempts/previous-archive/PrivateRoom.xcarchive"
        archive.mkdir(parents=True)
        (archive / "app.bin").write_bytes(b"synthetic existing archive, not a signed build")
        ipa = self.root / "attempts/previous-export/PrivateRoom.ipa"
        ipa.parent.mkdir()
        ipa.write_bytes(b"synthetic existing exported artifact")
        archive_hash, ipa_hash = candidate.sha256_tree(archive), candidate.sha256_file(ipa)
        state = candidate.BuildState(
            source_commit=self.commit, source_sha256=self.original_hash,
            archive=candidate.ArtifactRecord(archive.relative_to(self.root).as_posix(), archive_hash),
            ipa=candidate.ArtifactRecord(ipa.relative_to(self.root).as_posix(), ipa_hash),
        )
        candidate.save_state(self.root, state)
        state_bytes = (self.root / "state.json").read_bytes()
        self.create_generated_directories()

        candidate.verify_preserved_artifacts(self.root, candidate.load_state(self.root))

        self.assertEqual((self.root / "state.json").read_bytes(), state_bytes)
        self.assertEqual(candidate.sha256_tree(archive), archive_hash)
        self.assertEqual(candidate.sha256_file(ipa), ipa_hash)
        self.assert_original_source()

    def test_tracked_source_change_is_rejected_with_path_diagnosis(self) -> None:
        changed = self.source / "App.swift"
        changed.write_text("struct ChangedApp {}\n", encoding="utf-8")
        with self.assertRaisesRegex(candidate.CandidateError, "App.swift"):
            candidate.verify_source_checkout(self.source, "After synthetic Xcode preflight")
        self.assertEqual(changed.read_text(encoding="utf-8"), "struct ChangedApp {}\n")

    def test_existing_tracked_user_metadata_changes_are_not_silently_exempted(self) -> None:
        relative = "PrivateChat.xcodeproj/xcuserdata/fixture.xcuserdatad/xcschemes/xcschememanagement.plist"
        changed = self.source / relative
        changed.write_bytes(b"changed existing tracked metadata")
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_source_checkout(self.source)
        self.assertEqual(changed.read_bytes(), b"changed existing tracked metadata")

    def test_unknown_ignored_file_in_generated_directory_is_rejected_and_preserved(self) -> None:
        for name in ("Package.resolved", "Unreviewed.xcconfig", "PrivateChat.xcscheme"):
            with self.subTest(name=name):
                self.create_generated_directories()
                unexpected = self.source / GENERATED_ROOT / "swiftpm" / name
                unexpected.write_bytes(b"unreviewed build-affecting file")
                with self.assertRaisesRegex(candidate.CandidateError, name):
                    candidate.verify_source_checkout(self.source)
                self.assertEqual(unexpected.read_bytes(), b"unreviewed build-affecting file")
                unexpected.unlink()
                candidate.verify_source_checkout(self.source)
                self.assert_original_source()

    def test_unknown_ignored_scheme_outside_generated_directory_is_rejected(self) -> None:
        scheme = self.source / "PrivateChat.xcodeproj/xcuserdata/other.xcuserdatad/xcschemes/PrivateChat.xcscheme"
        scheme.parent.mkdir(parents=True)
        scheme.write_bytes(b"unreviewed user scheme")
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_source_checkout(self.source)
        self.assertEqual(scheme.read_bytes(), b"unreviewed user scheme")

    def test_unknown_empty_directory_is_rejected_without_removing_it(self) -> None:
        for name in ("repositories", "plugins"):
            with self.subTest(name=name):
                self.create_generated_directories()
                unexpected = self.source / GENERATED_ROOT / "swiftpm" / name
                unexpected.mkdir()
                with self.assertRaisesRegex(candidate.CandidateError, name):
                    candidate.verify_source_checkout(self.source)
                self.assertTrue(unexpected.is_dir())
                self.assertEqual(list(unexpected.iterdir()), [])
                unexpected.rmdir()
                candidate.verify_source_checkout(self.source)
                self.assert_original_source()

    def test_symlink_at_allowed_leaf_cannot_remove_an_outside_directory(self) -> None:
        outside = self.root / "outside-configuration"
        outside.mkdir()
        marker = outside / "preserved.txt"
        marker.write_bytes(b"outside evidence")
        parent = self.source / GENERATED_ROOT / "swiftpm"
        parent.mkdir(parents=True)
        link = parent / "configuration"
        link.symlink_to(outside, target_is_directory=True)
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_source_checkout(self.source)
        self.assertTrue(link.is_symlink())
        self.assertEqual(marker.read_bytes(), b"outside evidence")

    def test_symlink_at_generated_root_is_rejected_without_touching_target(self) -> None:
        outside = self.root / "outside-generated"
        (outside / "swiftpm/configuration").mkdir(parents=True)
        (outside / "swiftpm/repositories").mkdir()
        original = candidate.sha256_tree(outside)
        link = self.source / GENERATED_ROOT
        link.symlink_to(outside, target_is_directory=True)
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_source_checkout(self.source)
        self.assertTrue(link.is_symlink())
        self.assertEqual(candidate.sha256_tree(outside), original)

    def test_symlink_at_workspace_parent_is_rejected_without_touching_target(self) -> None:
        workspace = self.source / "PrivateChat.xcodeproj/project.xcworkspace"
        outside = self.root / "outside-workspace"
        workspace.rename(outside)
        (outside / "xcshareddata/swiftpm/configuration").mkdir(parents=True)
        original = candidate.sha256_tree(outside)
        workspace.symlink_to(outside, target_is_directory=True)
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_source_checkout(self.source)
        self.assertTrue(workspace.is_symlink())
        self.assertEqual(candidate.sha256_tree(outside), original)

    def test_git_directory_symlink_is_rejected_before_source_normalization(self) -> None:
        actual_git = self.root / "outside-git"
        (self.source / ".git").rename(actual_git)
        (self.source / ".git").symlink_to(actual_git, target_is_directory=True)
        self.create_generated_directories()
        index_bytes = (actual_git / "index").read_bytes()
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_source_checkout(self.source)
        self.assertEqual((actual_git / "index").read_bytes(), index_bytes)
        self.assertTrue((self.source / GENERATED_ROOT / "swiftpm/configuration").is_dir())

    def test_source_directory_alias_is_rejected(self) -> None:
        actual_source = self.root / "outside-source"
        self.source.rename(actual_source)
        self.source.symlink_to(actual_source, target_is_directory=True)
        original = candidate.sha256_tree(actual_source)
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_source_checkout(self.source)
        self.assertTrue(self.source.is_symlink())
        self.assertEqual(candidate.sha256_tree(actual_source), original)

    def test_unexpected_origin_is_rejected_before_generated_directories_are_removed(self) -> None:
        self.git("remote", "set-url", "origin", "https://example.invalid/unreviewed.git")
        self.create_generated_directories()
        with self.assertRaises(candidate.CandidateError):
            candidate.verify_source_checkout(self.source)
        self.assertTrue((self.source / GENERATED_ROOT / "swiftpm/configuration").is_dir())


if __name__ == "__main__":
    unittest.main()
