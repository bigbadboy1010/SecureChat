#!/usr/bin/env bash
# Generate the current iOS dependency inventory from the locked Cargo graph.
# Usage: scripts/sbom-generate.sh [--only=ios] [--out=build/sbom]
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$REPO_ROOT/build/sbom"
for argument in "$@"; do
  case "$argument" in
    --only=ios) ;;
    --out=*) OUT_DIR="${argument#*=}" ;;
    --help|-h)
      echo 'Usage: scripts/sbom-generate.sh [--only=ios] [--out=build/sbom]'
      exit 0 ;;
    --only=relay)
      echo 'The relay source is maintained separately. Run its own locked dependency audit there.' >&2
      exit 2 ;;
    *) echo "Unknown argument: $argument" >&2; exit 2 ;;
  esac
done
exec python3 "$SCRIPT_DIR/generate-client-sbom.py" --output "$OUT_DIR/privateroom-ios.cdx.json"
