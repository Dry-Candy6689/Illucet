#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEVELOPER_DIR="$("${SCRIPT_DIR}/resolve-developer-dir.sh")"
export DEVELOPER_DIR

BUILD_STAMP="${ILLUCET_BUILD_STAMP:-$(date '+%Y-%m-%d-%H%M%S')}"
OUTPUT_DIR="${1:-${PROJECT_DIR}/Artifacts/UnsignedBuild/${BUILD_STAMP}}"
DEVICE_DERIVED_DATA="${ILLUCET_DEVICE_DERIVED_DATA:-/private/tmp/IllucetUnsignedDevice-${BUILD_STAMP}}"
SIMULATOR_DERIVED_DATA="${ILLUCET_SIMULATOR_DERIVED_DATA:-/private/tmp/IllucetUnsignedSimulator-${BUILD_STAMP}}"

mkdir -p "${OUTPUT_DIR}"

PACKAGE_ROOT="$(mktemp -d /private/tmp/IllucetPayload.XXXXXX)"
cleanup() {
    /bin/rm -rf -- "${PACKAGE_ROOT}"
}
trap cleanup EXIT

# Use the same startup imports for local and CI handoffs. Keep the host
# toolchain outside Payload and remove it with the temporary staging area.
if [[ -z "${ILLUCET_STARTUP_PYTHON:-}" ]]; then
    ILLUCET_STARTUP_PYTHON="$("$SCRIPT_DIR/build-startup-python.sh" "$PACKAGE_ROOT/HostPython")"
fi

DEVICE_LOG="${OUTPUT_DIR}/BuildLog.txt"
SIMULATOR_LOG="${OUTPUT_DIR}/SimulatorBuildLog.txt"

env DEVELOPER_DIR="${DEVELOPER_DIR}" \
    xcodebuild \
    -project "${PROJECT_DIR}/IllucetApp.xcodeproj" \
    -scheme Illucet \
    -configuration Release \
    ENABLE_CODE_COVERAGE=NO \
    DEPLOYMENT_POSTPROCESSING=YES \
    ILLUCET_STARTUP_PYTHON="$ILLUCET_STARTUP_PYTHON" \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "${DEVICE_DERIVED_DATA}" \
    DEVELOPMENT_TEAM='' \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY='' \
    build 2>&1 | tee "${DEVICE_LOG}"

DEVICE_APP="${DEVICE_DERIVED_DATA}/Build/Products/Release-iphoneos/Illucet.app"
if [[ ! -x "${DEVICE_APP}/Illucet" ]]; then
    echo "Expected device application was not produced at ${DEVICE_APP}" >&2
    exit 1
fi

if codesign -dv "${DEVICE_APP}" >/dev/null 2>&1; then
    echo "Device application was unexpectedly code signed." >&2
    exit 1
fi

# An empty team lets Xcode infer a local App ID prefix even for ad hoc
# simulator binaries. Use a neutral prefix for this simulator export only.
env DEVELOPER_DIR="${DEVELOPER_DIR}" \
    xcodebuild \
    -project "${PROJECT_DIR}/IllucetApp.xcodeproj" \
    -scheme Illucet \
    -configuration Release \
    ENABLE_CODE_COVERAGE=NO \
    DEPLOYMENT_POSTPROCESSING=YES \
    ILLUCET_STARTUP_PYTHON="$ILLUCET_STARTUP_PYTHON" \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "${SIMULATOR_DERIVED_DATA}" \
    DEVELOPMENT_TEAM=0000000000 \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGNING_ALLOWED=YES \
    CODE_SIGN_IDENTITY=- \
    ARCHS=arm64 \
    ONLY_ACTIVE_ARCH=YES \
    build 2>&1 | tee "${SIMULATOR_LOG}"

SIMULATOR_APP="${SIMULATOR_DERIVED_DATA}/Build/Products/Release-iphonesimulator/Illucet.app"
if [[ ! -x "${SIMULATOR_APP}/Illucet" ]]; then
    echo "Expected simulator application was not produced at ${SIMULATOR_APP}" >&2
    exit 1
fi

# The simulator bridges Keychain requests using the app identifier in the
# Mach-O entitlements section. A linker-only signature omits that section.
if ! codesign -dv "$SIMULATOR_APP" 2>&1 | grep -Fx 'Signature=adhoc' >/dev/null ||
   ! xcrun otool -l "$SIMULATOR_APP/Illucet" | grep -F 'sectname __entitlements' >/dev/null; then
    echo "Simulator app must be ad-hoc signed with simulated entitlements for Keychain access." >&2
    exit 1
fi

for bundle in "$DEVICE_APP" "$SIMULATOR_APP"; do
    "$ILLUCET_STARTUP_PYTHON" -ISB "$SCRIPT_DIR/prune-python-runtime.py" --verify-startup "$bundle"
    # A linked library by itself doesn't ensure that the Accounts UI shipped.
    LC_ALL=C grep -aFq 'watch.youtubeHomeSignIn' "$bundle/Illucet" || {
        echo "Release app is missing the YouTubeKit sign-in option." >&2
        exit 1
    }
done

python3 "${PROJECT_DIR}/Scripts/verify-runtime-licenses.py" --bundle "${DEVICE_APP}"
python3 "${PROJECT_DIR}/Scripts/verify-runtime-licenses.py" --bundle "${SIMULATOR_APP}"

/bin/rm -rf -- "${OUTPUT_DIR}/Illucet.app" "${OUTPUT_DIR}/IllucetApp.xcodeproj"
/usr/bin/ditto "${DEVICE_APP}" "${OUTPUT_DIR}/Illucet.app"
/usr/bin/ditto "${PROJECT_DIR}/IllucetApp.xcodeproj" "${OUTPUT_DIR}/IllucetApp.xcodeproj"

mkdir -p "${PACKAGE_ROOT}/Payload"
/usr/bin/ditto "${DEVICE_APP}" "${PACKAGE_ROOT}/Payload/Illucet.app"
(
    cd "${PACKAGE_ROOT}"
    /usr/bin/zip -Xqry "${PACKAGE_ROOT}/Illucet.ipa" Payload
)
/bin/mv -f "${PACKAGE_ROOT}/Illucet.ipa" "${OUTPUT_DIR}/Illucet.ipa"

/usr/bin/ditto -c -k --sequesterRsrc --keepParent \
    "${SIMULATOR_APP}" \
    "${OUTPUT_DIR}/Illucet-Simulator.app.zip"

cp "${PROJECT_DIR}/docs/Signing.md" "${OUTPUT_DIR}/Signing.md"
cp "${PROJECT_DIR}/docs/KnownLimitations.md" "${OUTPUT_DIR}/KnownLimitations.md"
cp "${PROJECT_DIR}/docs/ThirdPartyNotices.txt" "${OUTPUT_DIR}/ThirdPartyNotices.txt"
cp "${PROJECT_DIR}/LICENSE" "${OUTPUT_DIR}/LICENSE"
python3 "${PROJECT_DIR}/Scripts/verify-public-package.py" \
    "${OUTPUT_DIR}/Illucet.ipa" "${OUTPUT_DIR}/Illucet-Simulator.app.zip"

(
    cd "${OUTPUT_DIR}"
    /usr/bin/shasum -a 256 \
        Illucet.ipa \
        ThirdPartyNotices.txt \
        > SHA256SUMS.txt
)

printf 'Unsigned handoff created at %s\n' "${OUTPUT_DIR}"
