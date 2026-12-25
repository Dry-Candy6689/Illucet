#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPOSITORY="${ILLUCET_RUNTIME_REPOSITORY:-${GITHUB_REPOSITORY:-Dry-Candy6689/Illucet}}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/illucet-runtimes.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
read_runtime_value() {
    python3 - "$ROOT/Config/RuntimeRelease.json" "$1" <<'PY'
import json, sys
print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))
PY
}
if [[ -n "${ILLUCET_RUNTIME_ARCHIVE:-}" ]]; then
    python3 "$ROOT/Scripts/restore-runtime-dependencies.py" "$ILLUCET_RUNTIME_ARCHIVE" "$ROOT"
elif [[ "$(read_runtime_value mode)" == source ]]; then
    # The source pins can advance before a matching binary release is published.
    "$ROOT/Scripts/fetch-stage0-dependencies.sh"
    "$ROOT/Scripts/build-python-ios.sh"
    "$ROOT/Scripts/build-quickjs-ios.sh"
    "$ROOT/Scripts/build-ffmpeg-ios.sh"
else
    TAG="$(read_runtime_value tag)"
    ARCHIVE="$(read_runtime_value archive)"
    [[ -n "$TAG" && -n "$ARCHIVE" ]] || { echo 'Missing runtime release pin.' >&2; exit 1; }
    gh release download "$TAG" --repo "$REPOSITORY" --pattern "$ARCHIVE" --dir "$WORK"
    python3 "$ROOT/Scripts/restore-runtime-dependencies.py" "$WORK/$ARCHIVE" "$ROOT"
fi
python3 "$ROOT/Scripts/image-dependencies.py" --restore
python3 "$ROOT/Scripts/build-aria2-ios.py" --if-needed
