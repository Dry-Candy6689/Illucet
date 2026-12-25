<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Design/Brand/Illucet-Dark.png">
  <img src="Design/Brand/Illucet-Light.png" alt="Illucet app icon" width="96" height="96">
</picture>

# Illucet

Download media on iPhone and iPad, watch YouTube in **Illucet Flow** and share large videos by link.

**[Download 1.5.0](https://github.com/Dry-Candy6689/Illucet/releases/download/v1.5.0/Illucet.ipa)** · [What's new and checksums](https://github.com/Dry-Candy6689/Illucet/releases/tag/v1.5.0) · [Previous version 1.1.0](https://github.com/Dry-Candy6689/Illucet/releases/download/v1.1.0/Illucet.ipa)

Requires iOS or iPadOS 26 or later. Both IPAs are unsigned. [Signing and installation](docs/Signing.md)

## Add to SideStore or AltStore Classic

Open **Sources → +** in either store and paste this [source URL](https://github.com/Dry-Candy6689/Illucet/releases/latest/download/illucet-source.json).

```text
https://github.com/Dry-Candy6689/Illucet/releases/latest/download/illucet-source.json
```

Already using the source? Refresh it to get the update.

<p>
  <a href="docs/screenshots/1.5/iphone-download.png"><img src="docs/screenshots/1.5/iphone-download.png" alt="Download a link or import a list" width="24%"></a>
  <a href="docs/screenshots/1.5/iphone-flow.png"><img src="docs/screenshots/1.5/iphone-flow.png" alt="Flow home feed with an inline preview and captions" width="24%"></a>
  <a href="docs/screenshots/1.5/iphone-player.png"><img src="docs/screenshots/1.5/iphone-player.png" alt="Flow player with the channel, comments and recommendations" width="24%"></a>
  <a href="docs/screenshots/1.5/iphone-upload.png"><img src="docs/screenshots/1.5/iphone-upload.png" alt="Upload a video from Photos or Files with Unlisted selected" width="24%"></a>
</p>

## Download

Save videos, audio, subtitles and images to Illucet, Files or Photos. Queue a list of links, trim a clip or convert a file. Processing happens on your device.

## Illucet Flow

Watch YouTube videos and Shorts, read comments and save videos offline. No account needed.

[Sign in](docs/YouTube.md) for subscriptions and YouTube playlists. You can also give Flow permission to like videos and post comments. You’ll need a Google Cloud project, and account features use its API quota.

Flow has its own recommendations. History and the queue stay on your device. [See Flow on iPad](docs/YouTube.md#youtube-accounts)

## Upload

I added Upload so I could share recordings that were too big for Discord’s free attachment limit. Upload to your YouTube channel and send the link.

Videos default to **Unlisted**. [Anyone with the link can watch and reshare it](https://support.google.com/youtube/answer/157177).

Download, Flow and Upload have separate sign-ins.

<details>
<summary>Build from source</summary>

Requires Xcode 27, XcodeGen and iOS/iPadOS 26 or later.

```sh
git clone https://github.com/Dry-Candy6689/Illucet.git
cd Illucet
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer Scripts/restore-runtime-dependencies.sh
xcodegen generate
```

Open `IllucetApp.xcodeproj`. Select your own signing team for device builds.
See [build instructions](docs/BuildFromScratch.md) for prerequisites and building runtimes from source.

</details>

[Development & tests](docs/Development.md) · [Architecture](docs/Architecture.md) · [Known limitations](docs/KnownLimitations.md) · [Contributing](CONTRIBUTING.md)

## License

Illucet's original code is [GPL-3.0](LICENSE). [Third-party notices](docs/Licenses.md) cover bundled components and artwork.
