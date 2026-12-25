# YouTube accounts

<p>
  <a href="screenshots/1.5/ipad-flow.png"><img src="screenshots/1.5/ipad-flow.png" alt="Illucet Flow on iPad with a three-column home feed and a horizontal Shorts shelf" width="49%"></a>
  <a href="screenshots/1.5/ipad-player.png"><img src="screenshots/1.5/ipad-player.png" alt="Big Buck Bunny playing beside the recommendations column on iPad" width="49%"></a>
</p>

**Flow works as a guest.** Sign in if you want your channel, subscriptions, ratings and YouTube playlists. Access starts read-only. **Allow YouTube actions** adds permission to rate, subscribe, add videos to playlists and post public comments.

Flow builds its own feed. History, playback positions, the queue and recommendation feedback stay on this device. Each channel and Guest have separate histories. You can export and import them in **Flow → You → Settings → History**.

## Connect Upload or Flow

Download uses its own website session. Flow and Upload sign in separately and can share an iOS client ID for the same installation and Google account.

1. Open **Flow → You → Sign in** or **Upload → Connect YouTube**. Copy the bundle ID shown there. It can change when you re-sign the app.
2. In [Google Cloud Personal mode](https://console.cloud.google.com/auth/overview/personal), create an **iOS** client with that bundle ID. [Personal mode](https://support.google.com/cloud/answer/15544987) works only for the account that created the project.
3. Enable [YouTube Data API v3](https://console.cloud.google.com/apis/library/youtube.googleapis.com) in the same project.
4. Paste the client ID ending in `.apps.googleusercontent.com` into Illucet and choose **Sign in with Google**.

<details>
<summary>Using a standard Google Cloud project?</summary>

Open [Google Auth Platform](https://console.cloud.google.com/auth/overview) and click **Get started** if prompted. Complete [Branding](https://console.cloud.google.com/auth/branding), set the [Audience](https://console.cloud.google.com/auth/audience) and add yourself as a test user if required. Create an [iOS client](https://console.cloud.google.com/auth/clients) and continue from step 3.

</details>

Google can associate signed-in requests with your channel. Account features use [API quota](https://developers.google.com/youtube/data/guides/quota_and_compliance_audits) and you may need to sign in again. Illucet stores access in Keychain. [Revoking access](https://myaccount.google.com/connections) can affect other connections using the same Google account and project.

## Upload

Upload sends the file it receives unchanged. YouTube processes the playback versions. **Unlisted** links [can be reshared](https://support.google.com/youtube/answer/157177). Choose **Private** for restricted access.

**Quick Upload** skips review for unlisted and private videos and can use the filename as the title. [Background uploads and recovery](BackgroundBehavior.md#youtube-uploads)

## Privacy

YouTube receives search and playback requests even in guest mode. Suggestions can send partial queries as you type. Optional [SponsorBlock](https://sponsor.ajay.app/) lookups send a video ID hash prefix. Enabling [dislike estimates](https://returnyoutubedislike.com/docs/fetching) sends video IDs, including unlisted ones, when you open or download a video.

[YouTube Terms](https://www.youtube.com/t/terms) · [Google Privacy Policy](https://policies.google.com/privacy)
