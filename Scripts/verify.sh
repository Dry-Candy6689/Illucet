#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-}"

fail() { printf 'verify: %s\n' "$1" >&2; exit 2; }
need_file() { [[ -f "$1" ]] || fail "required input is missing: $1"; }

static() {
    need_file "$ROOT/Config/Dependencies.sh"
    need_file "$ROOT/Vendor/PythonPackages/yt_dlp/version.py"
    python3 "$ROOT/Scripts/tests/test_publish_release.py"
    python3 "$ROOT/Scripts/tests/test_package_native_sources.py"
    python3 "$ROOT/Scripts/tests/test_verify_project_state.py"
    python3 "$ROOT/Scripts/tests/test_verify_branding.py"
    python3 "$ROOT/Scripts/tests/test_verify_public_package.py"
    python3 "$ROOT/Scripts/tests/test_prune_python_runtime.py"
    python3 "$ROOT/Scripts/tests/test_restore_runtime_dependencies.py"
    python3 "$ROOT/Scripts/tests/test_sanitize_python_package_metadata.py"
    python3 "$ROOT/Scripts/verify-branding.py"
    python3 "$ROOT/Scripts/verify-public-package.py" --source
    python3 "$ROOT/Scripts/tests/test_verify_python_package_bundle.py"
    python3 "$ROOT/Scripts/tests/test_extractor_profiles.py"
    python3 "$ROOT/Scripts/verify-project-state.py"
    python3 "$ROOT/Scripts/sync-dependency-versions.py" --check
    python3 "$ROOT/Scripts/verify-python-package-bundle.py" \
        --config "$ROOT/Config/Dependencies.sh" "$ROOT/Vendor/PythonPackages"
    python3 "$ROOT/Scripts/image-dependencies.py"
    python3 "$ROOT/Scripts/verify-runtime-licenses.py"
    PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$ROOT/PythonApp:$ROOT/Vendor/PythonPackages" \
        python3 -m unittest discover -s "$ROOT/PythonApp/tests" -p 'test_*.py'
}

native_test() {
    [[ -n "${DEVELOPER_DIR:-}" && -d "$DEVELOPER_DIR" ]] || \
        fail "set DEVELOPER_DIR to the selected Xcode developer directory"
    [[ -n "${ILLUCET_SIMULATOR_ID:-}" ]] || \
        fail "set ILLUCET_SIMULATOR_ID to an explicit simulator UUID"
    need_file "$ROOT/IllucetApp.xcodeproj/project.pbxproj"
    local run_dir
    run_dir="$(mktemp -d "${TMPDIR:-/tmp}/illucet-verify.XXXXXX")"
    local derived_data="${ILLUCET_DERIVED_DATA_PATH:-$run_dir/DerivedData}"
    local build_args=(-resultBundlePath "$run_dir/results.xcresult")
    # Quick runs can reuse Xcode's per-checkout cache even without an override.
    if [[ "$MODE" != quick || -n "${ILLUCET_DERIVED_DATA_PATH:-}" ]]; then
        build_args+=(-derivedDataPath "$derived_data")
    fi
    printf 'XCTest result bundle: %s/results.xcresult\n' "$run_dir"
    local command=(xcodebuild -project "$ROOT/IllucetApp.xcodeproj" -scheme Illucet
        -destination "platform=iOS Simulator,id=$ILLUCET_SIMULATOR_ID"
        "${build_args[@]}" test CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- "$@")
    if [[ "$MODE" == quick ]]; then
        if ! "${command[@]}" > "$run_dir/xcode.log" 2>&1; then
            grep -E 'error:|recorded an issue|failed after' "$run_dir/xcode.log" | tail -15 >&2 || true
            fail "quick checks failed. See $run_dir/xcode.log"
        fi
    else
        "${command[@]}"
    fi
    verify_test_results "$run_dir/results.xcresult" "$run_dir" 0 "$@"
}

verify_test_results() {
    local result_path="$1" run_dir="$2" expect_live="${3:-0}"
    DEVELOPER_DIR="$DEVELOPER_DIR" xcrun xcresulttool \
        get test-results summary --path "$result_path" > "$run_dir/summary.json"
    DEVELOPER_DIR="$DEVELOPER_DIR" xcrun xcresulttool \
        get test-results tests --path "$result_path" > "$run_dir/tests.json"
    python3 - "$run_dir/summary.json" "$run_dir/tests.json" "$expect_live" "$MODE" "${@:4}" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as stream:
    summary = json.load(stream)
with open(sys.argv[2], encoding="utf-8") as stream:
    tests = json.load(stream)
count = summary.get("totalTestCount", 0)
if count < 1:
    raise SystemExit("verification failed: XCTest executed zero tests")
def leaves(nodes):
    for node in nodes:
        if node.get("nodeType") == "Test Case":
            yield node
        yield from leaves(node.get("children", []))
if sys.argv[4] == "quick":
    prefix = "-only-testing:IllucetTests/"
    expected = sorted(arg[len(prefix):] for arg in sys.argv[5:] if arg.startswith(prefix))
    passed = sorted(node.get("nodeIdentifier", "") for node in leaves(tests.get("testNodes", []))
                    if node.get("result") == "Passed")
    if (not expected or count != len(expected) or passed != expected or
            summary.get("passedTests") != count or summary.get("skippedTests") != 0):
        missing = sorted(set(expected) - set(passed))
        raise SystemExit(f"Quick checks incomplete. Expected {len(expected)}, passed {len(passed)}. Missing {missing}")
    print(f"All {count} quick checks passed, with no live requests.")
elif sys.argv[3] != "0":
    expected = {"part13": "authorizedPart13CreatorAndSidecarSmoke()", "updater": "officialExtractorUpdateStagesActivatesAndRestoresBundled()",
                "account": "savedAccountDownloadsAuthorizedPublicVideoAfterRelaunch()",
                "watch": "testAuthorizedBigBuckBunnyPlayback",
                "feed": "testAuthorizedGuestFeedAndDiscussion",
                "channel": "testAuthorizedPublicCreatorPages",
                "search": "testAuthorizedCreatorSearch",
                "signin": "signedOutPagesUseOnePrivateBrowser()",
                "shorts": "authorizedShortsBuffer()",
                "adaptive": "guestMixedFeed()",
                "opening": "guestOpeningAfterCooldown()",
                "swipe": "testAuthorizedShortSwipes",
                "shelf": "testAuthorizedColdHomeShortsAndComments",
                "resume": "testAuthorizedPausedMovieReturns",
                "discussion": "authorizedWatchDiscussion()",
                "watch-stream": "authorizedWatchStream()",
                "watch-download": "authorizedWatchDownload()",
                "benchmark": "authorizedDownloadBenchmark()"}.get(
                    sys.argv[3], "authorizedLiveVideoDownloadSmoke()")
    selected = [node for node in leaves(tests.get("testNodes", []))
                if node.get("name") == expected or expected in node.get("nodeIdentifier", "")]
    if (count != 1 or summary.get("passedTests") != 1 or
            summary.get("skippedTests") != 0 or len(selected) != 1 or
            selected[0].get("result") != "Passed"):
        raise SystemExit("verification failed: authorized live test did not pass exactly once")
    print("Authorized live test passed exactly once.")
else:
    passed = summary.get("passedTests", 0)
    skipped = summary.get("skippedTests", 0)
    if passed < 1 or summary.get("failedTests", 0):
        raise SystemExit("verification failed: no passing tests or a recorded failure")
    print(f"XCTest passed {passed} of {count} tests. Skipped {skipped}.")
PY
}

live_test() {
    local live_kind="${1:-media}"
    local live_method="DownloadCoordinatorTests/authorizedLiveVideoDownloadSmoke()" target="IllucetTests"
    if [[ "$live_kind" == "watch" ]]; then
        live_method="WatchAndUploadUITests/testAuthorizedBigBuckBunnyPlayback"
        target="IllucetUITests"
    elif [[ "$live_kind" == "feed" ]]; then
        live_method="WatchAndUploadUITests/testAuthorizedGuestFeedAndDiscussion"
        target="IllucetUITests"
    elif [[ "$live_kind" == "channel" ]]; then
        live_method="WatchAndUploadUITests/testAuthorizedPublicCreatorPages"
        target="IllucetUITests"
    elif [[ "$live_kind" == "search" ]]; then
        live_method="WatchAndUploadUITests/testAuthorizedCreatorSearch"
        target="IllucetUITests"
    elif [[ "$live_kind" == "shelf" ]]; then
        live_method="WatchAndUploadUITests/testAuthorizedColdHomeShortsAndComments"
        target="IllucetUITests"
    elif [[ "$live_kind" == "resume" ]]; then
        live_method="WatchAndUploadUITests/testAuthorizedPausedMovieReturns"
        target="IllucetUITests"
    elif [[ "$live_kind" == "swipe" ]]; then
        live_method="WatchAndUploadUITests/testAuthorizedShortSwipes"
        target="IllucetUITests"
    elif [[ "$live_kind" == "shorts" ]]; then
        live_method="WatchTests/authorizedShortsBuffer()"
    elif [[ "$live_kind" == "adaptive" ]]; then
        live_method="AdaptivePlaybackEngineTests/guestMixedFeed()"
    elif [[ "$live_kind" == "opening" ]]; then
        live_method="AdaptivePlaybackEngineTests/guestOpeningAfterCooldown()"
    elif [[ "$live_kind" == "watch-download" ]]; then
        live_method="WatchTests/authorizedWatchDownload()"
    elif [[ "$live_kind" == "discussion" ]]; then
        live_method="WatchTests/authorizedWatchDiscussion()"
    elif [[ "$live_kind" == "watch-stream" ]]; then
        live_method="WatchTests/authorizedWatchStream()"
    elif [[ "$live_kind" == "signin" ]]; then
        live_method="YouTubeSignInTests/signedOutPagesUseOnePrivateBrowser()"
    fi
    [[ "$live_kind" != "updater" ]] || live_method="EmbeddedRuntimeTests/officialExtractorUpdateStagesActivatesAndRestoresBundled()"
    [[ "$live_kind" != "part13" ]] || live_method="DownloadCoordinatorTests/authorizedPart13CreatorAndSidecarSmoke()"
    [[ "$live_kind" != "benchmark" ]] || live_method="DownloadCoordinatorTests/authorizedDownloadBenchmark()"
    [[ "$live_kind" != "account" ]] || live_method="EmbeddedRuntimeTests/savedAccountDownloadsAuthorizedPublicVideoAfterRelaunch()"
    [[ -n "${DEVELOPER_DIR:-}" && -d "$DEVELOPER_DIR" ]] || \
        fail "set DEVELOPER_DIR to the selected Xcode developer directory"
    [[ -n "${ILLUCET_SIMULATOR_ID:-}" ]] || \
        fail "set ILLUCET_SIMULATOR_ID to an explicit simulator UUID"
    need_file "$ROOT/IllucetApp.xcodeproj/project.pbxproj"
    local run_dir derived_data products xctestrun live_xctestrun
    run_dir="$(mktemp -d "${TMPDIR:-/tmp}/illucet-live-verify.XXXXXX")"
    derived_data="${ILLUCET_DERIVED_DATA_PATH:-$run_dir/DerivedData}"
    printf 'XCTest result bundle: %s/results.xcresult\n' "$run_dir"
    simulator_sdk="$(DEVELOPER_DIR="$DEVELOPER_DIR" xcrun --sdk iphonesimulator --show-sdk-version)"
    simulator_arch="$(uname -m)"
    mkdir -p "$derived_data/Build/Products"
    touch "$run_dir/build-start"
    xcodebuild -project "$ROOT/IllucetApp.xcodeproj" -scheme Illucet \
        -destination "platform=iOS Simulator,id=$ILLUCET_SIMULATOR_ID" \
        -derivedDataPath "$derived_data" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build-for-testing
    products="$derived_data/Build/Products"
    xctestrun="$products/Illucet_iphonesimulator${simulator_sdk}-${simulator_arch}.xctestrun"
    [[ -f "$xctestrun" ]] || fail "xcodebuild did not produce the current simulator test runner: $(basename "$xctestrun")"
    [[ "$xctestrun" -nt "$run_dir/build-start" ]] || fail "simulator test runner was not refreshed by this build"
    live_xctestrun="$products/Illucet_iphonesimulator${simulator_sdk}-${simulator_arch}-authorized-live.xctestrun"
    python3 - "$xctestrun" "$live_xctestrun" "${config:-}" "$live_kind" <<'PY'
import os, plistlib, shutil, sys
source, destination, config, kind = sys.argv[1:]
shutil.copy2(source, destination)
with open(destination, "rb") as stream:
    run = plistlib.load(stream)
tests = run.get("IllucetUITests" if kind in ("watch", "feed", "channel", "search", "swipe", "shelf", "resume") else "IllucetTests")
if not isinstance(tests, dict) or not isinstance(tests.get("EnvironmentVariables"), dict):
    raise SystemExit(".xctestrun is missing test EnvironmentVariables")
if kind == "watch":
    tests["EnvironmentVariables"]["ILLUCET_WATCH_LIVE"] = "1"
elif kind == "feed":
    tests["EnvironmentVariables"]["ILLUCET_FEED_LIVE"] = "1"
    if os.environ.get("ILLUCET_CHANNEL_LIVE") == "1":
        tests["EnvironmentVariables"]["ILLUCET_CHANNEL_LIVE"] = "1"
elif kind == "channel":
    tests["EnvironmentVariables"]["ILLUCET_CHANNEL_PAGES_LIVE"] = "1"
elif kind in ("search", "shorts", "swipe", "shelf", "resume", "discussion"):
    tests["EnvironmentVariables"]["ILLUCET_" + kind.upper() + "_LIVE"] = "1"
    if kind == "shelf" and "ILLUCET_SHELF_SHORT_ID" in os.environ:
        import re
        clip = os.environ["ILLUCET_SHELF_SHORT_ID"]
        if not re.fullmatch(r"[A-Za-z0-9_-]{11}", clip) or clip in {
                "YE7VzlLtp-4", "IObVISRDfvM", "_9Jn2j6tcO0", "zHRSYjrXkb4", "NhM-Y89s8yo"}:
            raise SystemExit("Supply one distinct public Short ID for the fourth tile.")
        tests["EnvironmentVariables"]["ILLUCET_SHELF_SHORT_ID"] = clip
        for flag in ("ILLUCET_SHELF_LOSS", "ILLUCET_SHELF_REPLAY"):
            if os.environ.get(flag) == "1":
                tests["EnvironmentVariables"][flag] = "1"
        delay = os.environ.get("ILLUCET_SHELF_TAP_MS")
        if delay is not None:
            if not re.fullmatch(r"[0-9]{1,4}", delay) or int(delay) > 3000:
                raise SystemExit("Select the tile between 0 and 3000 milliseconds after Home loads.")
            tests["EnvironmentVariables"]["ILLUCET_SHELF_TAP_MS"] = delay
    if kind == "resume" and os.environ.get("ILLUCET_RESUME_LOCK") == "1":
        tests["EnvironmentVariables"]["ILLUCET_RESUME_LOCK"] = "1"
    if kind == "resume" and os.environ.get("ILLUCET_RESUME_REMOTE") == "1":
        tests["EnvironmentVariables"]["ILLUCET_RESUME_REMOTE"] = "1"
elif kind in ("adaptive", "opening"):
    tests["EnvironmentVariables"]["ILLUCET_WATCH_STREAM_LIVE"] = "1"
    flag = "ILLUCET_SHORTS_LIVE" if kind == "adaptive" else "ILLUCET_OPENING_PROBE"
    tests["EnvironmentVariables"][flag] = "1"
elif kind == "watch-download":
    tests["EnvironmentVariables"]["ILLUCET_WATCH_DOWNLOAD_LIVE"] = "1"
elif kind == "watch-stream":
    tests["EnvironmentVariables"]["ILLUCET_WATCH_STREAM_LIVE"] = "1"
elif kind == "signin":
    tests["EnvironmentVariables"]["ILLUCET_SIGNIN_PAGE_LIVE"] = "1"
elif kind == "part13":
    tests["EnvironmentVariables"]["ILLUCET_PART13_LIVE"] = "1"
elif kind == "updater":
    channel = os.environ.get("ILLUCET_UPDATER_CHANNEL", "Nightly")
    if channel not in {"Master", "Nightly", "Stable"}:
        raise SystemExit("set ILLUCET_UPDATER_CHANNEL to Master, Nightly or Stable")
    tests["EnvironmentVariables"]["ILLUCET_EXTRACTOR_UPDATE_TESTS"] = "1"
    tests["EnvironmentVariables"]["ILLUCET_UPDATER_CHANNEL"] = channel
    tests["EnvironmentVariables"]["ILLUCET_UPDATER_COMPARE_BUNDLED"] = os.environ.get("ILLUCET_UPDATER_COMPARE_BUNDLED", "0")
    if os.environ.get("ILLUCET_UPDATER_TEST_FORMATS"):
        if os.environ.get("ILLUCET_UPDATER_COMPARE_BUNDLED") != "1":
            raise SystemExit("ILLUCET_UPDATER_TEST_FORMATS requires ILLUCET_UPDATER_COMPARE_BUNDLED=1")
        tests["EnvironmentVariables"]["ILLUCET_UPDATER_TEST_FORMATS"] = os.environ["ILLUCET_UPDATER_TEST_FORMATS"]
    if config:
        tests["EnvironmentVariables"]["ILLUCET_AUTHORIZED_LIVE_TEST_CONFIG_PATH"] = config
elif kind == "account":
    import os
    tests["EnvironmentVariables"]["ILLUCET_AUTHORIZED_ACCOUNT_TEST_NAME"] = os.environ["ILLUCET_AUTHORIZED_ACCOUNT_TEST_NAME"]
else:
    tests["EnvironmentVariables"].update({
        "ILLUCET_STAGE0_LIVE_TESTS": "1",
        "ILLUCET_AUTHORIZED_LIVE_TEST_CONFIG_PATH": config,
        "ILLUCET_LIVE_CHAPTERS": os.environ.get("ILLUCET_LIVE_CHAPTERS", "0"),
        "ILLUCET_LIVE_INCLUDE_THUMBNAIL": os.environ.get("ILLUCET_LIVE_INCLUDE_THUMBNAIL", "0"),
        "ILLUCET_LIVE_BACKGROUND_RECOVERY": os.environ.get("ILLUCET_LIVE_BACKGROUND_RECOVERY", "0"),
    })
if kind == "benchmark":
    height = os.environ.get("ILLUCET_BENCHMARK_HEIGHT", "")
    if height not in {"144", "240", "360", "480", "720", "1080", "1440", "2160"}:
        raise SystemExit("set ILLUCET_BENCHMARK_HEIGHT to a supported resolution")
    tests["EnvironmentVariables"].update({"ILLUCET_DOWNLOAD_BENCHMARK": "1",
        "ILLUCET_BENCHMARK_HEIGHT": height})
with open(destination, "wb") as stream:
    plistlib.dump(run, stream, fmt=plistlib.FMT_XML, sort_keys=False)
PY
    xcodebuild -xctestrun "$live_xctestrun" \
        -destination "platform=iOS Simulator,id=$ILLUCET_SIMULATOR_ID" \
        -resultBundlePath "$run_dir/results.xcresult" test-without-building \
        "-only-testing:$target/$live_method"
    verify_test_results "$run_dir/results.xcresult" "$run_dir" "$live_kind"
}

validate_live_config() {
    local supplied="$1"
    [[ "$supplied" = /* && -f "$supplied" ]] || \
        fail "ILLUCET_AUTHORIZED_LIVE_TEST_CONFIG_PATH must name an existing absolute plist"
    if [[ "$supplied" = "$ROOT/"* ]] && git -C "$ROOT" ls-files --error-unmatch "$supplied" >/dev/null 2>&1; then
        fail "live test config must not be tracked by Git"
    fi
    python3 - "$supplied" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as stream:
    config = plistlib.load(stream)
if config.get("LiveTestsEnabled") is not True:
    raise SystemExit("live test config must set LiveTestsEnabled to true")
PY
}

case "$MODE" in
    static)
        static
        ;;
    quick)
        # Keep every check independent of external services and user accounts.
        native_test -parallel-testing-enabled NO \
            '-only-testing:IllucetTests/MediaConversionTests/audioSeeksAndQuietAACTargetsStayVerifiable()' \
            '-only-testing:IllucetTests/MediaFeatureTests/manualTrimSupportsAccurateAndFastKeyframeModes()' \
            '-only-testing:IllucetTests/MediaFeatureTests/boundedProbeRejectsDamageBeforeTheFirstVisibleTrimFrame()' \
            '-only-testing:IllucetTests/SubtitleSidecarTests/convertsRealVTTToSequentialSRT()' \
            '-only-testing:IllucetTests/YouTubeUploadTests/customizationSendsOnlySupportedMetadataAndPreservesLegacyDefaults()' \
            '-only-testing:IllucetTests/OutputCorrectnessTests/convertedAutomaticVideoKeepsQualityAndWebMRequiresCompatibleVideo()' \
            '-only-testing:IllucetTests/OutputCorrectnessTests/automaticMP4AvoidsUnsupportedAV1WithoutReducingQuality()' \
            '-only-testing:IllucetTests/DownloadCoordinatorTests/nativeProcessingCancellationStaysCancelledWithoutFailureHistory()' \
            '-only-testing:IllucetTests/DownloadCoordinatorTests/thumbnailOnlyPipelineSkipsMediaResolutionAndProcessing()' \
            '-only-testing:IllucetTests/SavedOutputAccessTests/storageSummaryWalksEachFolderOnce()' \
            '-only-testing:IllucetTests/SavedOutputAccessTests/storageSummaryIsDeferredAndReusedUntilAnExplicitRefresh()' \
            '-only-testing:IllucetTests/SavedOutputAccessTests/aLateStorageScanCannotReplaceANewerMeasurement()' \
            '-only-testing:IllucetTests/SavedOutputAccessTests/repeatedSettingsNotificationsScheduleOneSavePerEdit()' \
            '-only-testing:IllucetTests/WatchTests/artworkRequestsShareFallbacksAndRespectCancellation()' \
            '-only-testing:IllucetTests/WatchTests/volumeCaptionsRestoreTheOriginalChoiceAndRespectManualOverrides()'
        ;;
    simulator)
        static
        native_test \
            -only-testing:IllucetTests \
            '-skip-testing:IllucetTests/EmbeddedRuntimeTests/explicitEmbeddedRuntimeProofReclassifiesKnownFailures()' \
            '-skip-testing:IllucetTests/EmbeddedRuntimeTests/authorizedExternalAssetRefresh()' \
            '-skip-testing:IllucetTests/EmbeddedRuntimeTests/authorizedRedditGuestConnection()' \
            '-skip-testing:IllucetTests/EmbeddedRuntimeTests/authorizedRedditGuestBrowser()' \
            '-skip-testing:IllucetTests/DownloadCoordinatorTests/authorizedLocalProofTokenDownload()' \
            '-skip-testing:IllucetTests/DownloadCoordinatorTests/authorizedMultiSiteDownloadSmoke()' \
            '-skip-testing:IllucetTests/AdaptivePlaybackEngineTests/guestOpeningAfterCooldown()' \
            '-skip-testing:IllucetTests/AdaptivePlaybackEngineTests/guestMixedFeed()' \
            '-skip-testing:IllucetTests/WatchTests/authorizedShortsBuffer()' \
            '-skip-testing:IllucetTests/WatchTests/authorizedWatchDownload()' \
            '-skip-testing:IllucetTests/WatchTests/authorizedWatchStream()' \
            '-skip-testing:IllucetTests/YouTubeSignInTests/signedOutPagesUseOnePrivateBrowser()' \
            '-skip-testing:IllucetTests/DownloadCoordinatorTests/authorizedLiveDownloaderSmoke(_:)' \
            '-skip-testing:IllucetTests/DownloadCoordinatorTests/authorizedLiveVideoDownloadSmoke()' \
            '-skip-testing:IllucetTests/DownloadCoordinatorTests/authorizedDownloadBenchmark()' \
            '-skip-testing:IllucetTests/DownloadCoordinatorTests/authorizedPart13CreatorAndSidecarSmoke()' \
            '-skip-testing:IllucetTests/EmbeddedRuntimeTests/savedAccountDownloadsAuthorizedPublicVideoAfterRelaunch()' \
            '-skip-testing:IllucetTests/EmbeddedRuntimeTests/officialExtractorUpdateStagesActivatesAndRestoresBundled()'
        ;;
    live|benchmark)
        static
        config="${ILLUCET_AUTHORIZED_LIVE_TEST_CONFIG_PATH:-}"
        validate_live_config "$config"
        live_test "$MODE"
        ;;
    part13-live)
        live_test part13
        ;;
    watch-live)
        [[ "${ILLUCET_WATCH_LIVE:-0}" == 1 ]] || fail "set ILLUCET_WATCH_LIVE=1 to opt in to public Big Buck Bunny playback"
        live_test watch
        ;;
    feed-live)
        [[ "${ILLUCET_FEED_LIVE:-0}" == 1 ]] || fail "set ILLUCET_FEED_LIVE=1 to opt in to guest previews, public comments and the sample Short"
        live_test feed
        ;;
    channel-live)
        [[ "${ILLUCET_CHANNEL_PAGES_LIVE:-0}" == 1 ]] || fail "set ILLUCET_CHANNEL_PAGES_LIVE=1 to check public Veritasium, MKBHD and The Studio channel pages"
        live_test channel
        ;;
    search-live)
        [[ "${ILLUCET_SEARCH_LIVE:-0}" == 1 ]] || fail "set ILLUCET_SEARCH_LIVE=1 to opt in to public search and creator results"
        live_test search
        ;;
    shelf-live)
        [[ "${ILLUCET_SHELF_LIVE:-0}" == 1 ]] || fail "set ILLUCET_SHELF_LIVE=1 for guest Home, Shorts and comments"
        live_test shelf
        ;;
    resume-live)
        [[ "${ILLUCET_RESUME_LIVE:-0}" == 1 ]] || fail "set ILLUCET_RESUME_LIVE=1 for guest pause and resume"
        live_test resume
        ;;
    swipe-live)
        [[ "${ILLUCET_SWIPE_LIVE:-0}" == 1 ]] || fail "set ILLUCET_SWIPE_LIVE=1 to opt in to three public Shorts in the guest pager"
        live_test swipe
        ;;
    shorts-live)
        [[ "${ILLUCET_SHORTS_LIVE:-0}" == 1 ]] || fail "set ILLUCET_SHORTS_LIVE=1 to opt in to buffering three public Shorts"
        live_test shorts
        ;;
    adaptive-live)
        [[ "${ILLUCET_SHORTS_LIVE:-0}" == 1 && "${ILLUCET_WATCH_STREAM_LIVE:-0}" == 1 ]] || fail "set ILLUCET_SHORTS_LIVE=1 and ILLUCET_WATCH_STREAM_LIVE=1 for guest mixed playback"
        live_test adaptive
        ;;
    opening-live)
        [[ "${ILLUCET_OPENING_PROBE:-0}" == 1 && "${ILLUCET_WATCH_STREAM_LIVE:-0}" == 1 ]] || fail "set ILLUCET_OPENING_PROBE=1 and ILLUCET_WATCH_STREAM_LIVE=1 for guest playback after a simulated rate limit"
        live_test opening
        ;;
    watch-download-live)
        [[ "${ILLUCET_WATCH_DOWNLOAD_LIVE:-0}" == 1 ]] || fail "set ILLUCET_WATCH_DOWNLOAD_LIVE=1 to opt in to a guest Big Buck Bunny download from Watch"
        live_test watch-download
        ;;
    discussion-live)
        [[ "${ILLUCET_DISCUSSION_LIVE:-0}" == 1 ]] || fail "set ILLUCET_DISCUSSION_LIVE=1 for guest comment and reply checks"
        live_test discussion
        ;;
    watch-stream-live)
        [[ "${ILLUCET_WATCH_STREAM_LIVE:-0}" == 1 ]] || fail "set ILLUCET_WATCH_STREAM_LIVE=1 to opt in to public Big Buck Bunny stream playback"
        live_test watch-stream
        ;;
    signin-live)
        [[ "${ILLUCET_SIGNIN_PAGE_LIVE:-0}" == 1 ]] || fail "set ILLUCET_SIGNIN_PAGE_LIVE=1 to check signed-out sign-in pages"
        live_test signin
        ;;
    updater-live)
        static
        config="${ILLUCET_AUTHORIZED_LIVE_TEST_CONFIG_PATH:-}"
        if [[ -n "$config" ]]; then validate_live_config "$config"; fi
        live_test updater
        ;;
    account-live)
        [[ -n "${ILLUCET_AUTHORIZED_ACCOUNT_TEST_NAME:-}" ]] || \
            fail "set ILLUCET_AUTHORIZED_ACCOUNT_TEST_NAME to the explicitly authorized saved profile label"
        static
        live_test account
        ;;
    *)
        fail "usage: Scripts/verify.sh {static|quick|simulator|live|benchmark|part13-live|updater-live|account-live|signin-live|watch-live|feed-live|search-live|shorts-live|adaptive-live|opening-live|shelf-live|resume-live|discussion-live|swipe-live|channel-live|watch-stream-live|watch-download-live}"
        ;;
esac
