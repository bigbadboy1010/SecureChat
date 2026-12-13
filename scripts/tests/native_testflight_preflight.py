#!/usr/bin/env python3
"""Exercise native source preflight and signature CLI rules without signing or uploading.

This separate integration probe requires full Xcode. Portable test discovery does
not invoke it. Its temporary checkout and evidence are outside the repository;
no developer account, keychain identity or App Store credential is accessed.
"""

from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass, field
from datetime import datetime, timezone
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from typing import Dict, List, Mapping, Optional, Protocol, Sequence, cast


class ProbeError(RuntimeError):
    """The native source-preflight contract was not satisfied."""


class CandidateState(Protocol):
    source_sha256: Optional[str]
    toolchain: str
    archive: object
    ipa: object
    upload_status: str


class CandidateAPI(Protocol):
    SOURCE_COMMIT: str
    PROJECT: str

    def BuildState(self) -> CandidateState: ...
    def ensure_source(self, root: Path) -> Path: ...
    def source_preflight(self, root: Path, source: Path) -> None: ...
    def verify_source_checkout(self, source: Path, context: str = "Isolated source checkout is not pristine") -> None: ...
    def verify_preserved_artifacts(self, root: Path, state: CandidateState) -> None: ...
    def sha256_tree(self, root: Path) -> str: ...
    def save_state(self, root: Path, state: CandidateState) -> None: ...
    def load_state(self, root: Path) -> CandidateState: ...
    def check_native_tools(self) -> str: ...
    def code_signing_requirement(self, *, distribution: bool) -> str: ...
    def codesign_verification_arguments(self, app: Path, requirement: str) -> List[str]: ...
    def git_environment(self) -> Dict[str, str]: ...
    def git_arguments(self, *arguments: str) -> List[str]: ...
    def capture_command(self, command: Sequence[str], *, cwd: Optional[Path] = None,
                        environment: Optional[Mapping[str, str]] = None, timeout: int = 120) -> str: ...


@dataclass
class SourceObservation:
    stage: str
    git_status: str
    ignored_files: List[str]
    workspace_entries: List[str]


@dataclass
class SignatureObservation:
    name: str
    arguments: List[str]
    return_code: int
    stdout: str
    stderr: str
    output_truncated: bool


@dataclass
class Evidence:
    schema: int = 1
    result: str = "running"
    started_at: str = ""
    completed_at: str = ""
    tooling_head: str = ""
    tooling_checkout: str = ""
    app_source_commit: str = ""
    xcode_version: str = ""
    candidate_workspace: str = ""
    source_sha256_before: str = ""
    source_sha256_after_first_preflight: str = ""
    source_sha256_after_resume: str = ""
    initial_state_preserved: bool = False
    saved_source_state_preserved: bool = False
    archive_created: bool = False
    ipa_created: bool = False
    upload_attempted: bool = False
    signature_cli_verified: bool = False
    observations: List[SourceObservation] = field(default_factory=list)
    signature_observations: List[SignatureObservation] = field(default_factory=list)
    error: Optional[str] = None


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ProbeError(message)


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def load_candidate() -> CandidateAPI:
    script = Path(__file__).resolve().parents[1] / "build-testflight-candidate.py"
    spec = importlib.util.spec_from_file_location("native_preflight_candidate", script)
    require(spec is not None and spec.loader is not None, "Cannot import the candidate helper")
    if spec is None or spec.loader is None:
        raise ProbeError("Cannot import the candidate helper")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    sys.dont_write_bytecode = True
    spec.loader.exec_module(module)
    return cast(CandidateAPI, module)


def observe(candidate: CandidateAPI, source: Path, stage: str) -> SourceObservation:
    environment = candidate.git_environment()
    status = candidate.capture_command(candidate.git_arguments(
        "status", "--porcelain=v1", "--untracked-files=all", "--ignored=matching"),
        cwd=source, environment=environment)
    ignored = candidate.capture_command(candidate.git_arguments(
        "ls-files", "--others", "--ignored", "--exclude-standard", "-z"),
        cwd=source, environment=environment)
    workspace = source / candidate.PROJECT / "project.xcworkspace" / "xcshareddata"
    entries: List[str] = []
    if workspace.exists() or workspace.is_symlink():
        entries.append(workspace.relative_to(source).as_posix())
        if workspace.is_dir() and not workspace.is_symlink():
            entries.extend(path.relative_to(source).as_posix() for path in sorted(workspace.rglob("*")))
    return SourceObservation(stage, status, [name for name in ignored.split("\0") if name], entries)


def assert_no_distribution(root: Path, state: CandidateState) -> None:
    require(state.archive is None and state.ipa is None and state.upload_status == "not_started",
            "Native preflight must not create an archive, IPA or upload state")
    require(not any(root.rglob("*.xcarchive")), "Unexpected archive exists in the preflight workspace")
    require(not any(root.rglob("*.ipa")), "Unexpected IPA exists in the preflight workspace")
    require(not any((root / "attempts").iterdir()), "Preflight created an archive/export/upload attempt directory")


def signature_command(arguments: Sequence[str], name: str, evidence: Evidence) -> subprocess.CompletedProcess[str]:
    environment = dict(os.environ)
    environment.update({"LC_ALL": "C", "LANG": "C"})
    try:
        completed = subprocess.run(
            list(arguments), stdin=subprocess.DEVNULL, capture_output=True, text=True,
            encoding="utf-8", errors="replace", env=environment, timeout=30, check=False)
    except subprocess.TimeoutExpired as error:
        raise ProbeError(name + ": native signature command exceeded 30 seconds") from error
    except OSError as error:
        raise ProbeError(name + ": native signature command could not start: " + str(error)) from error
    output_limit = 2048
    evidence.signature_observations.append(SignatureObservation(
        name=name, arguments=list(arguments), return_code=completed.returncode,
        stdout=completed.stdout.strip()[:output_limit], stderr=completed.stderr.strip()[:output_limit],
        output_truncated=len(completed.stdout.strip()) > output_limit or len(completed.stderr.strip()) > output_limit))
    return completed


def inline_requirement_argument(arguments: Sequence[str]) -> str:
    require(arguments.count("-R") == 1, "The production verification command must contain exactly one -R option")
    requirement_index = arguments.index("-R") + 1
    require(requirement_index < len(arguments), "The production verification command is missing its requirement")
    requirement = arguments[requirement_index]
    require(requirement.startswith("=") and len(requirement) > 1,
            "The production verification command must pass an explicit inline requirement")
    return requirement


def verify_signature_cli(candidate: CandidateAPI, evidence: Evidence) -> None:
    target = Path("/usr/bin/true")
    require(target.is_file(), "The Apple-signed system binary /usr/bin/true is unavailable")
    arguments = candidate.codesign_verification_arguments(target, "anchor apple")
    inline_requirement = inline_requirement_argument(arguments)
    positive = signature_command(arguments, "apple_anchor_accepts_system_binary", evidence)
    require(positive.returncode == 0, "The production command did not accept the Apple-signed system binary")

    legacy_arguments = list(arguments)
    legacy_arguments[legacy_arguments.index("-R") + 1] = inline_requirement[1:]
    legacy = signature_command(legacy_arguments, "legacy_missing_inline_prefix_reproduced", evidence)
    legacy_output = (legacy.stdout + "\n" + legacy.stderr).lower()
    require(legacy.returncode != 0 and "no such file or directory" in legacy_output
            and "invalid requirement specification" in legacy_output,
            "The missing-prefix regression did not reproduce the observed requirement-file error")

    wrong_identifier = 'anchor apple and identifier "org.francois.PrivateRoom.CodesignNegativeProbe"'
    negative_arguments = candidate.codesign_verification_arguments(target, wrong_identifier)
    inline_requirement_argument(negative_arguments)
    negative = signature_command(negative_arguments, "wrong_identifier_rejected_as_requirement", evidence)
    negative_output = (negative.stdout + "\n" + negative.stderr).lower()
    require(negative.returncode != 0 and "failed to satisfy" in negative_output
            and "invalid requirement specification" not in negative_output
            and "no such file or directory" not in negative_output,
            "A syntactically valid but incorrect identifier was not rejected by requirement evaluation")

    for distribution, name in ((False, "archive_product_requirement_parses"),
                               (True, "distribution_product_requirement_parses")):
        requirement = candidate.code_signing_requirement(distribution=distribution)
        product_arguments = candidate.codesign_verification_arguments(target, requirement)
        parsed = signature_command(
            ["/usr/bin/csreq", "-r", inline_requirement_argument(product_arguments), "-t"], name, evidence)
        require(parsed.returncode == 0 and bool(parsed.stdout.strip()),
                name + ": Apple's requirement compiler rejected the production requirement")
    evidence.signature_cli_verified = True


def run_probe(candidate: CandidateAPI, root: Path, evidence: Evidence) -> None:
    evidence.xcode_version = candidate.check_native_tools()
    evidence.app_source_commit = candidate.SOURCE_COMMIT
    evidence.candidate_workspace = str(root)
    evidence.tooling_checkout = candidate.capture_command(
        candidate.git_arguments("rev-parse", "HEAD"),
        cwd=Path(__file__).resolve().parents[2], environment=candidate.git_environment()).strip()
    state = candidate.BuildState()
    candidate.save_state(root, state)

    print("[1/5] Fetch the exact reviewed application source into an isolated checkout.", flush=True)
    source = candidate.ensure_source(root)
    evidence.source_sha256_before = candidate.sha256_tree(source)
    initial_state = (root / "state.json").read_bytes()
    evidence.observations.append(observe(candidate, source, "pristine_pinned_source"))

    print("[2/5] Reproduce the reported empty-directory Git status and recover the same state.", flush=True)
    generated = source / candidate.PROJECT / "project.xcworkspace" / "xcshareddata" / "swiftpm" / "configuration"
    generated.mkdir(parents=True, mode=0o700)
    before = observe(candidate, source, "reported_empty_directory_reproduction")
    evidence.observations.append(before)
    require(bool(before.git_status.strip()), "The reported ignored-directory false positive was not reproduced")
    require("xcshareddata" in before.git_status, "Unexpected Git status for the empty-directory reproduction")
    require(not before.ignored_files, "The reproduction must contain directories only, with no ignored file")

    recovered = candidate.load_state(root)
    require(recovered.source_sha256 is None, "The reported failed preflight must have no stored source digest")
    assert_no_distribution(root, recovered)
    require(candidate.ensure_source(root) == source, "Recovery replaced the isolated checkout path")
    require(candidate.sha256_tree(source) == evidence.source_sha256_before,
            "Empty-directory recovery did not restore the original complete source digest")
    require((root / "state.json").read_bytes() == initial_state, "Recovery unexpectedly rewrote the preflight state")
    evidence.initial_state_preserved = True
    evidence.observations.append(observe(candidate, source, "after_empty_directory_recovery"))

    print("[3/5] Run real crypto, release-gate and Xcode build-settings preflight.", flush=True)
    candidate.source_preflight(root, source)
    evidence.observations.append(observe(candidate, source, "after_first_native_preflight_before_normalization"))
    candidate.verify_source_checkout(source, "First native preflight changed the pinned source")
    evidence.source_sha256_after_first_preflight = candidate.sha256_tree(source)
    require(evidence.source_sha256_after_first_preflight == evidence.source_sha256_before,
            "The native preflight changed the complete pinned source digest")
    recovered.source_sha256 = evidence.source_sha256_after_first_preflight
    recovered.toolchain = evidence.xcode_version
    candidate.save_state(root, recovered)
    saved_state = (root / "state.json").read_bytes()
    assert_no_distribution(root, recovered)

    print("[4/5] Resume and repeat the native preflight with the preserved source digest.", flush=True)
    resumed = candidate.load_state(root)
    candidate.verify_preserved_artifacts(root, resumed)
    require(candidate.ensure_source(root) == source, "Resume replaced the isolated checkout path")
    candidate.source_preflight(root, source)
    evidence.observations.append(observe(candidate, source, "after_resumed_native_preflight_before_normalization"))
    candidate.verify_source_checkout(source, "Resumed native preflight changed the pinned source")
    candidate.verify_preserved_artifacts(root, resumed)
    evidence.source_sha256_after_resume = candidate.sha256_tree(source)
    require(evidence.source_sha256_after_resume == evidence.source_sha256_before,
            "Resumed native preflight changed the complete pinned source digest")
    require((root / "state.json").read_bytes() == saved_state, "Read-only resume changed the saved source state")
    evidence.saved_source_state_preserved = True
    evidence.observations.append(observe(candidate, source, "after_resumed_native_preflight"))
    assert_no_distribution(root, candidate.load_state(root))

    print("[5/5] Verify real codesign inline requirements and parse both production signing rules.", flush=True)
    verify_signature_cli(candidate, evidence)
    assert_no_distribution(root, candidate.load_state(root))
    evidence.result = "passed"


def preserve_evidence(root: Path, output: Path, evidence: Evidence) -> None:
    logs = output / "logs"
    logs.mkdir(mode=0o700, exist_ok=True)
    for path in sorted((root / "logs").glob("*.log")):
        require(path.is_file() and not path.is_symlink(), "Unexpected log type in native preflight evidence")
        shutil.copyfile(path, logs / path.name)
    for name in ("state.json", "release-build-settings.json"):
        source = root / name
        if source.exists():
            require(source.is_file() and not source.is_symlink(), "Unexpected preflight evidence file: " + name)
            shutil.copyfile(source, output / name)
    evidence.completed_at = utc_now()
    (output / "evidence.json").write_text(json.dumps(asdict(evidence), indent=2, sort_keys=True) + "\n", encoding="utf-8")


def main(arguments: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="New directory for sanitized native preflight evidence")
    args = parser.parse_args(arguments)
    if sys.platform != "darwin":
        print("ERROR: This integration probe requires macOS and full Xcode; it does not simulate native results.", file=sys.stderr)
        return 1
    os.umask(0o077)
    output = cast(Path, args.output).absolute()
    try:
        require(not output.exists() and not output.is_symlink(), "Evidence output must be a new directory")
        output.mkdir(parents=True, mode=0o700)
        root = Path(tempfile.mkdtemp(prefix="privateroom-native-preflight-"))
        for name in ("logs", "attempts"):
            (root / name).mkdir(mode=0o700)
    except (OSError, ProbeError) as error:
        print("ERROR: " + str(error), file=sys.stderr)
        return 1

    evidence = Evidence(started_at=utc_now(), tooling_head=os.environ.get("PRIVATE_ROOM_TOOLING_COMMIT", ""))
    candidate: Optional[CandidateAPI] = None
    exit_code = 0
    try:
        candidate = load_candidate()
        run_probe(candidate, root, evidence)
    except Exception as error:
        evidence.result = "failed"
        evidence.error = type(error).__name__ + ": " + str(error)
        exit_code = 1
        print("ERROR: " + evidence.error, file=sys.stderr)
        source = root / "source"
        if candidate is not None and source.is_dir():
            try:
                evidence.observations.append(observe(candidate, source, "failure_state"))
            except Exception as diagnostic_error:
                evidence.error += "; diagnostic collection failed: " + str(diagnostic_error)
    finally:
        try:
            preserve_evidence(root, output, evidence)
        except (OSError, ProbeError, ValueError) as error:
            exit_code = 1
            print("ERROR: Cannot preserve all native preflight evidence: " + str(error), file=sys.stderr)

    print("Native preflight result: " + evidence.result + "; evidence: " + str(output), flush=True)
    print("No archive, signing operation or Apple upload was performed.", flush=True)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
