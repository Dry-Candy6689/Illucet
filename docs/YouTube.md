# Illucet Flow and YouTube uploads

Tap **Flow** on iPhone or **Open Flow** on iPad to switch from the downloader to a video feed. Start with a search, paste a YouTube link or open a Short. **You** holds your library, history and the gear for Flow settings. **Exit** returns to Download.

<p>
  <a href="screenshots/1.5/ipad-flow.png"><img src="screenshots/1.5/ipad-flow.png" alt="Illucet Flow on iPad with a three-column home feed and a horizontal Shorts shelf" width="49%"></a>
  <a href="screenshots/1.5/ipad-player.png"><img src="screenshots/1.5/ipad-player.png" alt="Big Buck Bunny playing beside the recommendations column on iPad" width="49%"></a>
</p>

## Do I need to sign in?

**Start as a guest** for public videos and Shorts. You can read comments, build a local queue, save playlists, download for offline viewing and resume from your last position without creating a Google Cloud project.

| Feature | Guest | Signed in to Flow |
| --- | --- | --- |
| Home | Public topics and optional recommendations from your local history | Same controls, plus the option to mix in subscriptions |
| Library | Bookmarks, local playlists and downloaded files | Also shows your YouTube playlists and liked videos |
| History | Saved on this device under Guest | A separate local history for each connected channel |
| Video actions | Read public comments and replies | With **Allow YouTube actions**, you can also subscribe, rate, add to a YouTube playlist and post a top-level comment |

**What changes when I connect?** Google can associate signed-in requests with your channel. The initial permission lets Flow read account data such as private playlists. Enabling actions asks for broader access. A public comment appears under your channel name. Signing in alone never posts, rates, subscribes or uploads.

Setup takes a few minutes. Account features use your [Google project's quota](https://developers.google.com/youtube/data/guides/quota_and_compliance_audits) and may need a fresh sign-in if access expires or is revoked. A personal project only works for the Google account that created it. Re-signing Illucet with a different bundle ID may require a new iOS client.

Flow builds its own feed. Your YouTube Home ranking and playback positions do not transfer. **Not interested**, **Don’t recommend channel** and your play queue stay local. Even as a guest, browsing sends requests to YouTube. Turning off search suggestions stops Flow sending a partial query as you type.

## Choose a connection

**Download** stays in the middle of the main bar. Open **Queue** at the top right for active jobs, archives and controls. The Download badge shows queue activity. **History** holds saved downloads. **Flow → You → History** holds videos you watched.

Illucet has three separate sign-ins. You can use different accounts or the same account three times. Sign in for downloads and uploads under **Settings → Connections**. In **Flow**, tap the profile picture (**You**) and choose **Accounts**. Public downloads and Flow also work as a guest.

| Connection | What Illucet uses it for |
| --- | --- |
| Download accounts | Site-specific browser sessions or imported cookies, according to your selected access policy. |
| YouTube Upload | Send videos to one channel and read the channel and upload status to verify results. |
| Illucet Flow | Read your channel profile, subscriptions, ratings and playlists. Optionally enable changes to your account. |

### Connect Upload or Flow

Public videos, search, comments and local history work as a guest. Download sign-in creates a website session for the downloader. Flow uses Google's permission screen to connect subscriptions and playlists. Upload asks for permission to send videos and check their status.

Open **Flow → You → Sign in** or **Upload → Connect YouTube**. Setup and sign-in share one screen. The **iOS OAuth client ID** tells Google which app is asking. Flow and Upload can use the same client ID on the same installation, but each asks for its own permissions. With Personal mode, different Google accounts need their own clients.

1. Copy the displayed bundle ID. It comes from your installed app and can change when you re-sign it. Open [Personal mode](https://console.cloud.google.com/auth/overview/personal), choose a new personal project, select **iOS** and paste the bundle ID. Only the creating account can sign in. [Google explains the limits of Personal mode](https://support.google.com/cloud/answer/15544987).
2. Copy the generated client ID. Enable [YouTube Data API v3](https://console.cloud.google.com/apis/library/youtube.googleapis.com) in that project.
3. Paste the client ID ending in `.apps.googleusercontent.com` into Illucet and tap **Sign in with Google**. Approve the requested permissions and check the displayed channel.

Already using a standard project? Expand **Using an existing project?**. Open [Google Auth Platform](https://console.cloud.google.com/auth/overview), tap **Get started** if prompted, complete [Branding](https://console.cloud.google.com/auth/branding) and select an [Audience](https://console.cloud.google.com/auth/audience). Add yourself as a test user if required, create an [iOS client](https://console.cloud.google.com/auth/clients) with the displayed bundle ID, then continue from step 2.

An API key cannot authorize channel access. Keep client secrets, passwords, cookies and refresh tokens out of this field. Illucet opens a private system sign-in session and stores each grant separately in this device’s Keychain. A Google project may have quota, consent or test-user limits. Use **Reconnect this channel** to refresh access while preserving interrupted work. To switch channels, finish or cancel active work and disconnect first. Disconnecting requests revocation at Google, which may affect other grants for that same Google account and project. [Manage Google access](https://myaccount.google.com/connections) if needed.

## Share a video

I built Upload to share long recordings with friends when a file was too large for a free Discord attachment. Upload the recording once to your own YouTube channel, then paste the link into Discord or another chat. The recipient can watch it without installing Illucet.

**Check the audience first.** [Anyone with an unlisted link can forward it](https://support.google.com/youtube/answer/157177). If you need to restrict who can watch, choose **Private** and invite specific viewers through YouTube.

1. In **Upload**, choose the default visibility. Start with **Unlisted** for a Discord link.
2. Choose one movie from **Photos** or **Files**. You can also hold a movie in another app, switch to Illucet with another finger and release when the green plus appears. Illucet copies the movie and checks it locally.
3. Review the title, description, channel, audience and visibility. Confirm the upload. Only share videos you have permission to upload.
4. Once the transfer starts, you can switch apps or lock your phone. Return to **Upload** or tap the completion notification. Use **Copy link** or **Share** to send the short YouTube URL.

**Customize upload** shows the received file’s resolution, frame rate and color information when available. Choose a category such as Gaming and control embedding here or set defaults in Upload settings. Illucet sends the bytes provided by Photos, Files or the drag source unchanged. YouTube [processes playback quality](https://support.google.com/youtube/answer/71674) and [handles HDR separately](https://support.google.com/youtube/answer/7126552).

For a Discord preview, wait until YouTube finishes processing the video before posting. Illucet shows a warning if YouTube reports that embedding is disabled. Actual previews depend on YouTube and the receiving chat. Illucet requests no subscriber notifications for these uploads.

| Visibility | Access | Link in Illucet |
| --- | --- | --- |
| Unlisted | Anyone with the link can watch and reshare. | Shown after a matching YouTube receipt. |
| Public | The video can appear in search and on your channel. | Choose **Show share link**. Turning it off leaves the video public. |
| Private | Restricted to you and viewers invited through YouTube. | Hidden. |

If YouTube returns a different visibility, check the result in YouTube Studio. Illucet withholds the link. Pull down to refresh processing status. Removing a row deletes Illucet’s staged copy and local record. Your original and any video already on YouTube stay intact.

### Quick Upload

Open the sliders in Upload. Enable **Quick Upload** to send unlisted or private videos immediately on selection or drop. Illucet uses the file name as the title, a date if the name is unavailable, no description and the selected audience. Check the file name for personal information. Public videos always open review. Keep **Notify when away** enabled and allow notifications in iOS for completion alerts.

Keep Illucet open until sending starts, especially for cloud files. Swiping it away in the app switcher cancels the system transfer. Reopen **Upload** and tap **Resume** to check what YouTube received. An expired or ambiguous result requires checking YouTube Studio before starting over. See [background behavior](BackgroundBehavior.md#youtube-uploads).

## Find something to watch

Choose **Settings → App opening & clipboard → Start page** to start in Download, Upload or Flow. Tap the player with the diagonal arrow on iPhone or **Open Flow** on iPad. The feed header reads **Illucet Flow**, shortened to **Flow** when space is tight. Reduce Motion replaces the zoom with a short fade.

- **Home** returns to the feed from a video or channel. On iPhone, it shows full-width videos and groups of four Shorts. A wide iPad shows three videos across with a sideways row of Shorts below the first row. Narrower windows fit two columns or switch to the phone layout. On first load, cards fill in as results arrive. Pull down for a new mix. The current feed remains available during refresh. Tap **Flow ⌄** for **For you**, **Subscriptions**, **Recent**, **Saved**, **Playlists** or a topic. Use the magnifying glass for a search or a video link.
- **Shorts** opens a vertical feed. Swipe between clips or drag the progress bar to seek. Swiping back stops at the Short you opened. Shorts pause in the background. Turning off **Show Shorts** hides this button and the shelves in Home.
- **You** uses the connected channel’s picture when available. The gear in the upper right opens Flow settings. Tap **History** to search by title, creator or handle. Videos are grouped by day. The Music and Podcasts filters depend on available categories and titles. **Library** shows your saved videos, downloads, local playlists and queue. A connected channel can also show liked videos and its own playlists.
- **Exit** returns to Download and restores the main bar.

**For you** starts with rotating public topics. Flow settings let you choose topics, mix in subscribed channels, hide finished videos and turn off recommendations based on your history. **Not interested** hides a video here. **Don’t recommend channel** hides results with that channel ID. These choices stay in Illucet. Reset them from the same settings. YouTube doesn’t label every Short or provide an owner for every result.

Connected **Subscriptions** shows recent uploads from up to eight channels per page, sorted by publication date. **Load more** fetches more channels through the [subscriptions API](https://developers.google.com/youtube/data/reference/rest/v3/subscriptions/list). Google’s public API does not provide the YouTube [Home feed](https://developers.google.com/youtube/data/reference/rest/v3/activities/list) or [watch-history sync](https://developers.google.com/youtube/data/revision_history).

Tap **Search** to type a query or paste a YouTube video link and press Return. Select the sliders, check filters and go back to apply them. Creator matches can show a channel card, recent uploads and a row of Shorts. Search uses public results, so account-only results such as purchases may be unavailable.

**Flow → You → gear → Search** controls suggestions and local history separately. Suggestions send text as you type to Google. Up to 50 recent searches stay on this device for each Flow profile. Remove an entry with its × or clear the list in settings. Video links are excluded.

### Playback and discussion

<p>
  <a href="screenshots/1.5/iphone-flow.png"><img src="screenshots/1.5/iphone-flow.png" alt="A muted inline preview with captions" width="31%"></a>
  <a href="screenshots/1.5/iphone-player.png"><img src="screenshots/1.5/iphone-player.png" alt="The video page with playback controls and comments" width="31%"></a>
  <a href="screenshots/1.5/iphone-shorts.png"><img src="screenshots/1.5/iphone-shorts.png" alt="Vertical Shorts with controls along the right edge" width="31%"></a>
</p>

**Play in feed** starts a muted preview when you stop scrolling on a supported video. Tap the speaker for sound or **CC** for captions. A dimmed CC means no selectable track is available. Drag the bottom edge to seek. Tap the picture or title to continue at that point using the already buffered preview when available. After ten seconds of preview playback, tap **Start over** during the first two seconds in the player to play from the beginning. If a video can’t preview, its thumbnail stays put and the next visible video can play.

Previews default to unmetered Wi-Fi or Ethernet, stop in Low Power or Low Data Mode and don’t add videos to Recent. Choose **Off** or allow cellular in **Flow → You → gear → Play in feed**. Swipe vertically between Shorts.

**Resume from history** starts videos and previews at the last saved position. The thin line under a thumbnail shows progress on Home, in recommendations, on channels and in History. A finished video starts over. Illucet ignores the first five seconds when resuming.

Videos open on the regular page by default. In a wide iPad window, recommendations scroll separately on the right. Tap the comment preview to read the discussion there. Returning from another app keeps the current layout. You can swipe up to expand or down to dock a native video even while it loads.

**Prepare visible videos on Wi-Fi** is on by default under **Flow → You → gear → Previews**. When scrolling stops, Flow can ask YouTube for playback links for up to two visible videos, or three in a three-column grid, even with previews off. This uses unmetered Wi-Fi or Ethernet and pauses in Low Power or Low Data Mode. Preparing a video adds nothing to History.

Flow can reuse playback information for up to three eligible videos for 90 seconds in memory. Leaving Flow or putting Illucet in the background clears it. For playback without a network connection, open a saved file from **Downloads**.

Tap a video to show or hide controls. They fade while it plays. Double-tap a side to jump, or press and hold for 2× and release to restore your speed. Tap the chapter beside the time to browse chapters. Previous and next switch videos. The gear shows the current playback dimensions when available. For adaptive movies with multiple compatible sizes, choose **Maximum quality** or **Auto**. The network may require a lower resolution. For a supported movie, swipe up over the picture to enter full screen and pull down over the title to return to the video page. The down arrow, another downward swipe or Home docks the video when Picture in Picture is on. Drag it to any edge of the window, tap to expand or use **×** to stop it.

Illucet plays eligible public or unlisted videos and Shorts directly. Adaptive quality depends on the available streams and network. Adaptive previews request up to 480p. Full movies use Auto or a selected size from the stream, including 1440p and 2160p when available. These choices do not affect download quality. When native playback is unavailable, Illucet tries YouTube’s embedded player. That player has its own controls. Tap the top gear and **Back to Illucet player** to retry native playback. A downward swipe tries to dock using the native player when available. Embedding, location, age and sign-in restrictions still apply.

On a Short, tap the picture to pause or resume. Hold the upper half to speed up. Hold the lower half or tap the title to open the description. In landscape on iPad, a compact panel opens beside the full-height picture. Tap **×** to close it or swipe down on the portrait sheet. Swipe right from the left edge to return.

Tap **…** for sound, available captions and audio tracks, speed, quality limits on adaptive streams, and Autoscroll. **Clear screen** hides the controls until your next tap. **Customize buttons** opens the same layout preferences as **Flow → You → gear → Shorts controls**. Hidden buttons leave no gaps.

To keep the hold speed, hold and slide down, then release. Repeat to unlock and return to your previous speed. Slide back up before releasing to cancel either gesture. Picking a speed in the player also unlocks it.

Open **Flow → You → gear** to customize playback.

- **Speed and playback** has separate defaults for videos and Shorts (both 1×) and a shared hold speed (2×). Player selections and locks carry over to the next video of the same type until Illucet quits. They leave the saved defaults alone. Turn off the lock gesture or just its messages. Choose a **Double tap** interval of 5, 10, 15 or 30 seconds, resume from history and whether Shorts stop, replay or advance.
- **Autoplay** in full screen controls the current queue or playlist. Without a list it controls suggested videos, initially off. These choices are independent. Autoplay never continues from the end of a list into suggestions.
- Captions start off in Illucet. Set long-video captions in **Speed and playback**, feed captions in **Previews** and Short captions in **Shorts controls**. A **CC** tap affects just that video. **Turn on at zero device volume** temporarily enables available captions in all three native players. The CC button fills while captions are on. Raising the volume restores the usual setting. If you tap CC yourself, that choice wins for the rest of this video, even at zero volume. Muting a preview alone doesn’t trigger it. The embedded player manages its own caption controls.
- **Seek bar** previews the track color, thickness, chapter breaks and dot size. Set the dot to zero to hide it. The touch area stays the same.
- **Full screen and gestures** lets you turn on **Open videos in full screen** and optionally keep the Flow bar when a video opens automatically. A manual swipe or tap into full screen always hides the bar. You can hide the title and channel, just the **More videos** button, or everything except previous, play/pause and next. Two-finger play/pause starts off.
- **Picture in Picture and audio** controls the movable player and automatic system Picture in Picture. Returning to Illucet brings automatic playback back into the app. A window you open manually stays open. Enable **Keep playing audio when locked** to listen without a visible picture. These options apply to long videos in Illucet’s native player. iOS controls system Picture in Picture availability.
- **Take a break** starts off. Choose a limit from 15 minutes to six hours, initially three hours. The reminder lets you stop, continue, finish without recommendations or turn off reminders until tomorrow. **Hide recommendations** keeps the current video playing and stops automatic advances. Tap **Show recommendations** under the comments to undo it. Pauses, previews and screen-off listening are excluded. Fully closing Illucet resets the viewing timer.
- **SponsorBlock** starts off. Enabling it sends the first four characters of a video ID hash to [SponsorBlock](https://sponsor.ajay.app/). Choose colors and actions for nine [categories](https://wiki.sponsor.ajay.app/w/Types). **Off** hides a category. **Mark** adds a colored marker and a jump target. **Ask** offers a skip button. **Skip** jumps automatically with Undo. Only sponsors skip by default. Highlights mark a single point. Playback alone never edits a download.
- **Feed layout** controls dates and views, video action buttons and Up next. The three-dot menu remains available.

Tap **Comments** to read public threads and expand available replies. Choose **Top** or **Newest** under the heading to request that order from YouTube. On a Short, scrolling through comments stays on that video. Swipe down on the header to dismiss. Illucet requests up to 24 comments and replies at first and up to 60 when expanded. Comments stay in memory. Tap **Sign in to comment** and enable **Allow YouTube actions** to write a top-level comment. Check the channel and tap **Post** to publish it publicly. Use YouTube to post a reply.

Tap a creator picture to open their channel. Available sections include Home, Videos, Shorts, Playlists and Posts. Tap **more** for the description and links. Sorting choices depend on the channel. Open YouTube to vote on a poll or reply to a post.

### Save, queue or download

- **Saved videos** holds bookmarks in **You**. **Library → Downloads** lists local files. You can also tap the airplane on Home to browse and play these files without connecting to YouTube. **Feed layout → Show offline button** hides or shows this shortcut. The airplane opens a local view and leaves the device’s network settings alone. Videos saved only in Photos are available in Photos.
- **Play next** puts a video first in the local queue. That item then shows **Up next**. On wide iPads the queue sits above recommendations, which exclude queued videos. Items leave the queue when playback starts. **Autoplay queue and playlists** controls automatic advancement. Queue buffering has separate switches for unmetered Wi-Fi and cellular. Cellular buffering starts off. **Buffer Shorts and suggestions on Wi-Fi** can prepare one suggestion or playlist item when the queue is empty. In the vertical feed, **Shorts ahead** limits how many clip starts to prepare. Flow starts with one and can prepare up to three when delivery is fast enough. This uses data before playback and pauses in Low Power and Low Data Mode. For quick back-swipes, Flow also keeps the previous native Short paused in memory for up to two minutes. Leaving Shorts or backgrounding releases it.
- **Download** uses the downloader’s website account and starts with MP4 up to 1080p. In **Flow → You → gear → Download defaults**, choose quality and format, or follow the main Download settings. Source availability, permissions and storage limits still apply. **Remove skipped segments** starts off even when the main Download settings enable SponsorBlock. Enabling it cuts only categories set to **Skip** in Flow. Cutting adds processing time.
- **Offline downloads** controls what accompanies new Flow downloads. Illucet saves the title, channel, available video likes and upload date. The original thumbnail and description are optional. By default it saves up to 25 top comments and three replies per thread with likes. Choose up to 100 comments and five replies each, or zero to skip either. These are snapshots without comment timestamps or a Newest tab. Extras finish separately and can be missing if the connection ends. Removing the history entry removes its extras.
- **Show estimated dislikes** is off by default. When enabled, the estimated counts appear under the player. Opening a video or starting a new Flow download can send its ID, including an unlisted ID, to [Return YouTube Dislike](https://returnyoutubedislike.com/docs/fetching). Browsing thumbnails and playing feed previews never requests estimates. Playback of downloaded files only reads saved counts. This service receives no votes from Illucet.

### Account actions

Flow starts with read access. Enable **Allow YouTube actions** and grant access with Google to [subscribe](https://developers.google.com/youtube/data/reference/rest/v3/subscriptions/insert), rate a video or [add to a YouTube playlist](https://developers.google.com/youtube/data/reference/rest/v3/playlistItems/insert). Connecting never applies a pending action. Tap again after connecting. Google records a [personal rating](https://developers.google.com/youtube/data/reference/rest/v3/videos/rate) without changing the public count. The playlist confirmation matters if other people can see the playlist.

### History and backups

**History** stores one entry per video until you remove it or delete the app. Guest and each connected Flow channel have separate histories on this device. Connecting a channel leaves Guest history alone. Disconnect to return to Guest or reconnect the same channel to restore its local positions. Search spans all entries. **Hide finished videos** starts on for Home and Shorts. You can still find those videos through Search, History and Subscriptions.

In **Flow → You → gear → History**, turn off **Remember watched videos** to pause recording across profiles. Clearing history affects only the current profile.

- **Export history** saves the current profile's video IDs, titles, public creator details, watch dates, completions and positions in a separate JSON file. Anyone with the file can read it. Keep it somewhere private. Illucet’s main preferences export excludes this history.
- **Import history** opens Files. Pick the destination profile in Flow before importing. Check the count, save date and profile before confirming. The newer position wins if both histories contain a video. Existing entries remain. This reads Illucet Flow files up to 64 MB.

**Privacy.** Illucet sends search queries, video IDs and playback requests to YouTube. Flow uses an isolated, nonpersistent player session. [YouTube Terms of Service](https://www.youtube.com/t/terms) and [Google Privacy Policy](https://policies.google.com/privacy) apply.
