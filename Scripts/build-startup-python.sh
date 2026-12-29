#!/bin/bash
# Build the host compiler from the same verified source as the embedded runtime.
# Only the requested hash-checked bytecode goes into the app.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/Config/Dependencies.sh"
work="${1:?Pass a new absolute build directory}"
[[ "$work" = /* ]] || { echo "Use an absolute build directory." >&2; exit 2; }
mkdir "$work"
"$root/Scripts/fetch-stage0-dependencies.sh" --cpython-only >&2
cd "$work"
tar -xf "$root/Vendor/Downloads/$CPYTHON_ARCHIVE" --strip-components 1
./configure --without-ensurepip --prefix="$work/local" >&2
make -j6 >&2
for binary in python.exe python; do
    if [[ -f "$binary" && -x "$binary" ]]; then
        "$work/$binary" -ISB -c 'import importlib.util, py_compile, sys
assert ".".join(map(str, sys.version_info[:3])) == sys.argv[1]' "$CPYTHON_VERSION"
        printf '%s/%s\n' "$work" "$binary"
        exit 0
    fi
done
echo "Could not find the host Python compiler." >&2
exit 1
