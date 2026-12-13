#!/bin/bash
# Repository launcher for the owner-authorized, immutable Build 20 upload.
set -euo pipefail

SCRIPT_DIRECTORY="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)"
CANDIDATE_HELPER="${SCRIPT_DIRECTORY}/build-testflight-candidate.py"

if [[ ! -f "${CANDIDATE_HELPER}" ]]; then
    printf '%s\n' 'The verified Python helper must be next to this launcher.' >&2
    printf '%s\n' 'Use both files from the reviewed repository scripts directory.' >&2
    exit 1
fi

if [[ -x /usr/bin/python3 ]]; then
    CANDIDATE_PYTHON=/usr/bin/python3
elif command -v python3 >/dev/null 2>&1; then
    CANDIDATE_PYTHON="$(command -v python3)"
else
    printf '%s\n' 'Python 3.9 or newer is required. Install or select full Xcode first.' >&2
    exit 1
fi

exec "${CANDIDATE_PYTHON}" "${CANDIDATE_HELPER}" --execute "$@"
