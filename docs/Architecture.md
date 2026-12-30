# Architecture

SwiftUI features → IllucetAppModel → DownloadCoordinator → DownloadPipelineRunner.
The coordinator owns durable job/task state; the runner sequences extraction,
transport, verification, processing and export through typed protocols.

| Area | Owner and contract |
| --- | --- |
| Extraction | RuntimeEnvironment, PythonEngine, YTDLPExtractorEngine, StreamResolver; embedded CPython/yt-dlp and QuickJS return bounded typed JSON. |
| Flow | WatchBrowser requests public metadata, paged subscriptions and Shorts. WatchFeed ranks and interleaves them locally for guests and Google-only viewers. YouTubeHome supplies personalized Home and Shorts when connected. WatchLibrary owns device-only history, feedback, Saved, playlists, the play queue and optional download output. |
| Playback | WatchViewer mounts one active player. Shorts always use AVPlayer. Full-length videos can also use the nonpersistent YouTube player. WatchMovieSession owns Picture in Picture and movie controls. WatchShortRemote routes optional Next and Previous commands to the active Shorts pager. WatchVideoPage holds comments in memory. |
| YouTube access | Upload prefers a dedicated grant, then an eligible Flow Google grant. The Google grants and YouTubeKit session have separate Keychain entries. Only Google can authorize uploads. Incognito detaches both Flow connections. |
| Upload | UploadFiles owns local copies and verified suffixes. UploadCoordinator persists state and reconciles native BackgroundVideoTransfer tasks. Only a matching receipt can enable a link. |
| Transfers | StreamDownloadService owns URLSession and delegates. Direct/Range, DASH and HLS acquisition preserve exact selected identity. |
| HLS | Parser/resolver → sequential staging and optional AES-128-CBC decryption → HLSLocalStreamAssembler → job-local publication. |
| DASH | Ordered fragment staging → DASHLocalStreamAssembler → job-local publication. |
| Recovery | FragmentURLRecovery bounds exact-source expiry refresh; FragmentResumeCheckpoint retains verified files and hashed identity/validator facts. Coordinator liveness recovery waits for native acknowledgement and full attempt teardown. |
| Updates | ExtractorPackageCatalog/Installer/Store stage official Python packages; RuntimeEnvironment validates and activates one immutable generation on process launch. |
| Processing | NativeFFmpegMediaProcessor plus dedicated subtitle, chapter, trim and SponsorBlock workflows. Verify actual streams/container and selected output. |
| Export | DownloadPipelineFinalizer prepares complete output sets; DownloadPublicationWorkflow journals destination receipts around ExportManager publication. |
| Background status | Per-window scene eligibility and ContinuedProcessingController own attempt-bound queued CPU/network leases. NativeTransferAcknowledgements fences local snapshot writes for URLSession delivery. Notifications and LiveActivityController observe bounded state. |
| Saved files | SavedOutputResolver maps owned-relative/bookmarked references, validates containment and holds reader/share scopes; StorageManager counts hidden regular payloads and protects recoverable jobs during cleanup. |
| State | IllucetPersistence owns versioned atomic snapshots and rejects stale save revisions; restoration reconciles safe checkpoints, publication receipts and native background tasks. |
| Presentation | App-model composition owns service wiring and observable state; feature views own presentation. Custom floating tabs support iPhone; iPad keeps native adaptive navigation. |

## Invariants

- Flow, Download, History and Settings are the main destinations. Queue
  opens under Download. Upload opens over the current page from Settings,
  a movie drop, an upload alert or the optional Flow Home button.
- Flow opens above the main tabs and hides them from touch and VoiceOver.
  The window retains its feed between visits. Within Flow, the shared
  floating bar switches between Home, optional Shorts
  and the profile. Exit restores Download. Flow history and download history
  use separate stores. Playback records may keep validated public avatar
  identifiers and poster variants. Images and API responses stay out of history.
- AppSettings.startPage selects a normal cold launch. A live scene keeps its
  place on return. Flow starts at full size unless opened from the tab bar.
  Links, shortcuts and notification taps take priority. The yt-dlp alert opens
  Settings → yt-dlp & EJS for review. Installation requires a separate tap.
- WatchBreakSession counts actual viewing time in the current process. Only
  settings and quiet-until-tomorrow persist.
- WatchSessions keeps the signed-in viewer separate from Incognito. The latter
  has no account credentials or history store. Its feed, queue, saves and
  feedback live in memory. Explicit Flow downloads use guest access. Switching
  drops pending playback and search work and leaves Upload alone.
- WatchHistoryStore writes one local SwiftData row per profile and video.
  It migrates older device history to Guest. The feed indexes all watched and
  finished IDs, while the profile and search load detail rows in pages.
  A change of Flow channel invalidates an open player's history writes.
  WatchHistoryArchive exports the complete active profile without its identifier.
  Import validates the whole file, checks the active destination and saves
  once. Newer positions and previous completions survive duplicate entries.
  WatchPreferences saves selected Flow settings and optional per-profile topic
  and creator weights separately. A brief visit gives no topic credit.
  Only repeated forward swipes on distinct Shorts in the first five seconds
  can reduce a creator's weight. Passive impressions delay repeats of that
  item alone. This bounded, per-profile list clears with history and stays
  out of exports. Guest discovery supplements anonymous Shorts with
  dated public channel feeds from topic results. Signed-in subscriptions can
  add batched upload statistics and a locally filtered popular chart.
  The same batch supplies durations. While checking the Shorts shelf,
  Home can show uploads longer than three minutes right away. Only a Shorts
  listing or tag identifies a Short. Topic matches in titles can outweigh
  raw popularity in discovery.
  Home separates repeat channels by at least two other videos. Shorts keep
  three in between, including across shelves and page loads. A recent
  appearance also lowers the rank of an otherwise equally relevant upload.
  WatchSuggestionPages starts with public suggestions from the current
  video's verified watch page. Search fills gaps. With history and
  personalization enabled, up to six engaged videos can contribute related
  cards to Home and Shorts for 15 minutes in the active profile's memory.
  No web session is used. Channel artwork and bylines can be filled from
  other results only by matching video or channel ID.
  Home places four eligible Shorts after movie two and every five movies
  thereafter, including across page and column changes. Guest and Google
  can publish movies before their shelf arrives. Keep eligible opening
  tiles in place as more clips arrive. On unmetered connections, request
  another page near a missing shelf without mixing recommendation sources.
  Pull-to-refresh starts a fresh page and can publish a complete opening
  shelf while the next rows arrive. On a foreground launch into Flow,
  start Home during restoration and hand the same work to the first view.
  With history and personalization on, the first two movies and an optional
  four Shorts can reopen once from a protected cache (10 minutes, 1.6 MB).
  Store only display fields, thumbnails and two matching channel photos.
  Match the viewer, source and filters, recheck feedback and completion,
  and fetch the remaining rows.
  Skip the cache for Incognito, inaccessible accounts and explicit refreshes.
  On unmetered links the first posters start together in display order.
  Playback can proceed while a slow thumbnail loads. Public
  topic listings can be reranked for two minutes. Feedback still applies.
- Flow stream URLs and timed text stay in memory. Require the requested
  YouTube ID, public or unlisted availability, an eligible media host and no
  access restrictions. Reuse SecureSubtitleTransport and WebVTTProcessor.
  Stream and discussion reads skip caption menus. Automatic captions wait
  for playback. A CC tap can also enable captions while paused. Flow prefers
  embedded tracks and can request an original WebVTT track on demand.
  Download jobs keep all available subtitle formats and languages.
  Prefer a verified HLS master or a combined file. Matching public MP4
  and AAC tracks from the same result can share one player. For files
  with flat segment indexes, validate both prefixes (up to 64 KiB each)
  and serve the playlists in memory. AVPlayer reads the original byte
  ranges. Ordinary files use AVComposition. Reject protected tracks,
  separate fragment lists, partial indexes and mismatched timelines.
  Taps claim a matching preview or lookup. Prefer ready formats and keep one
  distinct alternative. An empty start or active rebuffer with a ready
  alternative can switch after 2.5 seconds. A filling buffer gets more time.
  Failed preloads keep the alternate. Eligible public results can expand
  to the full catalog once. Prefer a different ready transport and skip
  identical failed URLs.
  A nearby preload with missing availability can repeat the quick check
  once when playback has spare bandwidth. Network errors use a delayed
  retry from the same budget. Discard unverified formats and validate the
  new reply independently.
  An access restriction affects only that video. A service rate limit
  pauses new predictions for a minute, verification for five. Already
  dispatched replies can be reused on tap. A stream can recover once
  at its last position after a connection loss. Without an alternative
  the stall timeout is eight seconds for Shorts or fifteen for movies.
  Try an unused, ready alternative before another lookup. Only a manual choice on a movie opens
  the embedded player. Its permission flag does not invalidate independent
  native formats. If neither route is available, offer the external link.
  A manual round trip can reuse a working native route for two minutes.
  Swiping Home works before a Short’s first frame.
  AdaptivePlaybackEngine follows visible cards, the queue and nearby
  recommendations for either feed source. It targets three seconds per
  opening on unmetered connections. The normal window holds up to 36.
  Aggressive preloading can prepare 48, retain 12 more on scroll-back and
  request up to 720p for HLS openings. Four Shorts get priority outside
  the Shorts tab. Inside it, the window reaches 10–14 ahead and three behind.
  As each topic arrives, Home can begin the public feeds already guaranteed
  a place among its first four creators. Final ranking decides the order.
  Taps claim pending work immediately, before the old page can cancel it.
  While the first Short waits for a stream,
  one worker can prepare its immediate neighbour. Actual stalls pause new
  lookups. Slower connections, heat, low power and process headroom limit
  predictions. Soft process targets are 700 MB by default and 1.05 GB in
  aggressive mode. Home cellular preloading is opt-in. It follows the
  system route, excludes Low Data Mode and limits discovery to visible
  cards and the adjacent row (six cards, up to two concurrent openings).
  Inline preview and active playback have separate policies.
  Movies target 30–60 seconds ahead. Upcoming automatic SponsorBlock skips
  temporarily extend the current item’s buffer through nearby landing points
  when memory permits. Segment boundaries can exceed these targets.
  WatchMovieAudio serializes audio handoffs. The outgoing player pauses
  immediately and a quick switch can reuse the active audio session.
  An explicit foreground pause primes the same item and holds its audio
  route for up to 12 seconds. Covering the player or leaving the app ends
  that grace period. Active playback stays outside the prediction cache.
  Short Replay queues one opening on the same asset near the end, with
  a three-second buffer target. AVQueuePlayer advances at natural end.
  Without a queued item the existing end handler restarts the Short.
  Resume can keep the previous movie and its public details during a quick
  detour into another movie. Shorts have a separate slot that survives a trip
  to Home. Both players stay paused and muted for up to two minutes. A back
  swipe can put a Short in the forward window. Reuse requires the exact video
  ID and stream URL.
  Memory pressure, backgrounding, power limits and profile changes release
  speculative players. A brief background trip keeps up to six public
  lookups in memory for at most 90 seconds. No media enters Downloads.
  Keep the existing Watch storage keys, profile IDs and routes across the Flow rename.
  Flow cards and offline saves share a thumbnail request and its fallback images
  by video ID and portrait variant. Cancelling the last consumer stops the request.
  Decoded images and compressed originals have separate limits for posters,
  channel photos and discussion photos. A failed request can be retried.
  Flow can display public counts as soon as the matching page returns.
  Up to three ordinary stream predictions can run together, or five
  with aggressive preloading. Visible cards, the opening Home shelf and
  the returning screen can use six when the active player has enough
  bandwidth and memory. A tap promotes an existing lookup or can use
  a reserved worker for either public catalog. Only one wider catalog
  can run at a time. A tap or discussion can pass a background caption
  read for the same video. Up to two flat public Home topic listings may
  overlap stream and discussion reads. Other Python operations retain
  exclusive access.
  A docked movie leaves Home pagination active. Home prepares top comments
  for nearby movies and Shorts as each opening buffers, reusing the public
  comment section. During playback Flow can fetch up to 12 more top comments
  using the next page supplied for that video. Replies load on demand for the same video
  and parent. The cache trims older threads and their author photos
  first as process headroom falls. Memory warnings also clear predictions,
  cached artwork and the retained Home feed. The open movie keeps its metadata,
  poster and channel picture while playing, paused or minimized.
  Shorts and previews pause in the background, disable external playback
  and never attach to Picture in Picture. The dock and landscape player retain
  the original AVPlayerLayer and clock. Returning to the app reclaims automatic
  Picture in Picture and leaves manually started windows alone. With automatic
  PiP off, the controller attaches only for an explicit PiP request.
  The root view defers the first top-edge swipe to an expanded movie.
  Pinching scales only the native picture, from 1× through 8×. The clock,
  controls and feedback stay in frame. The mini player resets the crop.
  The resizable mini player stays mounted during search and channel visits.
  The YouTube player has its own timeline and uses only the in-app mini player.
  The audio session uses playback mode for audible movies and Shorts.
  System artwork requests can arrive off the main actor. Shorts and offline
  playback temporarily pause a movie and preserve a deliberate pause.
  Background audio, system Picture in Picture and Lock Screen metadata
  have separate controls. A media services reset invalidates prepared
  players and the audio session. A movie keeps its position until Play
  requests a fresh player for the same source. Background recovery
  requires a remote Play command and background audio permission.
  The optional Debug log records preparation state and elapsed
  milliseconds from selection or player opening. It omits video IDs,
  titles and URLs and stays off in Incognito.
- WatchPlaybackSettings separates playback defaults, seek-bar style and
  SponsorBlock actions from download output. WatchLibrary holds the two session
  speeds and locks only in memory. WatchSpeedDrag arms on downward travel and
  cancels on reversal. The player commits only on release. WatchTimeline validates markers
  against the current duration. Only overlapping automatic skips can extend a
  jump. A preview never requests community segments.
- Video drops are accepted only for one movie. Selection freezes the upload
  defaults, grant and channel. Any change before Quick Upload sends requires review.
  Jobs keep the original channel and connection type on retry and relaunch.
  AVFoundation reads display metadata from the imported copy. The verified
  original bytes or a verified suffix form the background transfer body.
  See [YouTube connections](YouTube.md) and [upload recovery](BackgroundBehavior.md#youtube-uploads).
- Flow account writes require YouTube actions permission and a user action.
  Recheck the connected channel before each change. WatchEngagement remembers
  the selected playlist and validated item IDs only for this session and profile.
  Check for an existing video before insertion. A removal targets its exact
  playlist item. Inserting a timestamp edits the draft only. Reading public
  comments and search results still uses guest extraction.
  Flow reuses download admission, transfers and processing. A persisted origin
  routes its output to Downloads/Flow and keeps it out of the regular queue,
  history, bulk actions and completion alerts. Flow cancels by job ID.
  Flow keeps its own format and quality. Devices that followed Illucet’s defaults
  copy compatible choices once. Offline SponsorBlock is a separate opt-in
  that maps only automatic skips to cuts.
- WatchOfflineStore ties each request to the admitted job UUID and video ID.
  After publication, new requests save available artwork and optionally the
  description, 35 top comments and five replies each. One public discussion
  can load alongside playback. Older jobs retain their admitted options.
  Pending requests survive relaunch. SavedOutputResolver opens local media
  in the shared movie surface. Offline autoplay follows ordered job IDs.
  Removing an older shared item unlinks its snapshot unless the user also
  chooses to delete the original file.
- WatchAlerts keeps separate channel choices and inboxes for each Flow
  profile. The first check sets a silent baseline. Public posts refresh
  in the foreground. Opting in to device alerts also allows scheduled
  upload checks. No account credentials travel in a notification.

- Python resolves metadata and ephemeral URLs; native URLSession normally downloads media.
  The explicit yt-dlp engine uses an in-process downloader under the same Swift job,
  permit, cancellation, verification and publication ownership. It has no durable
  partial-download state and never launches a processing executable.
- The optional aria2 engine transfers eligible public HTTP/HTTPS sources through
  one serialized native library session. Python still owns extraction. The existing
  coordinator owns permits, in-process execution leases and publication. Aria2
  restarts incomplete files after interruption; it does not restore native URLSession
  tasks. Account-bound or unsupported delivery uses the applicable existing engine.
- Never infer exact media identity from URL, filename, MIME or role alone.
- HLS AES supports ordinary manifest-supplied identity AES-128, rotation, explicit
  IVs and media-sequence IVs. Keys remain operation-local. Assembly sees plaintext.
- DRM, SAMPLE-AES, session keys, nonidentity key formats and encrypted byte ranges
  remain unsupported. Keys and signed transport secrets never enter durable state.
- Validate containment, regular-file identity, byte coverage and actual output media
  before publication. Keep cancellation/cleanup and accepted-byte progress truthful.
- State read failures must not silently overwrite saved data with an empty snapshot.
- Transfer and processing work stays bounded and cancellable; iOS background execution
  is best effort and does not imply processing through force quit.

Detailed contracts: [background behavior](BackgroundBehavior.md),
[extraction](YTDLPIntegration.md), [storage/export](StorageAndExports.md),
[batch queues](PlaylistBatchArchitecture.md), [subtitles](SubtitleSidecarArchitecture.md),
[native processing](NativeFFmpegBridgeArchitecture.md), [Python](EmbeddedPython.md)
and [JavaScript](JavaScriptRuntime.md).

`SharedLinkInbox` accepts canonical webpage URLs for recognized sites. It uses
the configured App Group or the app's private container when a Personal Team
build explicitly disables the group. An inaccessible group fails without
switching stores. App-model routing preserves drafts and required decisions.
Inbox records retain a presentation date so foreground refresh offers each saved
link once without deleting recovery copies. The action picker can remember a
sharing preference; manual reopening remains available in Saved shared links.
The native Download with Illucet intent and SwiftUI share
`IllucetApplicationServices.model`, including one runtime, coordinator and
persistence writer. Shortcut requests have durable IDs; queue admission is held
until its snapshot is saved, and options preserve that identity. Native requests
are excluded from legacy automatic inbox presentation. A background invocation
returns Started only after native transport owns the job, or a truthful queued
reason. Settings control whether review and other required decisions can open
Illucet or wait in Saved shared links. Multiple shared links and multi-asset
posts use the same durable batch admission as bulk imports.
The Share extension is removed; the older Open shared link intent is retained.

New extraction requests start with guest access unless the user chooses a saved
account. In Automatic mode only an explicit access requirement can retry with
the preferred account for that website. Account sessions are isolated per
request. Playlist children make their own access decisions. Optional YouTube
proof tokens are generated by an isolated WebKit session outside the Python
worker and are kept in memory for the matching client, video and session.
Reddit post discovery uses a bounded, nonpersistent WebKit page because its JSON
endpoint can refuse public posts. Python parses only the matching post fragment
and the media variants supplied by that page. Cookies follow the same guest-first
policy. Browser preparation requires foreground execution, and a saved job can
wait for foreground continuation while native transfers continue.
Image extraction uses Instaloader for Instagram and application adapters for
Reddit, X, Bluesky, TikTok, Pinterest and Facebook. Facebook photos must match
the requested viewer ID or an exact post's attachments; adjacent viewer photos
and comments are excluded. TikTok photo links use the same post's public detail
route and retain slideshow order. Official share-link redirects are bounded,
validated before each hop and resolved without account credentials. Only the
canonical post link is retained.
TikTok slides without stable asset IDs receive a native SHA-256 content probe.
The bridge removes their transient probe addresses before decoding metadata.
Refresh and publication compare the content digest so signed-URL renewal is
accepted while changed or reordered photos fail verification.
Automatic clipboard reads are opt-in on initial launch and foreground return,
first detect URL patterns without reading content, require an idle draft and respect
Replace existing URL for different supported links,
recheck activation/draft state after detection, and deduplicate unchanged clipboard contents within
the running session. Settings separates these checks from Home preset actions and
shared-link routing. Manual Paste retains its user-initiated behavior. The first-paste
permission tip is local FirstRunState, separate from clipboard consent and portable
preferences; it waits for the Download workspace to be available. Notification
events default off for fresh preferences. A successful explicit authorization request
selects recommended events only if none were chosen; saved event choices survive.
Preference-export timestamps are local snapshot metadata, updated only after a
successful file export and excluded from portable backups.
`LabeledMenuPicker` keeps each control's purpose visible; download source IDs and
encoding controls remain available under Advanced. Keyboard dismissal observes
taps without cancelling control touches, including Settings and preset editors.
`TransferBandwidthLimiter`
paces native range/resource admission and preserves job pause between requests.
The coordinator claims pause before awaiting native controls; its cancellation-aware
pause gate holds subsequent stages. Queued permit requests use job priority with
FIFO ties, and Prioritize changes only future admission. A native Resume waits for
a slot before resuming the task; another Pause or Cancel owns and cancels that wait.
Bulk pause includes queued/environmental waiters, while active processing/export
continues to report its actual state. Download review submission is claimed on the
main actor before async work and consumed after successful enqueue; opening a new
review permits another intentional download of the same source.
Known-size direct sources use bounded ranges when a target rate is requested;
individual responses, ignored ranges and OS-owned background execution can exceed
the target. Charging is a best-effort queue-start condition, never a promise that
iOS will wake the app. `MetadataSidecarWriter` and `HistoryFileRemoval` extend the
existing export/owned-file contracts; local reprocessing uses the native verifier.

Structural media verification seeks to non-keyframe packets near the tail, so
long GOPs cannot consume its inspection budget before reaching the sampled region.
The 320-packet/64 MiB limits and per-stream tail checks remain; representative
decode windows still seek to keyframes and verify decoded frames at their targets.
Both manual trim modes check the opening, middle and tail. The opening seek
includes any keyframe needed before the visible cut and cannot skip ahead.

`SubtitlePickerCatalog` builds a URL-free search index off the main actor; the sheet
renders choices lazily while binding exact track/format selections to configuration.
`DownloadExperiencePreferences` changes presentation routing only. Required validation
and enqueue remain in the app model/coordinator. `AutomaticExtractorUpdatePolicy`
controls foreground check cadence; installation and retained-version restoration
still pass through the package store's next-launch validation boundary.

Analysis exports only selectable WebVTT subtitle sources, retaining their existing
track/format identities and all usable language choices. SRT, embedded and burned-in
outputs still derive from those sources. Python and Swift enforce UTF-8 field bounds
and the complete metadata response remains capped at 8 MiB. A combined audio/video
source is a valid analysis inventory; separate streams are not mandatory.

New download setups use full length and automatic thumbnail selection. Removed trim
and source-image controls retain their stored keys for existing job retry/resume.
Include Thumbnail embeds a JPEG cover in MP4 video after subtitle/chapter/timeline
processing, with the same step for exported chapter splits. Other video containers
reject this choice. Audio covers can travel with the original audio stream,
including Opus and Vorbis repackaged in Ogg. Square cropping applies only
to the embedded image. A separate image keeps the full frame.
Native stream copy preserves media, subtitles and chapter markers. Output verification
checks artwork, stream identity properties, timing, metadata and chapter equivalence.
Automatic conversion prefers an equivalent decodable source when the native
sample verifier cannot decode AV1. WebM with Opus or Vorbis can copy VP9.
Accurate trims inherit unspecified AAC sample rate and channel count from the
verified input. Manual trims publish metadata in the staged AVFoundation export
so the edit list retains the frames needed to decode the cut boundaries.
Extra files defaults collapsed; chapter help and SponsorBlock Settings help are on demand.
iPhone tab selection uses one custom moving highlight with a fixed 150 ms cubic timing
curve (0.1, 1.35, 0.2, 1), including overshoot and rebound. Horizontal drags move the
highlight directly with the finger and enlarge the previewed icon; release selects
the tab. Releasing outside the bar's tolerance cancels. A scrub ending on the current
tab preserves navigation depth, while a normal Settings reselect tap returns to root.
Page selection does not inherit the animation. Reduce Motion disables animated
movement and extra drag enlargement. iPad retains native adaptive navigation.


SponsorBlock editing groups returned segments by category. Settings/presets define
Off, Remove or Mark as Chapter defaults; a download may override a category, and
individual segments may override that effective category action. Menus pin the
inherited action and omit its duplicate. Existing Keep/Ask encodings remain readable;
Ask migrates to Off, and legacy explicit inclusions/exclusions retain their meaning.
The category/segment changes reuse the existing lookup snapshot, without new API calls.

Storage usage scans run on StorageManager and only the newest requested scan may
publish. Storage uses native pull-to-refresh and automatically scans on entry,
foreground return and cleanup. History file deletion runs off the main actor, uses the selected folder
bookmark when available, and rebases recognized app-sandbox Downloads paths after
container relocation. Failed file deletions retain their History record. Successful
file deletion cleans only that record's inactive temporary job folder and refreshes
usage. Settings can delete all app Downloads (including orphaned files), serialized
with export transactions, plus inactive temporary job folders; active/recoverable
jobs block that bulk operation. Settings, History, Photos and external folders stay.

## Portable backups

The Home Screen action and Settings use the same Files exporter. Combined
backups include portable Illucet preferences, upload defaults, Flow settings
and the current profile’s local viewing history. All importers validate each
section and confirm the target before merging. The newer play position wins.
Incognito has no exportable history. Sign-ins, Quick Upload consent, media,
diagnostics and device folder access stay out of the file.

## Manual transfer admission and selection

`TransferAdmissionPolicy` counts jobs across extraction/preparation and all transfer
stages. Foreground manual starts/resumes/retries consult the coordinator and offer
Queue, Start anyway or Cancel when the normal limit is reached. An approved exception
belongs to that job and the transfer permit pool; processing permits and the saved
limit stay independent. Background intents retain normal queue admission.

Queue and History own independent in-memory inline selection state on the app model.
Only eligible terminal rows can enter selection; filtering or job changes prune
stale IDs. Queue deletion dismisses terminal work without removing media/History;
History reuses the existing contained file-deletion flow with records-only or
files-and-records choices. Each page supplies its own action bar above the tab bar.
