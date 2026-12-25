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

Add the source, find **Illucet** and tap **Free**. Already added it? Refresh your sources and install the update. The URL stays the same across releases. Your store signs the app with your Apple account.

## Inside Illucet

<p>
  <a href="docs/screenshots/1.5/iphone-download.png"><img src="docs/screenshots/1.5/iphone-download.png" alt="Download a link or import a list" width="24%"></a>
  <a href="docs/screenshots/1.5/iphone-flow.png"><img src="docs/screenshots/1.5/iphone-flow.png" alt="Flow home feed with an inline preview and captions" width="24%"></a>
  <a href="docs/screenshots/1.5/iphone-player.png"><img src="docs/screenshots/1.5/iphone-player.png" alt="Flow player with the channel, comments and recommendations" width="24%"></a>
  <a href="docs/screenshots/1.5/iphone-upload.png"><img src="docs/screenshots/1.5/iphone-upload.png" alt="Upload a video from Photos or Files with Unlisted selected" width="24%"></a>
</p>

### Download

Paste a link, share it with the Illucet Shortcut or import a list. Save video, audio, subtitles, thumbnails and supported post images to Illucet, Files or Photos. Trim a clip, convert a file, choose chapters or remove selected SponsorBlock segments. Open **Queue** at the top right for active jobs and **History** for completed downloads.

Transfers and processing run on your device with native transfers, optional aria2, yt-dlp, QuickJS and FFmpeg. Illucet needs no separate account or server. Background completion depends on [iOS execution limits](docs/BackgroundBehavior.md#shortcut-startup).

### Watch in Flow

Tap **Flow** on iPhone or **Open Flow** on iPad. The bottom bar changes to **Home**, **Shorts**, **You** and **Exit**. Tap **You → ⚙︎** for Flow settings. **Exit** takes you back to Download.

| How you use Flow | What you get |
| --- | --- |
| Guest | Search public videos, browse channels, watch Shorts, read comments, keep local playlists and resume where you stopped. No Google setup required. |
| Signed in | See your channel, subscriptions, ratings and YouTube playlists. Flow can mix subscriptions into your feed. Access starts read-only. |
| Signed in with **Allow YouTube actions** | Subscribe, rate videos, add to a YouTube playlist or post a public top-level comment when you choose. |

**Should I sign in?** Stay a guest if you only want to watch. Connecting takes a one-time Google Cloud setup, uses your project's API quota and gives Illucet access to the channel data you approve. You may need to reconnect. Flow builds its own feed. Watch history, resume positions, the play queue and recommendation feedback stay on this device, even when signed in.

[See Flow on iPad, compare permissions and set up Google access](docs/YouTube.md) · [Playback and offline downloads](docs/YouTube.md#save-queue-or-download)

### Share large videos

I built **Upload** because I wanted to share long recordings in Discord and other chats when the files were too large for a free attachment. Choose a video from Photos or Files, or drop it into Illucet. Review it, upload it to your YouTube channel and share the link.

**Unlisted** is the default. [Anyone with the link can watch and reshare it](https://support.google.com/youtube/answer/157177). Choose **Private** for a restricted audience. [Upload guide](docs/YouTube.md#share-a-video)

Download, Flow and Upload have separate sign-ins. You can use just the features you need. To choose which page opens at launch, go to **Settings → App opening & clipboard → Start page**.

## Build

Requires Xcode 27, XcodeGen and iOS/iPadOS 26 or later.

```sh
git clone https://github.com/Dry-Candy6689/Illucet.git
cd Illucet
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer Scripts/restore-runtime-dependencies.sh
xcodegen generate
```

Open `IllucetApp.xcodeproj`. Select your own signing team for device builds.
See [build instructions](docs/BuildFromScratch.md) for prerequisites and building runtimes from source.

[Development & tests](docs/Development.md) · [Architecture](docs/Architecture.md) · [Known limitations](docs/KnownLimitations.md) · [Contributing](CONTRIBUTING.md)

## License

Illucet's original code is [GPL-3.0](LICENSE). [Third-party notices](docs/Licenses.md) cover bundled components and artwork.
