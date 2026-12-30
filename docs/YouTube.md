# YouTube accounts

<p>
  <a href="screenshots/1.6/ipad-flow.png"><img src="screenshots/1.6/ipad-flow.png" alt="Illucet Flow on iPad with a two-column home feed and a horizontal Shorts shelf" width="49%"></a>
  <a href="screenshots/1.6/ipad-player.png"><img src="screenshots/1.6/ipad-player.png" alt="Big Buck Bunny playing beside the recommendations column on iPad" width="49%"></a>
</p>

**Flow works as a guest.** Choose either connection or both in **Flow → You → Accounts**. Expand **What each sign-in adds** for a quick comparison.

**Google** connects your channel, subscriptions and YouTube playlists. Access starts read-only. **Allow YouTube actions** lets you rate, subscribe, edit playlists, post public comments and upload videos. Use the clock in the comment box to insert the current playback time. Only **Post** sends it.

As a guest or with Google alone, Flow ranks videos and Shorts on your device using your interests and any connected subscriptions. With personalization on, Flow also mixes in public suggestions from videos you watch. These suggestions stay in memory for up to 15 minutes. YouTube’s personalized Home and watch history stay separate. Under a video, **All** mixes related videos with other topics. **Related** stays closer to the current video.

Tap the timer to switch between elapsed and remaining time. Tap the title for the description and video details while keeping the player in reach.

Swipe down on a full-length video to keep watching while you browse. You can switch to the YouTube player manually on a full-length video. It has its own controls and can minimize inside Flow. System Picture in Picture requires the Illucet player.

In **Flow → You → Settings**, search by name or description. Under **Player → Picture in Picture and audio**, turn on **Play audio in the background** and **Show on Lock Screen** for car or headphone controls while your phone is locked.

Shorts use Flow’s player. Replay prepares the beginning while you watch the end. Swipe up for another Short or right from the left edge to leave, even while loading. If a Short can’t play, you can open it in YouTube.

**Flow → You → Settings → History** has separate exports for watched videos and preferences. **Save preferences** can include your favorite topics and channel scores. Anyone with the file can see those interests. Each profile has its own history.

Choose up to four Home buttons in **Feed → Feed layout → Thumbnail shortcuts**. Hold a card for the full menu. **Save** remembers your playlist until you unsave, change accounts or quit. Hold **Save** to pick another playlist. A YouTube playlist can be visible to others.

**Download** saves a local copy. Tap the progress ring to cancel. In **You → Downloads**, tap **Edit** to reorder videos or remove several at once. Swipe right from the left edge to return to You. For older downloads shared with Illucet, **Remove from Flow** keeps the original file. The airplane button opens the offline feed. Autoplay follows your download order.

**Offline downloads** controls quality, format and SponsorBlock cuts. Flow keeps the title and available thumbnail. **Save description and comments** adds the description, up to 35 top comments and up to 5 replies per comment.

Shorts replay by default. Change **After a Short** in **Player → Speed and playback**. **Shorts controls** lets you add Download or enable **AirPods and media controls**. On supported AirPods, press twice for the next Short and three times to go back.

Use **You → Subscriptions** to find a channel. Some creators feature other channels on their **Home** tab. Tap a name to visit or **Subscribe** to follow it.

The bell lets you follow videos, public posts or both. Flow checks while open. Optional device notifications can also check for uploads when iOS allows a background refresh. The first check sets a baseline.

Flow keeps a small copy of your channel picture on this device so it appears offline. Signing out removes it.

When connected, turn on **Incognito** in **Flow → You → Accounts** to browse as a guest. Flow pauses account sync and saves no searches or watch history. The switch stays on after a restart. Tap **You → Leave Incognito** to return to your accounts. Temporary saves and the queue clear when you leave Incognito or quit the app. Downloads you choose to keep stay on the device. YouTube still receives requests for videos and searches.

## Playback

On unmetered Wi-Fi or Ethernet, Flow prepares the videos on screen first and then works outward. Turn on **Aggressive preloading** in **Player → Speed and playback** to keep more ready as you scroll. Tapping a video takes priority. Stalls, Low Power Mode, heat and memory pressure reduce preloading.

Guest, Google and YouTubeKit use the same player. Preparing a card sends a public stream request and can use extra data and battery. It does not add a view to Flow history or report watch progress to your account.

**Preload on cellular** is off by default. When enabled, Flow can prepare nearby Home videos and Shorts over mobile data. Low Data Mode disables this preloading. iOS chooses the network.

## YouTubeKit recommendations

Open **Flow → You → Accounts → Sign in with YouTubeKit**. Complete sign-in on Google’s page. Once YouTube opens, tap **Use feed**. Flow checks that it can load your recommendations before saving the connection. You can keep Google connected while you do this.

- **Home and Shorts** use YouTube’s recommendations. Pull down to refresh. Flow can rearrange repeated results without telling YouTube you skipped them.
- **Subscriptions** can come from either connection. With both connected, Google supplies the channel list, playlists and actions. YouTubeKit supplies subscription videos when the channels match. Check both channel names if you use more than one.
- **Search with my YouTube account** lets YouTube personalize and save submitted searches. Suggestions and filtered searches use guest access.
- **Sync watch progress with YouTube** can resume playback across apps. It requires **Remember watched videos**. Find partially watched videos under **Illucet Flow → Continue from YouTube**. Sync excludes previews, offline playback and old local history.

Search and progress sync default to on for new YouTubeKit connections. Change them independently in Accounts and History. Incognito uses neither connection. Disconnect YouTubeKit to return to the local feed and leave your Google connection intact.

YouTubeKit is unofficial and can stop working if YouTube changes. A Google Cloud client ID is only needed for the Google connection. Keep cookie files private. Anyone with a copy may be able to use your account.

## Connect Upload or Flow

Download uses its own website session. Upload uses Flow’s Google account when **Allow YouTube actions** is on. To override it, open the settings button at the top of Upload, then **Accounts → Use a different channel**. A separate Upload connection takes priority until you disconnect it. Check the channel shown before sending.

1. Open **Flow → You → Accounts** and tap ⓘ beside **Google account**, or open **Illucet Settings → YouTube Upload → Connect YouTube**. Copy the bundle ID shown there. It can change when you re-sign the app.
2. In [Google Cloud Personal mode](https://console.cloud.google.com/auth/overview/personal), create an **iOS** client with that bundle ID. [Personal mode](https://support.google.com/cloud/answer/15544987) works only for the account that created the project.
3. Enable [YouTube Data API v3](https://console.cloud.google.com/apis/library/youtube.googleapis.com) in the same project.
4. Paste the client ID ending in `.apps.googleusercontent.com` into Illucet. For likes, comments, subscription or playlist changes and uploads from Flow’s Google account, turn on **Allow YouTube actions** in Flow before choosing **Sign in with Google**. Flow asks once before a read-only sign-in and respects the permissions Google grants. If you already connected read-only, turn on the switch, tap **Sign in with Google** and approve the change with the same account. The app reuses your client ID.

<details>
<summary>Using a standard Google Cloud project?</summary>

Open [Google Auth Platform](https://console.cloud.google.com/auth/overview) and click **Get started** if prompted. Complete [Branding](https://console.cloud.google.com/auth/branding), set the [Audience](https://console.cloud.google.com/auth/audience) and add yourself as a test user if required. Create an [iOS client](https://console.cloud.google.com/auth/clients) and continue from step 3.

</details>

Google can associate signed-in requests with your channel. Account features use [API quota](https://developers.google.com/youtube/data/guides/quota_and_compliance_audits) and you may need to sign in again. Illucet stores access in Keychain. [Revoking access](https://myaccount.google.com/connections) can affect other connections using the same Google account and project.

## Upload

Open **Settings → YouTube Upload** in Illucet. The settings button at the top of Upload also opens the visibility and Quick Upload defaults. For a shortcut on Flow Home, enable **Show Upload button** in **Flow settings → Feed**.

Upload sends the file it receives unchanged. YouTube processes the playback versions. **Unlisted** links [can be reshared](https://support.google.com/youtube/answer/157177). Choose **Private** for restricted access.

**Quick Upload** skips review for unlisted and private videos and can use the filename as the title. Enable it separately for a new Flow sign-in. [Background uploads and recovery](BackgroundBehavior.md#youtube-uploads)

## Backups

Press and hold the Illucet icon and choose **Save history and preferences**. Save the file outside the Illucet folder before deleting the app. Import it through **Import preferences** in Illucet or Flow. The file contains settings and one profile’s local viewing history. Anyone with the file can read it.

## Privacy

The Google and YouTubeKit connections use separate device-only Keychain entries. iOS can retain those entries when you delete an app. To remove access, disconnect each account before uninstalling, including any separate Upload account. Preferences and history exports exclude sign-in credentials.

YouTube receives search and playback requests even in guest mode. Suggestions can send partial queries as you type. Optional [SponsorBlock](https://sponsor.ajay.app/) lookups send a video ID hash prefix.

[YouTube Terms](https://www.youtube.com/t/terms) · [Google Privacy Policy](https://policies.google.com/privacy)
