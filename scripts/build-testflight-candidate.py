#!/usr/bin/env python3
"""Build and stage the reviewed PrivateRoom 1.5.3 (20) candidate on a Mac.

Without an action flag this performs read-only preflight checks. --archive-only
creates and verifies a signed archive and a distribution IPA. --execute also
uploads that same archive using Xcode's supported distribution workflow.
It does not change a checkout, increment a build number or release to testers.
Python 3.9+ and a configured, signed-in Xcode installation are required.
"""

from __future__ import annotations

import argparse
from contextlib import ExitStack, contextmanager
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import signal
import stat
import subprocess
import sys
import time
from typing import Dict, Iterator, List, Mapping, Optional, Sequence, Tuple, cast
import urllib.error
import urllib.request
import uuid
import zipfile


REPOSITORY = "bigbadboy1010/SecureChat"
SOURCE_COMMIT = "1faa2632aff9d2413321f87265c2a5a5bd47fca6"
WORKFLOW_RUN_ID = 49133738902
WORKFLOW_PATH = ".github/workflows/e2e.yml"
WORKFLOW_NAME = "ios-ci"
CI_JOB = "iOS build + unit tests"
REQUIRED_CI_STEPS = (
    "Build all crypto libraries from pinned reviewed sources",
    "Compile the app and tests before simulator startup",
    "Release compile gate",
    "Run the compiled simulator tests",
)
VERSION = "1.5.3"
BUILD = "20"
BUNDLE_ID = "org.francois.PrivateChat"
TEAM_ID = "355NB9T8RJ"
PROJECT = "PrivateChat.xcodeproj"
SCHEME = "PrivateChat"
SYSTEM_TOOL_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"
STATE_SCHEMA = 1
GIT_URL = "https://github.com/" + REPOSITORY + ".git"
RUN_URL = "https://github.com/" + REPOSITORY + "/actions/runs/" + str(WORKFLOW_RUN_ID)
SHA256_PATTERN = re.compile(r"^[0-9a-f]{64}$")
UPLOAD_STATES = {"not_started", "uploading", "uploaded", "failed", "uncertain"}


class CandidateError(RuntimeError):
    """A required identity, provenance, signing or resume check failed."""


class CommandFailure(CandidateError):
    def __init__(self, message: str, *, log: Optional[Path] = None,
                 output: str = "", started: bool = True) -> None:
        super().__init__(message)
        self.log = log
        self.output = output
        self.started = started


@dataclass(frozen=True)
class CIProof:
    run_id: int
    run_attempt: int
    head_sha: str
    url: str


@dataclass(frozen=True)
class ASCAuth:
    key_id: str
    issuer_id: str
    key_path: Path

    def xcode_arguments(self) -> List[str]:
        return ["-authenticationKeyID", self.key_id,
                "-authenticationKeyIssuerID", self.issuer_id,
                "-authenticationKeyPath", str(self.key_path)]


@dataclass(frozen=True)
class ArtifactRecord:
    relative_path: str
    sha256: str


@dataclass
class BuildState:
    schema: int = STATE_SCHEMA
    source_commit: str = SOURCE_COMMIT
    workflow_run_id: int = WORKFLOW_RUN_ID
    run_attempt: int = 0
    toolchain: str = ""
    source_sha256: Optional[str] = None
    archive: Optional[ArtifactRecord] = None
    ipa: Optional[ArtifactRecord] = None
    upload_status: str = "not_started"
    upload_log: Optional[str] = None
    uploaded_at: Optional[str] = None
    last_error: Optional[str] = None
    updated_at: str = ""


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CandidateError(message)


def mapping(value: object, context: str) -> Mapping[str, object]:
    require(isinstance(value, dict), context + ": JSON/plist object required")
    result = cast(Dict[object, object], value)
    require(all(isinstance(key, str) for key in result), context + ": invalid object keys")
    return cast(Mapping[str, object], result)


def object_list(value: object, context: str) -> List[Mapping[str, object]]:
    require(isinstance(value, list), context + ": array required")
    return [mapping(item, context) for item in cast(List[object], value)]


def positive_integer(value: object, context: str) -> int:
    require(type(value) is int and cast(int, value) > 0, context + ": positive integer required")
    return cast(int, value)


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def validate_run_metadata(payload: Mapping[str, object]) -> CIProof:
    require(payload.get("id") == WORKFLOW_RUN_ID, "Unexpected GitHub workflow run")
    require(payload.get("head_sha") == SOURCE_COMMIT, "CI head SHA is not the pinned candidate")
    require(payload.get("name") == WORKFLOW_NAME, "Unexpected CI workflow name")
    require(payload.get("path") == WORKFLOW_PATH, "Unexpected CI workflow path")
    for key in ("repository", "head_repository"):
        repository = mapping(payload.get(key), "CI " + key)
        require(repository.get("full_name") == REPOSITORY, "CI repository/fork differs from the reviewed repository")
    require(payload.get("status") == "completed" and payload.get("conclusion") == "success",
            "Pinned native CI is not completed/success; build and upload remain blocked: " + RUN_URL)
    attempt = positive_integer(payload.get("run_attempt"), "CI run_attempt")
    require(payload.get("html_url") == RUN_URL, "Unexpected GitHub run URL")
    return CIProof(WORKFLOW_RUN_ID, attempt, SOURCE_COMMIT, RUN_URL)


def validate_ci_jobs(payload: Mapping[str, object]) -> None:
    jobs = object_list(payload.get("jobs"), "CI jobs")
    require(type(payload.get("total_count")) is int and payload.get("total_count") == len(jobs),
            "Incomplete CI jobs response")
    native = [job for job in jobs if job.get("name") == CI_JOB]
    require(len(native) == 1, "Exactly one native iOS test job is required")
    job = native[0]
    require(job.get("status") == "completed" and job.get("conclusion") == "success",
            "Native iOS test job did not pass")
    require(job.get("head_sha", SOURCE_COMMIT) == SOURCE_COMMIT, "Native job ran a different SHA")
    steps = object_list(job.get("steps"), "CI steps")
    for name in REQUIRED_CI_STEPS:
        matches = [step for step in steps if step.get("name") == name]
        require(len(matches) == 1, "Required native CI step is missing or ambiguous: " + name)
        require(matches[0].get("status") == "completed" and matches[0].get("conclusion") == "success",
                "Required native CI step did not pass: " + name)


def github_object(path: str) -> Mapping[str, object]:
    request = urllib.request.Request("https://api.github.com/repos/" + REPOSITORY + path,
        headers={"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
                 "User-Agent": "PrivateRoom-pinned-TestFlight-candidate"})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            require(response.geturl().startswith("https://api.github.com/"), "Unexpected GitHub API redirect")
            raw = response.read(4 * 1024 * 1024 + 1)
        require(len(raw) <= 4 * 1024 * 1024, "GitHub API response exceeds the expected size")
        return mapping(cast(object, json.loads(raw)), "GitHub response")
    except (urllib.error.URLError, UnicodeError, json.JSONDecodeError) as error:
        raise CandidateError("Cannot verify the public GitHub CI proof: " + str(error)) from error


def verify_ci() -> CIProof:
    proof = validate_run_metadata(github_object("/actions/runs/" + str(WORKFLOW_RUN_ID)))
    validate_ci_jobs(github_object("/actions/runs/" + str(WORKFLOW_RUN_ID)
                                  + "/attempts/" + str(proof.run_attempt) + "/jobs?per_page=100"))
    return proof


def credentials_from_inputs(cli_id: Optional[str], cli_issuer: Optional[str], cli_path: Optional[str],
                            environment: Mapping[str, str]) -> Optional[ASCAuth]:
    cli = (cli_id, cli_issuer, cli_path)
    env = tuple(environment.get(name) for name in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH"))
    has_cli, has_env = any(value is not None for value in cli), any(value is not None for value in env)
    require(not (has_cli and has_env), "Supply the complete ASC key group through flags OR environment, never both")
    if not has_cli and not has_env:
        return None
    values = cli if has_cli else env
    require(all(isinstance(value, str) and bool(value.strip()) for value in values),
            "ASC key ID, issuer ID and key path must all be explicitly supplied together")
    key_id, issuer_id, key_path_text = cast(Tuple[str, str, str], values)
    require(re.fullmatch(r"[A-Z0-9]{10}", key_id) is not None, "Invalid ASC key ID")
    try:
        parsed_issuer = uuid.UUID(issuer_id)
    except (ValueError, AttributeError) as error:
        raise CandidateError("Invalid ASC issuer UUID") from error
    require(str(parsed_issuer) == issuer_id.lower(), "ASC issuer ID must use UUID notation")
    key_path = Path(key_path_text).expanduser().absolute()
    require(key_path.is_file() and os.access(key_path, os.R_OK), "The explicitly supplied ASC key file is not readable")
    # Xcode reads this exact user-selected file. Never copy or inspect the key.
    return ASCAuth(key_id, issuer_id, key_path)


def validate_build_settings(payload: object) -> None:
    entries = object_list(payload, "Xcode build settings")
    targets = [entry for entry in entries if entry.get("target") == SCHEME]
    require(len(targets) == 1, "Expected one PrivateChat app target in the Release build settings")
    settings = mapping(targets[0].get("buildSettings"), "PrivateChat build settings")
    expected = {"PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_ID, "DEVELOPMENT_TEAM": TEAM_ID,
                "MARKETING_VERSION": VERSION, "CURRENT_PROJECT_VERSION": BUILD,
                "CODE_SIGN_STYLE": "Automatic", "CONFIGURATION": "Release",
                "PLATFORM_NAME": "iphoneos"}
    for key, value in expected.items():
        require(settings.get(key) == value, "Unexpected " + key + "; expected " + value)
    require(settings.get("CODE_SIGNING_ALLOWED", "YES") == "YES", "Code signing must remain enabled")
    require(settings.get("CODE_SIGNING_REQUIRED", "YES") == "YES", "Release code signing must remain required")


def validate_app_info(info: Mapping[str, object]) -> None:
    expected = {"CFBundleIdentifier": BUNDLE_ID, "CFBundleShortVersionString": VERSION,
                "CFBundleVersion": BUILD, "CFBundlePackageType": "APPL"}
    for key, value in expected.items():
        require(info.get(key) == value, "App identity mismatch: " + key)
    require(info.get("ITSAppUsesNonExemptEncryption") is True,
            "The app must truthfully declare non-exempt encryption")
    require("ITSEncryptionExportComplianceCode" not in info,
            "This reviewed candidate must not acquire an unreviewed encryption compliance code")


def validate_entitlements(info: Mapping[str, object], *, distribution: bool) -> None:
    require(info.get("com.apple.developer.team-identifier") == TEAM_ID, "Unexpected signing team entitlement")
    require(info.get("application-identifier") == TEAM_ID + "." + BUNDLE_ID,
            "Unexpected signed application identifier")
    if distribution:
        require(info.get("get-task-allow") is False, "Distribution IPA must explicitly disallow debugger attachment")
    elif "get-task-allow" in info:
        require(type(info.get("get-task-allow")) is bool, "Invalid archive debugger entitlement")


def export_options(destination: str) -> Dict[str, object]:
    require(destination in {"export", "upload"}, "Unsupported Xcode export destination")
    return {"method": "app-store-connect", "destination": destination, "signingStyle": "automatic",
            "teamID": TEAM_ID, "manageAppVersionAndBuildNumber": False,
            "stripSwiftSymbols": True, "uploadSymbols": True}


def sha256_file(path: Path) -> str:
    require(path.is_file() and not path.is_symlink(), "Expected a regular artifact file: " + str(path))
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha256_tree(root: Path) -> str:
    require(root.is_dir() and not root.is_symlink(), "Expected a real artifact directory: " + str(root))
    resolved = root.resolve()
    digest = hashlib.sha256()
    for path in sorted(root.rglob("*"), key=lambda item: item.relative_to(root).as_posix()):
        relative = path.relative_to(root)
        if relative.parts[0] == ".git":
            continue
        info = path.lstat()
        name = relative.as_posix().encode("utf-8")
        digest.update(len(name).to_bytes(8, "big") + name)
        digest.update(stat.S_IMODE(info.st_mode).to_bytes(4, "big"))
        if stat.S_ISLNK(info.st_mode):
            require(path.resolve().is_relative_to(resolved), "Artifact symlink escapes its directory: " + str(relative))
            target = os.readlink(path).encode("utf-8")
            digest.update(b"L" + len(target).to_bytes(8, "big") + target)
        elif stat.S_ISREG(info.st_mode):
            digest.update(b"F" + bytes.fromhex(sha256_file(path)))
        elif stat.S_ISDIR(info.st_mode):
            digest.update(b"D")
        else:
            raise CandidateError("Unsupported artifact entry: " + str(relative))
    return digest.hexdigest()


def validate_ipa_members(archive: zipfile.ZipFile) -> None:
    seen: set[str] = set()
    total = 0
    for member in archive.infolist():
        name = member.filename
        path = PurePosixPath(name)
        require(bool(name) and not path.is_absolute() and ".." not in path.parts
                and "\\" not in name and "\x00" not in name and not re.match(r"^[A-Za-z]:", name),
                "Unsafe path in exported IPA")
        normalized = path.as_posix().rstrip("/")
        require(normalized not in {"", "."} and normalized not in seen, "Duplicate or empty IPA entry")
        seen.add(normalized)
        mode = member.external_attr >> 16
        require(not stat.S_ISLNK(mode), "Unexpected symlink in the iOS distribution IPA")
        require(not (member.flag_bits & 1), "Encrypted ZIP entries are not valid IPA evidence")
        require(stat.S_IFMT(mode) in {0, stat.S_IFREG, stat.S_IFDIR}, "Special file in IPA")
        total += member.file_size
        require(total <= 8 * 1024 * 1024 * 1024, "IPA uncompressed size exceeds the verification limit")
    require(bool(seen), "Empty IPA archive")


def resume_upload_action(status: str, retry_failed: bool) -> str:
    require(status in UPLOAD_STATES, "Unknown upload state; refusing to infer a safe retry")
    if status == "uploaded":
        return "skip"
    if status == "not_started":
        return "upload"
    if status == "failed" and retry_failed:
        return "upload"
    if status == "failed":
        raise CandidateError("Apple previously rejected this upload. Resolve the recorded cause first; "
                             "--execute --retry-failed-upload is an explicit retry of that rejection")
    raise CandidateError("An earlier upload has an uncertain outcome. No second upload will be attempted. "
                         "Check App Store Connect and the preserved upload log before any manual recovery")


def definite_export_compliance_rejection(output: str) -> bool:
    # Recognize the explicit Transporter validation diagnostic, never digits
    # in a path, command echo or unrelated message. Unknown Apple formats stay
    # uncertain and require review rather than making a resend safe by guess.
    diagnostic = re.compile(
        r'^\s*(?:\d{4}-\d{2}-\d{2}[ T][\d:.+\-]+\s+)?'
        r'(?:\[[A-Za-z0-9._ \-]+\]\s+)?'
        r'ERROR\s+ITMS-90592:\s*["“]?Invalid Export Compliance Code\b',
        re.MULTILINE,
    )
    return diagnostic.search(output) is not None


def atomic_json(path: Path, payload: Mapping[str, object]) -> None:
    require(not path.is_symlink(), "Refusing a symbolic-link state file")
    temporary = path.with_name(path.name + ".tmp-" + uuid.uuid4().hex)
    descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            json.dump(dict(payload), stream, indent=2, sort_keys=True)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if temporary.exists():
            temporary.unlink()


def save_state(root: Path, state: BuildState) -> None:
    state.updated_at = utc_now()
    atomic_json(root / "state.json", cast(Dict[str, object], asdict(state)))


def artifact_record(value: object, context: str) -> Optional[ArtifactRecord]:
    if value is None:
        return None
    entry = mapping(value, context)
    name, digest = entry.get("relative_path"), entry.get("sha256")
    require(isinstance(name, str) and bool(name), context + ": missing path")
    require(isinstance(digest, str) and SHA256_PATTERN.fullmatch(digest) is not None,
            context + ": invalid SHA-256")
    path = PurePosixPath(cast(str, name))
    require(not path.is_absolute() and ".." not in path.parts and path.as_posix() != ".",
            context + ": unsafe stored path")
    return ArtifactRecord(cast(str, name), cast(str, digest))


def load_state(root: Path) -> BuildState:
    path = root / "state.json"
    if not path.exists():
        require(not path.is_symlink(), "Invalid state symlink")
        # A missing success record must never look like a fresh candidate. A
        # new workspace contains only its lock and two empty output folders.
        for existing in root.iterdir():
            if existing.name == "candidate.lock" and existing.is_file() and not existing.is_symlink():
                continue
            if (existing.name in {"logs", "attempts"} and existing.is_dir()
                    and not existing.is_symlink() and not next(existing.iterdir(), None)):
                continue
            raise CandidateError("Build state is missing from a populated workspace; automatic recovery/upload is blocked")
        return BuildState()
    require(path.is_file() and not path.is_symlink(), "State must be a regular file")
    try:
        value = mapping(cast(object, json.loads(path.read_text(encoding="utf-8"))), "Build state")
    except (OSError, ValueError) as error:
        raise CandidateError("Cannot read the preserved build state; refusing a fresh upload") from error
    require(type(value.get("schema")) is int and value.get("schema") == STATE_SCHEMA and value.get("source_commit") == SOURCE_COMMIT
            and value.get("workflow_run_id") == WORKFLOW_RUN_ID, "Saved state belongs to another candidate or schema")
    status = value.get("upload_status")
    require(isinstance(status, str) and status in UPLOAD_STATES, "Invalid saved upload state")
    source_digest = value.get("source_sha256")
    require(source_digest is None or (isinstance(source_digest, str) and SHA256_PATTERN.fullmatch(source_digest) is not None),
            "Invalid saved source digest")
    optional_strings: Dict[str, Optional[str]] = {}
    for key in ("upload_log", "uploaded_at", "last_error"):
        item = value.get(key)
        require(item is None or isinstance(item, str), "Invalid saved " + key)
        optional_strings[key] = cast(Optional[str], item)
    toolchain = value.get("toolchain", "")
    require(isinstance(toolchain, str), "Invalid saved Xcode version")
    attempt = value.get("run_attempt", 0)
    require(type(attempt) is int and cast(int, attempt) >= 0, "Invalid saved CI attempt")
    state = BuildState(run_attempt=cast(int, attempt), toolchain=cast(str, toolchain),
        source_sha256=cast(Optional[str], source_digest), archive=artifact_record(value.get("archive"), "Archive"),
        ipa=artifact_record(value.get("ipa"), "IPA"), upload_status=cast(str, status),
        upload_log=optional_strings["upload_log"], uploaded_at=optional_strings["uploaded_at"],
        last_error=optional_strings["last_error"])
    require(state.ipa is None or state.archive is not None, "Saved IPA has no corresponding archive")
    require(state.archive is None or state.source_sha256 is not None, "Saved archive has no source proof")
    if state.upload_status != "not_started":
        require(state.archive is not None and state.ipa is not None and bool(state.upload_log),
                "Upload state is missing its verified artifacts or log")
    if state.upload_status == "uploaded":
        require(bool(state.uploaded_at), "Successful upload state has no completion time")
    return state


def workspace_path() -> Path:
    return Path.home().resolve() / "Library" / "Application Support" / "PrivateRoom" / "BuildCandidates" / SOURCE_COMMIT


def prepare_workspace(root: Path) -> None:
    home = Path.home().resolve()
    require(root.is_relative_to(home), "The isolated workspace must remain in this user's home")
    current = home
    for part in root.relative_to(home).parts:
        current = current / part
        if current.exists() or current.is_symlink():
            require(current.is_dir() and not current.is_symlink(), "Unsafe workspace component: " + str(current))
            require(current.stat().st_uid == os.getuid(), "Workspace directory is owned by another user")
        else:
            current.mkdir(mode=0o700)
    require(stat.S_IMODE(root.stat().st_mode) & 0o077 == 0, "Candidate workspace must be private (mode 0700)")
    for name in ("logs", "attempts", "DerivedData"):
        directory = root / name
        if directory.exists() or directory.is_symlink():
            require(directory.is_dir() and not directory.is_symlink() and directory.stat().st_uid == os.getuid(),
                    "Unsafe build output directory: " + str(directory))
            require(stat.S_IMODE(directory.stat().st_mode) & 0o077 == 0, "Build output directory must remain private")
        elif name != "DerivedData":
            directory.mkdir(mode=0o700)


@contextmanager
def workspace_lock(root: Path) -> Iterator[None]:
    import fcntl
    lock_path = root / "candidate.lock"
    descriptor = os.open(lock_path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise CandidateError("Another candidate operation holds the workspace lock") from error
        yield
    finally:
        os.close(descriptor)


def stored_path(root: Path, relative: str) -> Path:
    path = PurePosixPath(relative)
    require(not path.is_absolute() and ".." not in path.parts, "Unsafe saved artifact path")
    result = root.joinpath(*path.parts)
    require(result.resolve().is_relative_to(root.resolve()) and not result.is_symlink(),
            "Saved artifact path escapes the isolated workspace")
    return result


def verify_preserved_artifacts(root: Path, state: BuildState) -> None:
    source = root / "source"
    if state.source_sha256 is not None:
        require(sha256_source_tree(source) == state.source_sha256, "Source content changed after the recorded preflight")
    if state.archive is not None:
        path = stored_path(root, state.archive.relative_path)
        require(sha256_tree(path) == state.archive.sha256, "Preserved archive changed; resume/upload blocked")
    if state.ipa is not None:
        path = stored_path(root, state.ipa.relative_path)
        require(sha256_file(path) == state.ipa.sha256, "Preserved distribution IPA changed; resume/upload blocked")


def capture_command(command: Sequence[str], *, cwd: Optional[Path] = None,
                    environment: Optional[Mapping[str, str]] = None, timeout: int = 120) -> str:
    try:
        result = subprocess.run(list(command), cwd=cwd, env=None if environment is None else dict(environment),
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=timeout, check=False)
    except (OSError, subprocess.SubprocessError) as error:
        raise CandidateError("Cannot run " + Path(command[0]).name + ": " + str(error)) from error
    require(result.returncode == 0, Path(command[0]).name + " failed:\n" + result.stderr[-12000:] + result.stdout[-12000:])
    return result.stdout


def log_tail(path: Path) -> str:
    with path.open("rb") as stream:
        stream.seek(0, os.SEEK_END)
        stream.seek(max(0, stream.tell() - 2 * 1024 * 1024))
        return stream.read().decode("utf-8", errors="replace")


def public_command(command: Sequence[str]) -> List[str]:
    result = list(command)
    for index, value in enumerate(command[:-1]):
        if value in {"-authenticationKeyPath", "-authenticationKeyID", "-authenticationKeyIssuerID"}:
            result[index + 1] = "[explicit ASC credential]"
    return result


def logged_command(command: Sequence[str], log: Path, *, cwd: Optional[Path] = None,
                   environment: Optional[Mapping[str, str]] = None, timeout: int = 3600) -> str:
    print("\nRunning: " + " ".join(public_command(command)), flush=True)
    print("Live log: " + str(log), flush=True)
    process: Optional[subprocess.Popen[bytes]] = None
    with log.open("xb") as stream:
        os.chmod(log, 0o600)
        stream.write((utc_now() + "\n" + json.dumps(public_command(command)) + "\n").encode("utf-8"))
        stream.flush()
        try:
            process = subprocess.Popen(list(command), cwd=cwd, env=None if environment is None else dict(environment),
                                       stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
            start = time.monotonic()
            progress = start
            while process.poll() is None:
                now = time.monotonic()
                if now - start > timeout:
                    raise TimeoutError("Command exceeded " + str(timeout) + " seconds")
                if now - progress >= 30:
                    print("Still running (" + str(int(now - start)) + "s); log: " + str(log), flush=True)
                    progress = now
                time.sleep(0.25)
        except BaseException as error:
            if process is not None and process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()
            stream.flush()
            os.fsync(stream.fileno())
            if isinstance(error, (KeyboardInterrupt, SystemExit)):
                raise
            raise CommandFailure("Command could not complete; preserved log: " + str(log), log=log,
                                 output=log_tail(log), started=process is not None) from error
        stream.flush()
        os.fsync(stream.fileno())
    output = log_tail(log)
    require(process is not None, "Missing subprocess result")
    if process.returncode != 0:
        raise CommandFailure("Command failed (exit " + str(process.returncode) + "); log: " + str(log), log=log, output=output)
    return output


def new_log(root: Path, label: str) -> Path:
    return root / "logs" / (datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ") + "-" + uuid.uuid4().hex[:8] + "-" + label + ".log")


def git_environment() -> Dict[str, str]:
    environment = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    environment.update({"GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull})
    return environment


def git_arguments(*arguments: str) -> List[str]:
    return ["/usr/bin/git", "-c", "core.hooksPath=/dev/null", "-c", "credential.helper=",
            "-c", "submodule.recurse=false", "-c", "fetch.fsckObjects=true", *arguments]


def normalize_generated_xcode_directories(source: Path) -> Tuple[str, ...]:
    """Remove only the three observed empty SwiftPM directories, never files.

    Xcode 27 creates this hierarchy during -showBuildSettings. Git reports the
    ignored directory even when it contains no files. The caller verifies the
    checkout identity before invoking this normalization in production.
    Directory descriptors keep all operations anchored; no link is followed.
    """
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    removed: List[str] = []
    with ExitStack() as descriptors:
        try:
            source_descriptor = os.open(source, flags)
        except OSError as error:
            raise CandidateError("Unsafe isolated source directory: " + str(source)) from error
        descriptors.callback(os.close, source_descriptor)

        def open_directory(parent: int, name: str, relative: str) -> Optional[int]:
            try:
                descriptor = os.open(name, flags, dir_fd=parent)
            except FileNotFoundError:
                return None
            except OSError as error:
                raise CandidateError("Unsafe Xcode workspace directory: " + relative) from error
            descriptors.callback(os.close, descriptor)
            return descriptor

        project_descriptor = open_directory(source_descriptor, PROJECT, PROJECT)
        if project_descriptor is None:
            return ()
        workspace_relative = PROJECT + "/project.xcworkspace"
        workspace_descriptor = open_directory(project_descriptor, "project.xcworkspace", workspace_relative)
        if workspace_descriptor is None:
            return ()

        parent = workspace_descriptor
        relative = workspace_relative
        candidates: List[Tuple[int, str, str]] = []
        for name, allowed_children in (("xcshareddata", {"swiftpm"}),
                                       ("swiftpm", {"configuration"}),
                                       ("configuration", set())):
            relative += "/" + name
            descriptor = open_directory(parent, name, relative)
            if descriptor is None:
                break
            children = set(os.listdir(descriptor))
            unexpected = sorted(children - allowed_children)
            require(not unexpected, "Unexpected Xcode workspace content; no files will be removed: "
                    + ", ".join(relative + "/" + child for child in unexpected[:8]))
            candidates.append((parent, name, relative))
            parent = descriptor

        # Inspect the complete permitted hierarchy before removing anything.
        # rmdir also refuses a file appearing between inspection and removal.
        for parent, name, relative in reversed(candidates):
            try:
                os.rmdir(name, dir_fd=parent)
            except OSError as error:
                raise CandidateError("Xcode workspace directory is no longer empty or accessible: " + relative) from error
            removed.append(relative)
    return tuple(removed)


def verify_source_checkout(source: Path, context: str = "Isolated source checkout is not pristine") -> None:
    environment = git_environment()
    require(source.is_dir() and not source.is_symlink() and (source / ".git").is_dir()
            and not (source / ".git").is_symlink(), "Unsafe isolated Git checkout")
    require(capture_command(git_arguments("remote", "get-url", "origin"), cwd=source, environment=environment).strip() == GIT_URL,
            "Isolated checkout has an unexpected origin")
    require(capture_command(git_arguments("rev-parse", "HEAD"), cwd=source, environment=environment).strip() == SOURCE_COMMIT,
            "Isolated checkout HEAD is not the pinned candidate")
    removed = normalize_generated_xcode_directories(source)
    status = capture_command(git_arguments("status", "--porcelain=v1", "--untracked-files=all", "--ignored=matching"),
                             cwd=source, environment=environment)
    require(not status.strip(), context + "; no source files will be overwritten:\n" + status[:8000])
    require(not (source / ".gitmodules").exists(), "Unreviewed submodule checkout is not supported")
    if removed:
        print("Removed " + str(len(removed)) + " generated empty Xcode workspace directories.", flush=True)


def sha256_source_tree(source: Path) -> str:
    generated = source / PROJECT / "project.xcworkspace" / "xcshareddata"
    if generated.exists() or generated.is_symlink():
        # Verify the Git identity before any cleanup during resume. Preserve the
        # original full-tree digest format and every archive/IPA/state guard.
        verify_source_checkout(source)
    return sha256_tree(source)


def ensure_source(root: Path) -> Path:
    source = root / "source"
    environment = git_environment()
    if not source.exists():
        temporary = root / ("source-fetch-" + uuid.uuid4().hex)
        temporary.mkdir(mode=0o700)
        capture_command(git_arguments("init", "--quiet", str(temporary)), environment=environment)
        capture_command(git_arguments("remote", "add", "origin", GIT_URL), cwd=temporary, environment=environment)
        logged_command(git_arguments("fetch", "--no-tags", "--depth=1", "origin", SOURCE_COMMIT),
                       new_log(root, "fetch"), cwd=temporary, environment=environment, timeout=600)
        capture_command(git_arguments("checkout", "--quiet", "--detach", SOURCE_COMMIT), cwd=temporary, environment=environment)
        temporary.rename(source)
    verify_source_checkout(source)
    return source


def xcode_environment(environment: Optional[Mapping[str, str]] = None) -> Dict[str, str]:
    # Apple's openrsync starts a peer by name even for local copies. An inherited
    # Homebrew rsync can reject Apple's --extended-attributes during IPA creation.
    # https://github.com/apple-oss-distributions/rsync/blob/main/openrsync/fargs.c
    # Limit only Xcode's child-process PATH; retain the selected Xcode, account,
    # home directory and explicitly supplied authentication environment.
    result = dict(os.environ if environment is None else environment)
    result["PATH"] = SYSTEM_TOOL_PATH
    return result


def check_native_tools() -> str:
    require(sys.platform == "darwin", "Archiving and signing require macOS with full Xcode; guard tests can run on Linux")
    require(sys.version_info >= (3, 9), "Python 3.9 or later is required")
    selected = capture_command(["/usr/bin/xcode-select", "-p"], environment=xcode_environment()).strip()
    require("CommandLineTools" not in selected, "Select a full Xcode installation in Xcode Settings before running")
    version = capture_command(["/usr/bin/xcodebuild", "-version"], environment=xcode_environment()).strip()
    match = re.match(r"Xcode (\d+)(?:\.|\s)", version)
    require(match is not None and int(match.group(1)) >= 16, "Xcode 16 or newer is required for this export workflow")
    for executable in ("/usr/bin/git", "/usr/bin/codesign", "/usr/bin/security", "/usr/bin/ditto", "/usr/bin/rsync"):
        require(Path(executable).is_file() and os.access(executable, os.X_OK), "Required macOS tool is unavailable: " + executable)
    return version


def xcode_signing_arguments(auth: Optional[ASCAuth]) -> List[str]:
    return ["-allowProvisioningUpdates"] + ([] if auth is None else auth.xcode_arguments())


def source_preflight(root: Path, source: Path) -> None:
    for script, arguments in (("crypto-artifacts.py", ["verify"]),
                              ("check-security-release-gate.py", ["--staging-upload-only"])):
        logged_command([sys.executable, str(source / "scripts" / script), *arguments], new_log(root, script), cwd=source, timeout=300)
    raw = capture_command(["/usr/bin/xcodebuild", "-project", str(source / PROJECT), "-scheme", SCHEME,
                           "-configuration", "Release", "-destination", "generic/platform=iOS",
                           "-derivedDataPath", str(root / "DerivedData"), "-showBuildSettings", "-json"],
                          cwd=source, environment=xcode_environment())
    try:
        validate_build_settings(cast(object, json.loads(raw)))
    except json.JSONDecodeError as error:
        raise CandidateError("Xcode did not return valid build settings JSON") from error
    settings_path = root / "release-build-settings.json"
    atomic_json(settings_path, {"source_commit": SOURCE_COMMIT, "settings": cast(object, json.loads(raw))})
    source_info = read_plist(source / "Config" / "Info.plist")
    require(source_info.get("ITSAppUsesNonExemptEncryption") is True
            and "ITSEncryptionExportComplianceCode" not in source_info, "Encryption declaration changed in source")


def read_plist(path: Path) -> Mapping[str, object]:
    require(path.is_file() and not path.is_symlink(), "Missing/unsafe plist: " + str(path))
    try:
        return mapping(cast(object, plistlib.loads(path.read_bytes())), str(path))
    except (ValueError, plistlib.InvalidFileException, OSError) as error:
        raise CandidateError("Cannot parse plist: " + str(path)) from error


def app_in(directory: Path) -> Path:
    apps = [path for path in directory.glob("*.app") if path.is_dir() and not path.is_symlink()]
    require(len(apps) == 1, "Expected exactly one app bundle in " + str(directory))
    return apps[0]


def signed_entitlements(app: Path) -> Mapping[str, object]:
    output = capture_command(["/usr/bin/codesign", "-d", "--entitlements", ":-", str(app)])
    try:
        return mapping(cast(object, plistlib.loads(output.encode("utf-8"))), "Signed entitlements")
    except (ValueError, plistlib.InvalidFileException) as error:
        raise CandidateError("Cannot read the signed app entitlements") from error


def code_signing_requirement(*, distribution: bool) -> str:
    requirement = 'anchor apple generic and certificate leaf[subject.OU] = "' + TEAM_ID + '"'
    if distribution:
        # Apple's WWDR CPS identifies .1.4 as iPhone Software Submission
        # Signing (Apple Distribution); .1.2 is Apple Development. Team and
        # non-debug entitlements alone do not prove a distribution identity.
        # https://images.apple.com/certificateauthority/pdf/Apple_WWDR_CPS_v3.0.pdf
        requirement += ' and certificate leaf[field.1.2.840.113635.100.6.1.4] exists'
    return requirement


def codesign_verification_arguments(app: Path, requirement: str) -> List[str]:
    require(bool(requirement.strip()) and not requirement.lstrip().startswith("=") and "\0" not in requirement,
            "Expected nonempty code-signing requirement text without an inline prefix")
    # -R accepts a filename unless its value starts with '='. With argv lists,
    # the prefix must be part of the value, not shell-style option punctuation.
    # https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements
    return ["/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2",
            "-R", "=" + requirement.strip(), str(app)]


def signature_failure_diagnostic(output: str, root: Path, app: Path) -> str:
    lines = output.splitlines()
    if lines and re.fullmatch(r"\d{4}-\d{2}-\d{2}T[0-9:.+\-]+Z?", lines[0].strip()):
        lines.pop(0)
    if lines:
        try:
            header = json.loads(lines[0])
            if isinstance(header, list) and all(isinstance(item, str) for item in header):
                lines.pop(0)
        except (ValueError, TypeError):
            pass
    text = "\n".join(lines)
    text = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", text)
    text = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]", "", text)
    for path, replacement in ((app, "<APP>"), (root, "<WORKSPACE>"), (Path.home(), "<HOME>")):
        text = text.replace(str(path), replacement)
    diagnostic = "\n".join(line for line in text.splitlines() if line.strip())
    diagnostic = "\n".join(diagnostic.splitlines()[-12:])[-4096:].strip()
    return diagnostic or "codesign returned no additional diagnostic; inspect the preserved log."


def verify_signed_app(root: Path, app: Path, *, distribution: bool) -> None:
    validate_app_info(read_plist(app / "Info.plist"))
    arguments = codesign_verification_arguments(app, code_signing_requirement(distribution=distribution))
    try:
        logged_command(arguments,
                       new_log(root, "verify-distribution-signature" if distribution else "verify-archive-signature"), timeout=180)
    except CommandFailure as error:
        diagnostic = signature_failure_diagnostic(error.output, root, app)
        raise CommandFailure(str(error) + "\nSignature verification diagnostic:\n" + diagnostic,
                             log=error.log, output=error.output, started=error.started) from error
    validate_entitlements(signed_entitlements(app), distribution=distribution)
    if distribution:
        profile = app / "embedded.mobileprovision"
        require(profile.is_file() and not profile.is_symlink(), "The distribution app has no provisioning profile")
        decoded = capture_command(["/usr/bin/security", "cms", "-D", "-i", str(profile)])
        try:
            provision = mapping(cast(object, plistlib.loads(decoded.encode("utf-8"))), "Distribution profile")
        except (ValueError, plistlib.InvalidFileException) as error:
            raise CandidateError("Cannot parse the embedded provisioning profile") from error
        require(provision.get("TeamIdentifier") == [TEAM_ID], "Distribution profile team mismatch")
        require("ProvisionedDevices" not in provision and provision.get("ProvisionsAllDevices") is not True,
                "IPA contains a development/ad-hoc/enterprise profile instead of an App Store profile")
        validate_entitlements(mapping(provision.get("Entitlements"), "Profile entitlements"), distribution=True)
        expiration = provision.get("ExpirationDate")
        require(isinstance(expiration, datetime), "Distribution profile has no expiration date")
        require(cast(datetime, expiration).replace(tzinfo=timezone.utc) > datetime.now(timezone.utc),
                "Distribution provisioning profile is expired")


def create_attempt(root: Path, label: str) -> Path:
    path = root / "attempts" / (datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ") + "-" + label + "-" + uuid.uuid4().hex[:8])
    path.mkdir(mode=0o700)
    return path


def verify_archive(root: Path, archive: Path) -> None:
    info = read_plist(archive / "Info.plist")
    properties = mapping(info.get("ApplicationProperties"), "Archive ApplicationProperties")
    require(properties.get("CFBundleIdentifier") == BUNDLE_ID
            and properties.get("CFBundleShortVersionString") == VERSION
            and properties.get("CFBundleVersion") == BUILD, "Archive metadata differs from the candidate identity")
    require(properties.get("Team") == TEAM_ID, "Archive metadata has an unexpected signing team")
    # Automatic signing may archive with an Apple Development identity; Xcode
    # re-signs for distribution during export. The exported IPA must be non-debuggable.
    verify_signed_app(root, app_in(archive / "Products" / "Applications"), distribution=False)


def verify_ipa(root: Path, ipa: Path) -> None:
    extraction = create_attempt(root, "ipa-verification")
    try:
        with zipfile.ZipFile(ipa) as archive:
            validate_ipa_members(archive)
    except (OSError, zipfile.BadZipFile) as error:
        raise CandidateError("Cannot inspect the exported IPA") from error
    logged_command(["/usr/bin/ditto", "-x", "-k", str(ipa), str(extraction)], new_log(root, "extract-ipa"), timeout=180)
    verify_signed_app(root, app_in(extraction / "Payload"), distribution=True)


def write_export_options(directory: Path, destination: str) -> Path:
    path = directory / ("ExportOptions-" + destination + ".plist")
    with path.open("xb") as stream:
        stream.write(plistlib.dumps(export_options(destination), sort_keys=True))
    os.chmod(path, 0o600)
    return path


def xcode_failure_diagnostic(output: str, root: Path, auth: Optional[ASCAuth]) -> str:
    text = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", output)
    text = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]", "", text)
    lines = text.splitlines()
    selected: List[str] = []
    remaining = 0
    for line in lines:
        stripped = line.strip()
        if stripped.startswith(("[", "{", "}", "Running:", "Live log:")):
            remaining = 0
            continue
        if re.search(r"(?:^|:\s)(?:fatal\s+)?error:\s|\bError Domain=(?:IDE\w+|NS(?:Cocoa|POSIX)ErrorDomain)\b",
                     line, flags=re.IGNORECASE):
            selected.append(line)
            remaining = 3
        elif remaining and stripped:
            selected.append(line)
            remaining -= 1
    if not selected:
        return "Xcode returned no selected error diagnostic; inspect the preserved log."
    text = "\n".join(selected)
    replacements: List[Tuple[str, str]] = []
    if auth is not None:
        replacements.extend(((str(auth.key_path), "<ASC_KEY_PATH>"),
                             (auth.issuer_id, "<ASC_ISSUER>"), (auth.key_id, "<ASC_KEY_ID>")))
    replacements.extend(((str(root), "<WORKSPACE>"), (str(Path.home()), "<HOME>")))
    for value, replacement in replacements:
        text = text.replace(value, replacement)
    text = re.sub(r"(?i)\b[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}\b", "<EMAIL>", text)
    text = re.sub(r"(?i)\bBearer\s+[^\s,;\"']+", "Bearer <REDACTED>", text)
    text = re.sub(r"(?i)(\b(?:password|passwd|token|access[_-]?token|refresh[_-]?token|"
                  r"secret|authorization|cookie)\b\s*[=:]\s*)(?:\"[^\"]*\"|'[^']*'|[^\s,;}]+)",
                  r"\1<REDACTED>", text)
    text = re.sub(r"(?i)https?://[^\s<>\"']+", "<URL>", text)
    return "\n".join(text.splitlines()[-12:])[-4096:].strip()


def run_xcode_command(arguments: Sequence[str], log: Path, *, root: Path, auth: Optional[ASCAuth],
                      cwd: Path, timeout: int) -> str:
    try:
        return logged_command(arguments, log, cwd=cwd, environment=xcode_environment(), timeout=timeout)
    except CommandFailure as error:
        diagnostic = xcode_failure_diagnostic(error.output, root, auth)
        raise CommandFailure(str(error) + "\nXcode diagnostic:\n" + diagnostic,
                             log=error.log, output=error.output, started=error.started) from error


def build_artifacts(root: Path, source: Path, state: BuildState, auth: Optional[ASCAuth]) -> None:
    verify_preserved_artifacts(root, state)
    if state.archive is None:
        attempt = create_attempt(root, "archive")
        archive = attempt / "PrivateRoom-1.5.3-20.xcarchive"
        run_xcode_command(["/usr/bin/xcodebuild", "-project", str(source / PROJECT), "-scheme", SCHEME,
                        "-configuration", "Release", "-destination", "generic/platform=iOS",
                        "-derivedDataPath", str(root / "DerivedData"), "-archivePath", str(archive),
                        *xcode_signing_arguments(auth), "archive"], new_log(root, "archive"),
                          root=root, auth=auth, cwd=source, timeout=5400)
        verify_archive(root, archive)
        require(sha256_source_tree(source) == state.source_sha256, "Build changed the pinned source checkout")
        state.archive = ArtifactRecord(archive.relative_to(root).as_posix(), sha256_tree(archive))
        save_state(root, state)
    archive = stored_path(root, cast(ArtifactRecord, state.archive).relative_path)
    verify_archive(root, archive)
    if state.ipa is None:
        attempt = create_attempt(root, "export")
        options = write_export_options(attempt, "export")
        export_directory = attempt / "Distribution"
        run_xcode_command(["/usr/bin/xcodebuild", "-exportArchive", "-archivePath", str(archive),
                        "-exportPath", str(export_directory), "-exportOptionsPlist", str(options),
                        *xcode_signing_arguments(auth)], new_log(root, "export"),
                          root=root, auth=auth, cwd=source, timeout=2700)
        ipas = [path for path in export_directory.glob("*.ipa") if path.is_file() and not path.is_symlink()]
        require(len(ipas) == 1, "Xcode must export exactly one distribution IPA")
        verify_ipa(root, ipas[0])
        state.ipa = ArtifactRecord(ipas[0].relative_to(root).as_posix(), sha256_file(ipas[0]))
        verify_preserved_artifacts(root, state)
        save_state(root, state)
    else:
        verify_ipa(root, stored_path(root, state.ipa.relative_path))
    verify_preserved_artifacts(root, state)


def upload_archive(root: Path, source: Path, state: BuildState, auth: Optional[ASCAuth], retry_failed: bool) -> None:
    if resume_upload_action(state.upload_status, retry_failed) == "skip":
        print("Xcode upload was already confirmed at " + cast(str, state.uploaded_at) + "; no second upload.")
        return
    require(state.archive is not None and state.ipa is not None, "Upload requires both verified artifacts")
    verify_preserved_artifacts(root, state)
    proof = verify_ci()
    require(proof.run_attempt == state.run_attempt, "CI was rerun during this operation; re-run preflight before upload")
    attempt = create_attempt(root, "upload")
    options = write_export_options(attempt, "upload")
    log = new_log(root, "upload")
    archive = stored_path(root, cast(ArtifactRecord, state.archive).relative_path)
    state.upload_status = "uploading"
    state.upload_log = log.relative_to(root).as_posix()
    state.last_error = None
    save_state(root, state)
    try:
        output = logged_command(["/usr/bin/xcodebuild", "-exportArchive", "-archivePath", str(archive),
                                 "-exportPath", str(attempt / "UploadOutput"), "-exportOptionsPlist", str(options),
                                 *xcode_signing_arguments(auth)], log, cwd=source,
                                environment=xcode_environment(), timeout=3600)
        require(not definite_export_compliance_rejection(output), "Apple reported a rejection despite a successful command exit; review required")
    except BaseException as error:
        rejected = isinstance(error, CommandFailure) and (not error.started or definite_export_compliance_rejection(error.output))
        state.upload_status = "failed" if rejected else "uncertain"
        state.last_error = ("Apple export compliance rejection 90592; truthful declarations are unchanged. "
                            if isinstance(error, CommandFailure) and definite_export_compliance_rejection(error.output) else "") + str(error)
        save_state(root, state)
        raise
    # Persist success before any further check: even a post-upload disk error
    # must never cause the next invocation to resend an accepted build.
    state.upload_status = "uploaded"
    state.uploaded_at = utc_now()
    save_state(root, state)
    verify_preserved_artifacts(root, state)
    print("\nXcode confirmed the upload of the reviewed archive. Apple processing and tester availability are not yet verified.")
    print("The upload re-exports that archive; identical bytes to the separately verified local IPA are not claimed.")


def parse_arguments(arguments: Optional[Sequence[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument("--archive-only", action="store_true", help="Build and verify signed archive + IPA; never upload")
    actions.add_argument("--execute", action="store_true", help="Build, verify and upload this exact reviewed candidate once")
    parser.add_argument("--retry-failed-upload", action="store_true",
                        help="With --execute only: retry a recorded, definite rejection after resolving its cause; never an uncertain upload")
    parser.add_argument("--asc-key-id", help="Explicit ASC API key ID; all three --asc-* flags are required together")
    parser.add_argument("--asc-issuer-id", help="Explicit ASC API issuer UUID")
    parser.add_argument("--asc-key-path", help="Explicit existing API private-key file; Xcode reads it in place")
    parsed = parser.parse_args(arguments)
    if parsed.retry_failed_upload and not parsed.execute:
        parser.error("--retry-failed-upload requires --execute")
    return parsed


def main(arguments: Optional[Sequence[str]] = None) -> int:
    args = parse_arguments(arguments)
    try:
        auth = credentials_from_inputs(args.asc_key_id, args.asc_issuer_id, args.asc_key_path, os.environ)
        toolchain = check_native_tools()
        proof = verify_ci()
        root = workspace_path()
        print("PrivateRoom " + VERSION + " (" + BUILD + ") — " + SOURCE_COMMIT)
        print("Verified native CI: " + proof.url + " (attempt " + str(proof.run_attempt) + ")")
        print(toolchain)
        print("Isolated workspace: " + str(root))
        print("Signing: " + ("explicit ASC API key" if auth is not None else "existing Xcode account") + "; team " + TEAM_ID)
        print("Xcode subprocess PATH: " + SYSTEM_TOOL_PATH)
        if not args.archive_only and not args.execute:
            print("Read-only preflight complete. No checkout, archive or upload was created.")
            print("Use --archive-only to prepare verified artifacts, or --execute for the authorized Apple upload attempt.")
            return 0
        os.umask(0o077)
        prepare_workspace(root)
        with workspace_lock(root):
            state = load_state(root)
            save_state(root, state)
            if state.archive is not None:
                require(state.toolchain == toolchain, "Resume must use the Xcode version recorded with the archive")
            verify_preserved_artifacts(root, state)
            if state.upload_status == "uploaded":
                print("Upload already confirmed at " + cast(str, state.uploaded_at) + "; no second upload.")
                print("Check Apple processing and TestFlight availability separately. Evidence: " + str(root / "state.json"))
                return 0
            if args.execute:
                resume_upload_action(state.upload_status, args.retry_failed_upload)
            source = ensure_source(root)
            source_preflight(root, source)
            verify_source_checkout(source, "Preflight changed the isolated source")
            source_hash = sha256_source_tree(source)
            require(state.source_sha256 is None or state.source_sha256 == source_hash, "Pinned source changed since the saved state")
            state.source_sha256, state.run_attempt, state.toolchain = source_hash, proof.run_attempt, toolchain
            save_state(root, state)
            atomic_json(root / "ci-proof.json", cast(Dict[str, object], asdict(proof)))
            build_artifacts(root, source, state, auth)
            print("\nVerified archive: " + str(stored_path(root, cast(ArtifactRecord, state.archive).relative_path)))
            print("Verified IPA: " + str(stored_path(root, cast(ArtifactRecord, state.ipa).relative_path)))
            print("IPA SHA-256: " + cast(ArtifactRecord, state.ipa).sha256)
            if args.execute:
                upload_archive(root, source, state, auth, args.retry_failed_upload)
            else:
                print("Archive-only operation finished. Nothing was uploaded or released to testers.")
            print("Preserved evidence and logs: " + str(root))
        return 0
    except KeyboardInterrupt:
        print("\nInterrupted. Artifacts and state are preserved. An uncertain upload will not be retried automatically.", file=sys.stderr)
        return 130
    except (CandidateError, OSError, ValueError) as error:
        print("ERROR: " + str(error), file=sys.stderr)
        print("No version, encryption declaration or tester permission was changed. Existing evidence is preserved.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
