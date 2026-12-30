<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Design/Brand/Illucet-Dark.png">
  <img src="Design/Brand/Illucet-Light.png" alt="Illucet app icon" width="96" height="96">
</picture>

# Illucet

Download media on iPhone and iPad, watch YouTube in **Illucet Flow** and share large videos by link.

**[Download 1.6.1](https://github.com/Dry-Candy6689/Illucet/releases/download/v1.6.1/Illucet.ipa)** · [What's new and checksums](https://github.com/Dry-Candy6689/Illucet/releases/tag/v1.6.1) · [1.1.0 without Flow](https://github.com/Dry-Candy6689/Illucet/releases/download/v1.1.0/Illucet.ipa)

Requires iOS or iPadOS 26 or later. Both IPAs are unsigned. [Signing and installation](docs/Signing.md)

## Add to SideStore or AltStore Classic

Open **Sources → +** in either store and paste this [source URL](https://github.com/Dry-Candy6689/Illucet/releases/latest/download/illucet-source.json).

```text
https://github.com/Dry-Candy6689/Illucet/releases/latest/download/illucet-source.json
```

Refresh an existing source to update. In 1.6, press and hold the Illucet icon and choose **Save history and preferences** to back up your settings and Flow history before reinstalling.

<p>
  <a href="docs/screenshots/1.6/iphone-download.png"><img src="docs/screenshots/1.6/iphone-download.png" alt="Download a link or import a list" width="24%"></a>
  <a href="docs/screenshots/1.6/iphone-flow.png"><img src="docs/screenshots/1.6/iphone-flow.png" alt="Flow home feed with video thumbnails, channel details and quick actions" width="24%"></a>
  <a href="docs/screenshots/1.6/iphone-player.png"><img src="docs/screenshots/1.6/iphone-player.png" alt="Flow player with the channel, comments and recommendations" width="24%"></a>
  <a href="docs/screenshots/1.6/iphone-upload.png"><img src="docs/screenshots/1.6/iphone-upload.png" alt="Upload a video from Photos or Files" width="24%"></a>
</p>

## Download

Save videos, audio, subtitles and images to Illucet, Files or Photos. Queue a list of links, trim a clip, convert a file or embed the thumbnail as cover art in an audio file. Processing happens on your device.

## Illucet Flow

Watch videos and Shorts, read comments and save videos offline without an account. Pinch to zoom up to 8× or swipe down to keep watching while you browse. Manage offline videos in **You → Downloads**.

Open **Flow → You → Accounts** to choose [how you connect](docs/YouTube.md). Use either connection or both.

- **YouTubeKit** brings your YouTube Home and Shorts recommendations into Flow. Signed-in search and watch progress sync start on and can be switched off separately. This unofficial option needs no Google Cloud project.
- **Google** connects subscriptions and playlists. Enable **Allow YouTube actions** to like, comment, subscribe, edit playlists and upload. This option uses your Google Cloud project and its API quota.

Guest and Google-only viewers keep Flow’s local feed. [See Flow on iPad](docs/YouTube.md#youtube-accounts)

## Upload

Share a large video by uploading it to your YouTube channel and sending the link.

Videos default to **Unlisted**. [Anyone with the link can watch and reshare it](https://support.google.com/youtube/answer/157177).

Open **Settings → YouTube Upload** or turn on **Show Upload button** in Flow’s Feed settings. Upload can use Flow’s Google account when YouTube actions are enabled. To publish to another channel, open **Upload → Settings → Accounts → Use a different channel**.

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
