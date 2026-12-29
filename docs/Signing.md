# Signing and installation

The release IPA is unsigned. Use a sideloading tool with your own Apple account, or build and run from Xcode.

## SideStore and AltStore Classic

1. Set up [SideStore](https://docs.sidestore.io/) or [AltStore Classic](https://faq.altstore.io/altstore-classic) on an iPhone or iPad running iOS or iPadOS 26 or later.
2. In **Sources → +**, paste the [Illucet source URL](https://github.com/Dry-Candy6689/Illucet/releases/latest/download/illucet-source.json) below and add the source.
3. Open the Illucet listing and tap **Free**. The store downloads the unsigned IPA and uses your Apple account to sign it. Use the store to install updates as new releases become available and refresh signing when required.

```text
https://github.com/Dry-Candy6689/Illucet/releases/latest/download/illucet-source.json
```

If you already added this source, refresh it to see the update. To keep local data, update the existing install with the same signing account and bundle ID. Deleting the app removes its local data. Back up important files before changing signing setups. Hold the Illucet icon and choose **Save history and preferences** to export settings and Flow history to a file outside Illucet.

Manual downloads are available for [1.6.0](https://github.com/Dry-Candy6689/Illucet/releases/download/v1.6.0/Illucet.ipa) and [1.1.0 without Flow](https://github.com/Dry-Candy6689/Illucet/releases/download/v1.1.0/Illucet.ipa). Older builds may be unable to read data saved by a newer build.

The feed and IPA are public GitHub downloads. This source uses Classic sideloading. AltStore PAL uses a separate distribution format for notarized apps.

## Xcode and manual signing

For Xcode builds, select your team for Illucet and its Live Activity extension. The app uses `com.local.illucet`, the extension uses `com.local.illucet.activity` and incoming Shortcut links normally use `group.com.local.illucet`.

Store local overrides in the ignored `Config/DeveloperSigning.xcconfig` file.

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
CODE_SIGN_STYLE = Automatic
```

If the Personal Team profile omits App Groups, pass both `CODE_SIGN_ENTITLEMENTS=''` and `ILLUCET_SHARED_GROUP=''` to the local `xcodebuild` command. The app and its App Intents then use a private inbox in Application Support. Resolve pending links before switching inboxes. The two locations are independent.

`Base.xcconfig` includes the signing file optionally. Never commit signing identities, profiles or account credentials. If changing bundle identifiers, update the app, extension, App Group and Shortcut together.

A sideloading tool must sign the app, extension and nested Python frameworks in the appropriate order. Free-account entitlements, signing validity and background capabilities depend on the signing method. Trust, Developer Mode and permission prompts require action on the device.

The unsigned handoff uses the generic bundle ID. A sideloader can change it at signing time, so copy the ID shown in the installed app for Google OAuth. Sign-in credentials and Flow history live on the device. A developer-signed build can include signing metadata and provisioning profiles. Share only the verified unsigned IPA, and keep private device builds, logs, account exports and history files to yourself.
