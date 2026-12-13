#!/bin/bash
# Standalone launcher for the owner-authorized, immutable Build 20 upload.
# Includes the native preflight repair for Xcode's empty SwiftPM directories.
set -euo pipefail
umask 077

SCRIPT_DIRECTORY="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)"
CANDIDATE_LOCAL_HELPER="${SCRIPT_DIRECTORY}/build-testflight-candidate.py"
CANDIDATE_HELPER_URL='https://raw.githubusercontent.com/bigbadboy1010/SecureChat/2071c99e65e9ec425a39e20e7c267197f9bd9b9f/scripts/build-testflight-candidate.py'
CANDIDATE_HELPER_SHA256='5598760e7e34bdc26198110e524792aa535e06a6be585a7c0ad14ba7f40002e3'
CANDIDATE_TEMP_DIRECTORY=''
CANDIDATE_PYTHON=''

cleanup_candidate_helper() {
    if [[ -n "${CANDIDATE_TEMP_DIRECTORY}" ]]; then
        /bin/rm -rf -- "${CANDIDATE_TEMP_DIRECTORY}"
    fi
}

trap cleanup_candidate_helper EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

for CANDIDATE_PYTHON_OPTION in /usr/bin/python3 "$(command -v python3 || true)"; do
    if [[ -n "${CANDIDATE_PYTHON_OPTION}" && -x "${CANDIDATE_PYTHON_OPTION}" ]] \
        && "${CANDIDATE_PYTHON_OPTION}" -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' >/dev/null 2>&1; then
        CANDIDATE_PYTHON="${CANDIDATE_PYTHON_OPTION}"
        break
    fi
done

if [[ -z "${CANDIDATE_PYTHON}" ]]; then
    printf '%s\n' 'Python 3.9 or newer is required. Install or select full Xcode on the Mac first.' >&2
    exit 1
fi

CANDIDATE_TEMP_DIRECTORY="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/PrivateRoom-Build20.XXXXXXXX")"
CANDIDATE_HELPER="${CANDIDATE_TEMP_DIRECTORY}/build-testflight-candidate.py"

if [[ -e "${CANDIDATE_LOCAL_HELPER}" || -L "${CANDIDATE_LOCAL_HELPER}" ]]; then
    if [[ ! -f "${CANDIDATE_LOCAL_HELPER}" || -L "${CANDIDATE_LOCAL_HELPER}" ]]; then
        printf '%s\n' 'The adjacent candidate helper must be a regular file, not a symbolic link.' >&2
        exit 1
    fi
    /bin/cp -- "${CANDIDATE_LOCAL_HELPER}" "${CANDIDATE_HELPER}"
else
    if [[ ! -x /usr/bin/curl ]]; then
        printf '%s\n' 'The macOS curl executable is required to download the pinned helper.' >&2
        exit 1
    fi
    printf '%s\n' 'Downloading the pinned PrivateRoom helper over HTTPS…'
    /usr/bin/curl -q --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' --tlsv1.2 \
        --connect-timeout 15 --max-time 60 --retry 1 --max-filesize 1048576 \
        --output "${CANDIDATE_HELPER}" "${CANDIDATE_HELPER_URL}"
fi

"${CANDIDATE_PYTHON}" -I - "${CANDIDATE_HELPER}" "${CANDIDATE_HELPER_SHA256}" <<'PYTHON'
import hashlib
from pathlib import Path
import sys

helper = Path(sys.argv[1])
expected = sys.argv[2]
digest = hashlib.sha256()
with helper.open("rb") as stream:
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
if digest.hexdigest() != expected:
    raise SystemExit("Helper SHA-256 mismatch. No candidate code was executed; obtain the reviewed launcher/helper pair.")
print("Pinned helper SHA-256 verified: " + expected)
PYTHON

# Do not exec: the shell's EXIT trap removes the private temporary directory
# after success, failure, --help or an interrupted child process.
"${CANDIDATE_PYTHON}" -I "${CANDIDATE_HELPER}" --execute "$@"
