# Build from source

Requires an Apple Silicon Mac, Xcode 27, XcodeGen, Python 3 and GitHub CLI. For native runtime builds, also install CMake, Ninja, pkgconf, Autoconf, Automake, GNU libtool and GnuPG. Allow at least 20 GiB for a complete native build.

```sh
brew install xcodegen gh cmake ninja pkgconf autoconf automake libtool gnupg
```

## Restore verified runtimes

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer Scripts/restore-runtime-dependencies.sh
xcodegen generate
```

`Config/RuntimeRelease.json` selects the build method. In `source` mode the script builds from the component pins without relying on an older release. If you already have the matching archive, set `ILLUCET_RUNTIME_ARCHIVE` to its absolute path on that command. The SHA-256 and member paths are checked before installation. Release configurations with a tag download the matching pinned asset.

Open `IllucetApp.xcodeproj` and select the Illucet scheme. See [Signing](Signing.md) for a device build.

## Rebuild every native component

Instead of restoring prebuilt runtimes:

```sh
Scripts/fetch-stage0-dependencies.sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer Scripts/build-python-ios.sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer Scripts/build-quickjs-ios.sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer Scripts/build-ffmpeg-ios.sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 Scripts/build-aria2-ios.py
python3 Scripts/image-dependencies.py --restore
xcodegen generate
```

The scripts verify pinned archives and FFmpeg's detached signature. Python uses the upstream Apple build scripts; exact support-package digests are recorded in `Vendor/PythonSourceDeps.sha256`. Native build work defaults to `/private/tmp/IllucetNativeBuild`, keeping personal home paths out of distributed binaries. Set `ILLUCET_NATIVE_WORKSPACE` to another neutral absolute directory if needed. Generated frameworks live in ignored `Vendor/Frameworks`.

The app uses a trimmed Python standard library: CPython's upstream test suites, their sample keys and the unused ensurepip bundle are excluded. Illucet's own tests remain in the source tree. The native packaging patch changes signing/file attributes only; the source patch and dependency pins are tracked.

The unsigned handoff compiles selected startup modules with the same pinned CPython version as the app. It builds and removes a temporary host interpreter, or you can reuse a matching interpreter from the iOS runtime build by exporting its path as `ILLUCET_STARTUP_PYTHON`. For an ordinary Xcode build, leave this setting empty for a smaller source-only build.

Xcode resolves the pinned [YouTubeKit](https://github.com/b5i/YouTubeKit) Swift package on the first build. Use the checked-in revision for reproducible app and simulator builds.

## Verify and package

```sh
Scripts/verify.sh static
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ILLUCET_SIMULATOR_ID=<uuid> Scripts/verify.sh simulator
Scripts/build-unsigned-handoff.sh /private/tmp/IllucetRelease
```

Discover simulator IDs with `xcrun simctl list devices available`. The handoff contains an unsigned device IPA, a simulator app, checksums, notices, signing help and local logs. Xcode uses ad hoc signing and a neutral App ID prefix for the simulator so Keychain works without embedding your team ID. The script checks its simulated entitlements and scans both packages. Public release assets include the IPA, notices, source inputs, checksums and the SideStore and AltStore Classic source.

See [Development](Development.md) for UI, live-download and Release guard invocations, and [Licenses](Licenses.md) for rebuilding linked components. Native media bytes can vary by toolchain; verify actual properties and record new checksums.

## Artwork and Shortcut

Committed app assets are ready to build. `Scripts/generate-app-icon.swift` deterministically exports the masters in `Design/Brand`; `Scripts/validate-app-icon.sh` checks the catalog. [Artwork provenance](IconArtwork.md) describes the variants.

The editable Shortcut is in `Shortcuts`. Convert its plist to a binary plist with the `.shortcut` extension, then use `shortcuts sign --mode anyone`. It targets the app bundle, without a developer-team binding. Verify Add Shortcut and actual intent execution after changing it.
