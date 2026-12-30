# Development

Use Xcode 27 through a command-local `DEVELOPER_DIR`, and generate project changes
from `project.yml` with `xcodegen generate`. Preserve the iOS 26 deployment floor.

Debug builds include **Flow → You → Settings → Playback log**.
Enable recording before reproducing a problem, then tap **Copy log**. The log
stays on this device, excludes Incognito and clears when turned off. Public
Release builds omit recording, storage and the settings page.

The standard project includes the YouTubeKit revision pinned in `project.yml`.
The package provides web feed models. Flow owns the isolated request transport
and keeps this session separate from both Google grants. The release check
requires the sign-in entry point and rejects embedded account data and playback logs.

## Fast checks

Image extractors are bundled separately from the on-device yt-dlp updater. The
runtime restore command also restores their exact wheels from
`Config/ImageDependencies.json`; `python3 Scripts/image-dependencies.py` verifies
their offline content inventory. No moving release aliases or native wheels are used.

`Scripts/verify-runtime-licenses.py` checks the exact runtime package licenses and
BgUtils bundle. Pass `--bundle` with an app path to inspect a built payload.
The BgUtils adapter entry and pinned npm package are in `TokenProvider`. Rebuild
the browser script with the esbuild version in `Config/TokenProvider.json`:

```sh
esbuild TokenProvider/entry.js --bundle --format=iife --target=safari17 --minify \
  --legal-comments=inline --outfile=IllucetApp/TokenResources/illucet-token.js
```

Review and update the bundle hash and its public upstream key allowlist entry
when rebuilding. The native source package includes BgUtils's exact source.

```sh
Scripts/verify.sh static
```

This checks documentation links, generated dependency expectations, Python-package
integrity and Python unit tests. Native frameworks are restored separately as
explained in [BuildFromScratch](BuildFromScratch.md).

For a focused offline check on an available iOS simulator, run

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> Scripts/verify.sh quick
```

Set `ILLUCET_DERIVED_DATA_PATH` to reuse a build folder. Run `simulator` for the full offline suite and static checks. Live and UI tests run separately.

## aria2 transfer engine

`python3 Scripts/build-aria2-ios.py --if-needed` builds pinned, unmodified aria2
and OpenSSL for device and both Simulator architectures. `Config/Aria2.json`
records its source digest. The runtime archive includes this component and
restoration checks the source, OpenSSL and build recipe. Native source packages include
aria2's exact archive and the build recipe.

`Aria2DownloadTests` uses loopback fixtures with the real embedded library for
parallel/range transfers, ignored ranges, cancellation, rejected/truncated replies,
length validation and job-local cleanup. It is offline evidence. Run the mixed
bulk UI live check with `ILLUCET_MIXED_BULK_ENGINE=aria2` and
`ILLUCET_MIXED_BULK_MIN_ARIA_TRANSFERS` set to the expected direct-transfer count;
the queue must retain its choice and diagnostics must prove actual execution.
System Share Sheet tests use fixture extraction and check
queue admission separately from actual transfer execution.

## Simulator regression

Flow and Upload use local fixtures and simulated account responses during offline tests.
Picker tests
require `ILLUCET_PICKER_FIXTURE=1` in the UI runner, an isolated simulator with
one three-second video in Photos and `Illucet-sample.mp4` in On My iPhone.
The same runner flag enables `BackgroundUploadUITests` on a simulator. This
test asks for local notification permission, sends a generated movie to a
loopback receiver that waits for Home and taps the iOS banner. Only the
receiver's receipt is synthetic. No Google account or upload service is used.
The same simulator flag enables the Flow update banner tests. They use a
fixture release and tap a local alert with Illucet running and after termination.
Neither test installs an update.

Run guest checks against public content separately on a dedicated simulator.
Use the matching live flag for each command. These checks have standing project
approval and do not sign in, upload or change an account.

- `watch-live` checks the Big Buck Bunny preview, search, full playback, a 2×
  hold, lock and unlock, speed restoration, landscape, seeking and resume near 1:28. It also
  visits the Home Screen to observe automatic Picture in Picture and checks
  background progress with audio enabled. Screen lock needs a device check.
- `search-live` checks guest suggestions, creator matches, search filters and Shorts shelves for MKBHD and Mrwhosetheboss.
- `signin-live` checks the signed-out Google and YouTube pages in an isolated browser. It enters no credentials and clears the session.
- `shorts-live` prepares three public Shorts from the MKBHD channel and checks paused buffers and reuse after a swipe or a trip Home.
- `adaptive-live` combines the Shorts and Watch stream flags. It checks one film and three Shorts, including backward swipes and memory use.
- `opening-live` uses `ILLUCET_OPENING_PROBE=1` with `ILLUCET_WATCH_STREAM_LIVE=1` to check Big Buck Bunny and a public 9to5Mac video after a simulated pause.
- `shelf-live` opens two public Shorts from Home, swipes to a third, checks playback, counts and top comments, then returns and reopens the first. Set `ILLUCET_SHELF_SHORT_ID` to a distinct public Short ID to time the fourth tile. `ILLUCET_SHELF_LOSS=1` simulates a stream failure on reopening and checks the recovered position. Add `ILLUCET_SHELF_TAP_MS=600` to select it 600 ms after Home loads, before UI automation can finish scrolling. Accepts 0–3000 ms. Add `ILLUCET_SHELF_REPLAY=1` to let the reopened Short play to its natural end and check that the next pass advances without a sustained spinner.
- `resume-live` checks that a public 9to5Mac video resumes on the same item after a five-second pause. It then simulates connection loss in the background and checks native recovery four times. Use `ILLUCET_RESUME_LOCK=1` for manual simulator locks without a simulated failure, or `ILLUCET_RESUME_REMOTE=1` to simulate a media services reset and remote Play in the background.
- `discussion-live` checks public discussion pages and replies separately from playback.
- `swipe-live` swipes through three muted public MKBHD Shorts and back. It checks the picture, counts and foreground media session, then simulates Previous and Next without hardware.
- `watch-stream-live` checks Big Buck Bunny without the UI. It times cold and buffered starts, checks seeking with separate tracks when present, and tests a distinct backup when the public catalog allows one.
- `feed-live` requests guest results, public thumbnails and muted previews,
  checks CC when a track is available, tests pull-to-refresh, expands and
  collapses the movie by swiping and reads comments and replies on Big Buck Bunny
  (`YE7VzlLtp-4`) and a National Geographic Short (`NhM-Y89s8yo`). For a
  compatible Short it checks hold gestures, description, options, clearing the
  screen and a paused player after leaving the app.
  The extra `ILLUCET_CHANNEL_LIVE=1` opt-in includes Blender’s public channel.
- `channel-live` checks Veritasium’s featured channels, tabs, sorting, playlists
  and posts, then opens The Studio from MKBHD’s Home tab and returns without playback.
- `watch-download-live` downloads that Blender film as a guest via Flow's
  capped MP4 preset with temporary storage. It checks the playable file, streams,
  untouched draft, original artwork, metadata and limits on public top comments
  and replies. SponsorBlock stays off.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_WATCH_LIVE=1 Scripts/verify.sh watch-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_WATCH_STREAM_LIVE=1 Scripts/verify.sh watch-stream-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_SEARCH_LIVE=1 Scripts/verify.sh search-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_SIGNIN_PAGE_LIVE=1 Scripts/verify.sh signin-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_SHORTS_LIVE=1 Scripts/verify.sh shorts-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_SHELF_LIVE=1 Scripts/verify.sh shelf-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_RESUME_LIVE=1 Scripts/verify.sh resume-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_DISCUSSION_LIVE=1 Scripts/verify.sh discussion-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_SWIPE_LIVE=1 Scripts/verify.sh swipe-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_FEED_LIVE=1 Scripts/verify.sh feed-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_CHANNEL_PAGES_LIVE=1 Scripts/verify.sh channel-live
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_WATCH_DOWNLOAD_LIVE=1 Scripts/verify.sh watch-download-live
```

The opt-in Reddit connection probes in `EmbeddedRuntimeTests` require
`TEST_RUNNER_ILLUCET_REDDIT_LIVE=1`. They compare native networking with an isolated
guest WebKit page and log status and media structure without transport URLs or
cookies. `TEST_RUNNER_ILLUCET_REDDIT_SAMPLE_URL` can select another full post URL. Production
download checks use the separate multi-site smoke test and its sample JSON.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> Scripts/verify.sh simulator
```

Only the unit target runs. Authorized live-download and live-updater methods are
explicitly excluded. Results are stored outside source files; a run with zero executed tests
is not evidence of success. Use iPhone/iPad on installed iOS 26 and 27 runtimes.
UI tests run separately with the IllucetUITests target and deterministic fixtures.
`RefinementUITests` covers independent inline
Queue/History selection, mixed video/audio transfer admission, one-line SponsorBlock
labels/popovers, direct Shortcut import and Storage separator feedback. These tests
use isolated Debug fixtures; `PhysicalRefinementUITests` instead requires explicit
`ILLUCET_PHYSICAL_SMOKE=1` and uses the existing installation without resetting it.
`-only-testing:IllucetUITests/UsabilityCleanupUITests` covers the four download-flow
combinations, immediate clipboard Quick Start, a 5,000-entry subtitle picker and
version-copy feedback, Settings tab reselection at multiple navigation depths, and
preference backup controls in light/dark appearance. The download-cleanup tests also
cover below-bar tab holds, Storage pull-to-refresh and cleanup feedback after idle, non-media
SponsorBlock bypass, History/Queue actions and retained-URL configuration. `PreferencesBackupTests` covers
portable backup validation and import without replacing media/history/account state.
`--ui-polish-reset` resets only the Debug fixture settings;
its optional `--ui-skip-details`, `--ui-skip-review`, `--ui-instant-quick-start` and
`--ui-screen=configuration-large-subtitles` arguments are for isolated UI tests.
Use the same project, scheme, destination and signing arguments as the simulator
command above, with a separate result bundle. Inspect screenshots as well as assertions.

Launch fixtures (`--ui-testing`, its unit-test override, and `--stage0-autorun`)
are Debug-only. When changing launch routing, also run `LaunchConfigurationTests`
with `xcodebuild test -configuration Release
-only-testing:IllucetTests/LaunchConfigurationTests ENABLE_TESTABILITY=YES
ONLY_ACTIVE_ARCH=YES ARCHS=arm64` on Apple Silicon, using the same project, scheme,
simulator destination and ad-hoc signing as above. The embedded Python packaging
script requires a single simulator architecture.
The focused Release suite verifies that fixture arguments and overrides are ignored;
the normal fixture-based UI suite still requires Debug. Runtime Proof is kept out of user Settings; its inspection screen is available
only through `--ui-testing --ui-screen=runtime-proof-inspection` in Debug.

For iPhone tab scrubbing, run the `UsabilityCleanupUITests/testTabBar…`
methods plus `testHighlightTraversesAndReversesAcrossAllTabs`. These verify release
selection, short holds with immediate movement, drag-away cancellation, normal taps,
Settings depth preservation and Reduce Motion/large-text presentation. Inspect a simulator recording for continuous
finger-following highlight movement; iPad uses the native adaptive tab interface.

## System presentation

Run `-only-testing:IllucetUITests/LiveActivityUITests` separately with `xcodebuild
test` on the selected simulator. The Debug-only `--live-activity-proof` screen
(`ILLUCET_LIVE_ACTIVITY_PROOF=1` for the UI runner) uses synthetic progress and no
media download. It requests a real ActivityKit activity and captures Home and
Notification Center; inspect its Home/Lock Screen
presentation separately. The unit suite injects processing expiration to prove safe
checkpoint retention, not real OS continuation admission. Neither is device proof.

## Real download

Multi-site verification is a separate explicit run of
`DownloadCoordinatorTests/authorizedMultiSiteDownloadSmoke()` with
`ILLUCET_MULTISITE_LIVE=1` and `ILLUCET_MULTISITE_LIVE_CONFIG_PATH` pointing to an
untracked JSON array of `{site,url,engine,kind}` public samples. Optional
`minimumAssets` checks the discovered inventory; `downloadAllAssets: true`
downloads every matching asset, bounded to 24 per sample. It analyzes and
downloads through the production coordinator, verifies regular nonempty output
and actual media/image decoding, and reports typed site/engine failures without
transport URLs. Use a separate result bundle; a fixture preview is not live proof.

`BulkImportUITests/testAuthorizedMixedSiteBulkDownloads` is a separate normal-app
live run on an isolated simulator. Set `ILLUCET_MIXED_BULK_LIVE=1`,
`ILLUCET_MIXED_BULK_SAMPLES` to a private JSON array of `{site,url,kind}` public
samples, `ILLUCET_MIXED_BULK_STATE` to that simulator's saved-state path, and
`ILLUCET_MIXED_BULK_RECEIPT` to a private output JSON path.
Start with an empty test queue and charging-only disabled.
It imports through the UI, verifies one durable mixed batch, decodes images and
checks the videos' native probes. Decode the receipt's saved files separately
with FFmpeg, since Automatic can preserve containers AVFoundation cannot read.
Attachments capture input, admission, completion and history.
The separate `RefinementUITests/testInstalledShortcutQueuesMixedSystemShare`
requires `ILLUCET_SYSTEM_SHORTCUT_SMOKE=1` and the installed signed shortcut on
the isolated iOS 27 simulator. It uses fixture extraction with a real system
Share Sheet/Shortcut invocation to verify mixed queue admission and restoration.
`EmbeddedRuntimeTests/authorizedExternalAssetRefresh()` is gated by
`ILLUCET_ASSET_REFRESH_LIVE=1` and checks repeated public Vimeo asset refreshes.

The authorized WebKit token check is
`IllucetUITests/AccountSettingsUITests/testAuthorizedLocalTokenGenerator` with
`ILLUCET_LOCAL_TOKEN_LIVE=1` set for the UI test runner. It generates tokens for
two public videos and records initialization and subsequent mint times. An
accepted media transfer is checked by
`IllucetTests/DownloadCoordinatorTests/authorizedLocalProofTokenDownload()` with
`ILLUCET_LOCAL_TOKEN_DOWNLOAD_LIVE=1` in the authorized live test configuration.
The Debug diagnostic requests an optional token and verifies that YouTube serves
media bytes to a request carrying it.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_AUTHORIZED_LIVE_TEST_CONFIG_PATH=<absolute-plist-path> Scripts/verify.sh live
```

Use an ignored local plist with `LiveTestsEnabled = true` and `StandardVideoURL` set to an explicitly authorized public video. The live command
explicitly enables one video-plus-audio production-pipeline test and verifies a
nonempty regular output with audio and video streams. Network errors are failures,
not permission to substitute fixture results. Do not report simulator output as
physical-device evidence.

Optionally set `ILLUCET_LIVE_CHAPTERS=1` on the authorized `live` invocation to
include creator chapters and mark discovered SponsorBlock segments as chapters.
This requires actual segments and verifies chapter-bearing video/audio output.

`ILLUCET_LIVE_INCLUDE_THUMBNAIL=1` uses a normalized H.264/AAC MP4 request with
Include Thumbnail and additionally requires an attached cover stream in the
completed output. Run this separately from recovery/chapter variants.

For interrupted-processing recovery, separately opt in to the same `live` command
with `ILLUCET_LIVE_BACKGROUND_RECOVERY=1`. It transfers one authorized public video,
uses H.264/AAC MP4, the native media processor and a synthetic 1–2 second SponsorBlock removal,
injects a delayed execution grant during the edit, then verifies completed media
and reuse of the verified base assembly before terminal cleanup. The production scheduler
is exercised and its admission status recorded. Grant timing is injected; this does not
prove OS background admission, physical lock-screen completion or live segment lookup.

`IllucetUITests/BackgroundDownloadUITests/testAuthorizedVideoCompletesWithoutReopening`
is a separate, explicit simulator-only live proof. In the UI runner's `.xctestrun`
EnvironmentVariables set `ILLUCET_BACKGROUND_LIVE=1`, the enabled
`ILLUCET_AUTHORIZED_LIVE_TEST_CONFIG_PATH`, `ILLUCET_BACKGROUND_APP_STATE_PATH` to the
installed app's `Library/Application Support/Illucet/IllucetState.json`, and
`ILLUCET_BACKGROUND_RECEIPT_PATH` to a temporary JSON output. Resolve the simulator
container after installation; Xcode can relocate it when replacing the test host.
Use normal app state with no unfinished jobs, retries off and download/review pages
enabled. The test launches without fixture mode, selects exact source 18 for video
and audio, presses Home while the job is running, and reads persisted completion
without reactivation. It records state/byte observations and requires a nonempty
regular output. Probe that file for audio/video separately. No execution grant is
injected; report its OS/runtime separately from the recovery test above.
The companion `testAuthorizedVideoCompletesWhenBackgroundedDuringPreparation`
presses Home earlier, while the job is still preparing. Both use the same live
opt-in variables and emit the actual stage/retry count. Production reserves UIKit's
short finishing allowance while foregrounded; it ends synchronously on expiration,
on job teardown or when a real continued-processing grant takes over. This is
separate from OS-controlled native transfers and from an extended processing grant.

## Download timing

`Scripts/benchmark-ytdlp.py` compares an authorized native-download log with upstream yt-dlp. Keep logs and measurements outside the repository. Run public comparisons separately with the live flags. Simulator timing does not establish device performance.

## Dependency update

`Config/Dependencies.sh` pins wheel filenames and SHA-256 digests. Runtime and
package version strings can differ for yt-dlp nightlies; retain both exact pins.
Verify release metadata at official upstream/PyPI sources, refresh the three
pure-Python packages with `Scripts/fetch-stage0-dependencies.sh --python-packages-only`,
then run `python3 Scripts/sync-dependency-versions.py`. Run static checks, simulator
regressions and the real-download gate. The private EJS provider seam must pass
its contract tests; never loosen the version/proof checks to make an update pass.

## In-app updater verification

### Reproducible build profiles

`Config/Dependencies.sh` records a `stable`, `nightly`, or `pinned` extractor build
profile. Every profile selects an exact release, never a moving `latest` alias.
Stable requires `YYYY.MM.DD`; Nightly requires `YYYY.MM.DD.BUILD`; Pinned accepts
either. The current bundled Nightly is pinned to `2026.12.22.232701`.

Preview a complete config without changing files:

```sh
python3 Scripts/select-extractor-profile.py --profile nightly --version 2026.12.22.232701
```

Use `--profile stable` or `--profile nightly` with an explicit matching release to
prepare another build. The selector checks version-specific official [PyPI metadata](https://docs.pypi.org/api/json/),
universal-wheel identity, SHA-256, Python compatibility and yt-dlp's exact EJS/certifi
requirements. Unsupported metadata fails before any config write. It does not
download or execute package code, and it preserves native-runtime pins.

To apply a reviewed selection, add `--apply`, then run:

```sh
Scripts/fetch-stage0-dependencies.sh --python-packages-only
python3 Scripts/sync-dependency-versions.py
Scripts/verify.sh static
```

The config, package bundle and generated expectations must agree before building.
An alternate profile still needs simulator/provider and authorized live-download
verification before release; metadata acceptance alone is not runtime proof.
Commit the config and generated expectations together. Native upgrades require a
separate rebuild. Settings shows the running profile independently of the selected
update channel; a staged install or reset changes that label only after activation.

### Live updater check

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<simulator-uuid> ILLUCET_UPDATER_CHANNEL=Master Scripts/verify.sh updater-live
```

This explicit network test stages the selected official release in an isolated
store, activates it in a new runtime, downloads a public video with audio and
restores the bundle. It uses the public Blender Big Buck Bunny sample by default
or the standard video from an explicitly enabled `ILLUCET_AUTHORIZED_LIVE_TEST_CONFIG_PATH`.
The default test channel is Nightly, which needs a newer official release than
the bundled build to exercise installation. Set `ILLUCET_UPDATER_CHANNEL` to
`Master` or `Stable` to test a channel switch. The script requires one executed,
passing test.

For a controlled channel comparison, also set `ILLUCET_UPDATER_COMPARE_BUNDLED=1`.
It first downloads with the bundle, then repeats with the installed release using
the same configuration and locked format IDs. Both downloads must pass; the
installed runtime is restored even after a media failure. Receipts include only
format IDs, transport names and typed errors, never signed media descriptors.
Optionally set `ILLUCET_UPDATER_TEST_FORMATS` to one video format ID or a
comma-separated video-only,audio-only pair from that same authorized video's
inventory. Both runtimes must offer those exact identities; unavailable formats
fail the test instead of silently choosing another source. Provider receipts
record only challenge counts and typed failure counts. A single video-only ID
deliberately tests video-only output and requires zero audio streams in the result.

The native transport honors yt-dlp's optional `available_at` timestamp. It is an
absolute per-format not-before deadline, independent of URL expiry. Preserve it
through the single-use extraction cache; do not replace it with a fixed sleep or
wait inside Python. Background URLSession tasks use `earliestBeginDate`; foreground,
DASH preparation and HLS manifest requests use cancellable Swift waits. Invalid
timestamps or deferrals over ten minutes fail before a media request. Native
snapshots expose the scheduling time to liveness, which excludes deliberate waits.
Diagnostics report bounded relative wait seconds without storing the signed URL.

## Local signing

See [Signing](Signing.md). Keep credentials and profiles in ignored local configuration.

## Evidence

Keep build logs, raw test captures, xcresult bundles and device receipts outside the repository. Only include reviewed guest screenshots selected for publication in `docs/screenshots`. Report the source revision, executed test counts, runtime and outcome. Label unrun physical and live checks explicitly.

Before publishing, run `Scripts/verify-public-package.py --source` and scan every distributed payload. A private `--forbid-file` can add owner-specific identifiers without committing those identifiers. Inspect retained imagery separately. Upstream attribution is public provenance, not personal application data.

## Sharing and creator verification

Run `IllucetUITests/SharingAndCreatorUITests` for clipboard consent, collection search, bulk
History controls and Shortcuts settings. `ShortcutDownloadTests` covers durable
admission, cancellation, preference migration, draft preservation and request identity.
The Debug-only `--shared-link-proof` screen remains a synthetic system share-sheet
source for manual Shortcut checks; it does not request remote media. `BandwidthTransportTests` uses an in-process local HTTP fixture to
measure actual URLSession throttling; charging admission uses injected power state.

With explicit authorization, `Scripts/verify.sh part13-live` fetches at most three
public entries per NASA uploads/Shorts and SpaceX completed-streams tab, then
downloads one available public NASA Short with all five metadata sidecars. It is
separate from offline regression and requires exactly one executed passing live test.

Shortcut requests and legacy saved links retain the App Group
`group.$(ILLUCET_BUNDLE_ID)`; device profiles must still authorize it.
Settings → Sharing & Shortcuts opens the signed bundled file directly in Add Shortcut. The two-action
wrapper in `Shortcuts/` extracts URLs and invokes `DownloadSharedLinkIntent`, with
Open When Run disabled. All behavior and download choices live in Illucet.
The legacy Open shared link intent remains compatible. The old Share extension
is no longer built or embedded.

To regenerate the distributable from the readable prototype:

```sh
python3 - <<'PY'
import pathlib, plistlib
source = pathlib.Path('Shortcuts/Download with Illucet.plist')
pathlib.Path('/tmp/Illucet-unsigned.shortcut').write_bytes(plistlib.dumps(plistlib.loads(source.read_bytes()), fmt=plistlib.FMT_BINARY))
PY
shortcuts sign --mode anyone --input /tmp/Illucet-unsigned.shortcut \
  --output '/tmp/Download with Illucet.shortcut'
```

Verify Add Shortcut on iOS with Illucet installed after replacing the bundled file.
The wrapper uses download-arrow glyph 61956 (`arrow.down`), verified against the
system's workflow icon mapping. Existing imported shortcuts require re-importing
to receive the new icon. The Mac can sign the iOS action even though it displays Unknown Action there.
The wrapper targets `com.local.illucet`; builds with a different bundle identifier
need a matching wrapper. Do not change signing just to satisfy this test.
Live execution needs separate opt-in; offline admission fixtures prove queue
ownership, not actual OS background scheduling.

`RefinementUITests/testInstalledShortcutQueuesSystemShare` checks the installed
Shortcut through the system Share Sheet with fixture media on an iOS 27 iPhone
simulator. Install the bundled Shortcut first and set
`TEST_RUNNER_ILLUCET_SYSTEM_SHORTCUT_SMOKE=1` for that isolated test. It completes
Apple's data-sharing prompt and verifies a persisted job waiting for charging.

## Identity checks

Run `Scripts/verify.sh static` for identity, source-structure and Python checks.
`python3 Scripts/verify-branding.py --forbid <retired-name>` also scans current
tracked/untracked files and filenames case-insensitively; `--bundle <app-path>`
extends the scan to a packaged app. Git history and ignored build products are
outside the current-source scan.

`Scripts/package-runtime-dependencies.sh <absolute-output-directory>` packages the
currently verified runtimes with the names expected by CI and emits a SHA-256 file.
The signed, team-independent Shortcut is bundled as an app resource; no external installation link
is needed. Sign its editable plist with `shortcuts sign` after converting to a
binary `.shortcut` file; signing requires the normal Shortcuts system service.

## Release publication

Version tags must match the app version. The unsigned-IPA workflow builds and tests
before staging the release assets in a draft. It publishes only after verifying
all uploaded files. Publication is serialized per tag. Each build attempt has its own artifact; the
publish job uses the exact artifact ID from its successful build job. A retry verifies an existing
published release against its own checksum manifest without replacing its files;
separate builds of the same source may have different archive hashes.
An interrupted draft resumes only if its existing files match the supplied artifacts.
Conflicts or incomplete published releases stop for review.

Keep user-facing notes in `docs/releases/VERSION.md`. Publication uses that file
for the matching tag, with the generic installation notes as a fallback.

Publication also generates `illucet-source.json` for SideStore and AltStore Classic
from the verified unsigned IPA and the release notes. The feed records the app
and extension privacy declarations, version, minimum OS, size and SHA-256.
From 1.6.0 onward, the shared listing shows only public versions, including for
older downloads. Validate the internal build number in the IPA and omit
`buildVersion` from the feed. Each public update needs its own version number.
The IPA link inside the feed names the exact tag. The public URL in the README
follows GitHub's latest release, so each verified release updates the feed at the
same URL. Keep dependency-only runtime releases out of GitHub's latest slot.

Use `docs/releases/VERSION.json` for short store copy, device-specific screenshot names and pinned earlier versions. Check the size and SHA-256 of each previous IPA against the existing public asset. The publisher reads PNG dimensions from `docs/screenshots/MAJOR.MINOR`, links to the release tag and places the new version first. It verifies the uploaded source before marking the app release as latest.

For a read-only check, use `python3 Scripts/publish-release.py --repo OWNER/REPO
--tag vVERSION --expected-sha COMMIT --verify-existing`, with the full commit SHA
that the release tag should reference. The helper never edits a release in this mode.
Run `python3 Scripts/tests/test_publish_release.py` for offline publication tests.
