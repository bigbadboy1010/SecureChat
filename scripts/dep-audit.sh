#!/usr/bin/env bash
# Audit the current iOS Rust dependency lock. Errors are never converted to success.
# Requires cargo-audit 0.23.0; install with cargo +1.90.0 install cargo-audit --version 0.23.0 --locked.
# Usage: scripts/dep-audit.sh [--only=ios] [--out=build/audit.json]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_FILE="$REPO_ROOT/build/audit.json"
for argument in "$@"; do
  case "$argument" in
    --only=ios) ;;
    --out=*) OUT_FILE="${argument#*=}" ;;
    --help|-h)
      echo 'Usage: scripts/dep-audit.sh [--only=ios] [--out=build/audit.json]'
      echo 'All reported vulnerabilities fail the audit; no severity filter is applied.'
      exit 0 ;;
    --only=relay)
      echo 'The relay source is maintained separately. Run its own locked dependency audit there.' >&2
      exit 2 ;;
    *) echo "Unknown argument: $argument" >&2; exit 2 ;;
  esac
done
mkdir -p "$(dirname "$OUT_FILE")"
exec cargo +1.90.0 audit --file "$REPO_ROOT/Crypto/PrivateRoomOlm/Cargo.lock" --json > "$OUT_FILE"
