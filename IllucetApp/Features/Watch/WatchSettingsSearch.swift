import Foundation

/// The search field has no connection to YouTube, feed search or recent searches.
struct WatchSettingsSearch {
    enum Page: String {
        case account = "Account", notifications = "Notifications", feed = "Feed", layout = "Feed layout"
        case shortcuts = "Thumbnail shortcuts", topics = "Feed topics", player = "Player"
        case playback = "Speed and playback", gestures = "Full screen and gestures", seek = "Seek bar"
        case background = "Picture in Picture and audio", shorts = "Shorts controls", sponsors = "SponsorBlock"
        case downloads = "Offline downloads", search = "Search", history = "History"
        case preferences = "Flow preferences", breaks = "Take a break"
        #if DEBUG
        case log = "Playback log"
        #endif

        var path: String {
            switch self {
            case .playback, .gestures, .seek, .background: "Player › " + rawValue
            case .layout: "Feed › " + rawValue
            case .topics: "Feed"
            case .shortcuts: "Feed › Feed layout › " + rawValue
            case .preferences: "History › " + rawValue
            default: rawValue
            }
        }
    }

    struct Scope {
        let incognito: Bool
        let google: Bool
        let youtube: Bool
        var usesYouTubeHome: Bool { youtube && !incognito }
        var offersSubscriptions: Bool { google && !incognito && !usesYouTubeHome }
        var recommendationTitle: String { usesYouTubeHome ? "Up next" : "For you" }
        var topicsTitle: String { usesYouTubeHome ? "Up next topics" : "Feed topics" }
        var personalizeTitle: String { usesYouTubeHome ? "Use history for Up next" : "Use history for recommendations" }
        var searchHelp: String {
            if incognito { return "Suggestions send text to Google as you type. Flow won’t save your searches." }
            if usesYouTubeHome {
                return "Suggestions send text to Google as you type. These controls only affect this device. YouTube may save searches made with your account."
            }
            return "Suggestions send text to Google as you type. Recent searches stay in this Flow profile on this device."
        }
    }

    struct Available {
        var hidden = false
        var searches = false
        var history = false
        var alerts = false
        var memory = false
    }

    // Share the actual section explanations with the forms. Search includes
    // parent headings, so a query for videos reaches every end-of-video option.
    static let speeds = "Speeds you pick while watching carry over to the next video of that type. Reopening Illucet after quitting restores these defaults."
    static let shortMediaKeys = "Use Next and Previous to move between Shorts. On supported AirPods, press twice for next or three times to go back."
    static let hold = "Hold, slide down and let go to lock or unlock. Slide back up before lifting to cancel. On Shorts, hold above the bottom third."
    static let captions = "At zero volume, videos, Shorts and previews use available captions. Turning the volume up restores your previous choice."
    static let preloading = "Uses more memory and Wi-Fi data."
    static let cellular = "Prepares nearby Home videos using mobile data. Pauses in Low Data Mode."
    static let autoplay = "The player switch changes both options. Autoplay uses the queue first, then suggested videos. Playlists stop at the end."
    static let share = "Include your playback position when sharing a video from the player."
    static let seek = "Choose zero to hide the round handle. The touch area stays the same. Previews and Shorts use a thinner bar."
    static let mini = "Drag the mini player to move it. Pinch to resize it. Tap to return to Flow."
    static let background = "To listen with the screen locked or in another app without a floating window, turn on background audio and turn off automatic Picture in Picture. Only long videos in Illucet’s player support background playback."
    static let gestures = "Swipe up on a video to enter full screen. Swipe down to exit full screen. Double-tap either side to jump. Hold to speed up."
    static let previews = "Previews start muted."
    static let finished = "Finished videos stay in Search and History."
    static let details = "Up to 35 top comments and 5 replies per comment."
    static let sponsorHelp = "Flow sends the first four characters of the video ID hash to SponsorBlock. Offline downloads can remove categories set to Skip."
    static let categoryHelp = "Mark adds a colored range and chapter. Ask also offers a skip button. Skip jumps ahead automatically with Undo. Highlights mark a single moment."
    static let topicsHelp = "Choose at least one topic. You can still search for anything or open a topic from the Flow menu."
    static let breakHelp = "Counts time watching videos and Shorts in this session. Pauses, feed previews and screen-off listening don’t count. Fully closing Illucet resets the timer."
    static let notifications = "Use the bell on a subscribed channel to choose what appears here. Flow checks for uploads and public posts while open. With device alerts, iOS can also check for uploads in the background. Delivery times vary."
    #if DEBUG
    static let logHelp = "Saves recent player events and errors on this device, including background playback. Excludes titles, links, accounts and Incognito. Turning this off clears the log."
    #endif

    struct Match: Identifiable {
        let page: Page
        let title: String
        let section: String
        let rank: Int
        var id: String { page.rawValue + "." + title }
        var path: String { section.isEmpty ? page.path : page.path + " › " + section }
        var anchor: String { section.isEmpty || page == .sponsors || page == .shorts ? title : section }
    }

    private static func words(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        return folded.split { !$0.isLetter && !$0.isNumber }.map {
            switch $0 {
            case "videos": "video"
            case "shorts": "short"
            case "downloads": "download"
            case "captions": "caption"
            case "comments": "comment"
            case "notifications": "notification"
            case "topics": "topic"
            case "playlists": "playlist"
            case "replies": "reply"
            case "searches": "search"
            default: String($0)
            }
        }
    }

    static func results(_ query: String, scope: Scope, available: Available = .init()) -> [Match] {
        let terms = words(query)
        guard !terms.isEmpty else { return [] }
        var matches: [Match] = []
        func add(_ page: Page, section: String = "", _ titles: [String], _ help: String = "") {
            let context = words(page.path + " " + section)
            let hints = words(help)
            for title in titles {
                let name = words(title)
                var rank = 0
                for term in terms where !name.contains(where: { $0.hasPrefix(term) }) {
                    if context.contains(where: { $0.hasPrefix(term) }) { rank = max(rank, 1) }
                    else if hints.contains(where: { $0.hasPrefix(term) }) { rank = 2 }
                    else { rank = 3; break }
                }
                if rank < 3 { matches.append(.init(page: page, title: title, section: section, rank: rank)) }
            }
        }

        add(.playback, section: "Default speeds", ["Videos", "Shorts"], speeds + " playback rate")
        add(.playback, section: "Hold for speed", ["Press and hold", "Slide down to lock speed", "Show lock and unlock messages"], hold)
        add(.playback, section: "Controls", ["Double tap"], "jump seconds seek forward rewind")
        add(.playback, section: "Controls", ["Resume from history"], "continue position")
        add(.playback, section: "Captions", ["Show captions on long videos", "Turn on at zero device volume"], captions + " cc subtitles mute")
        add(.playback, ["Aggressive preloading"], preloading + " buffer wifi")
        add(.playback, ["Preload on cellular"], cellular + " preloading 5G LTE")
        add(.playback, section: "When a video ends", ["After a Short"], "autoplay replay stop play next loop")
        add(.playback, section: "When a video ends", ["Autoplay queue and playlists", "Autoplay suggested videos"], autoplay)
        add(.player, ["Share from current time"], share + " timestamp link")
        add(.gestures, section: "Opening a video", ["Open videos in full screen", "Show Flow bar when opening"], "fullscreen")
        add(.gestures, section: "Full screen", ["Show title and channel", "Show More videos", "Only playback buttons"],
            "previous play pause next tap the video fullscreen minimal controls")
        add(.gestures, section: "Gestures", ["Two-finger tap to play or pause"], gestures)
        add(.background, section: "Inside Illucet", ["Mini player", "Keep playing outside Flow"], mini + " pip")
        add(.background, section: "Outside Illucet", ["Picture in Picture", "Start when leaving Illucet",
            "Play audio in the background", "Show on Lock Screen"], background + " pip")
        add(.seek, ["Played color", "Thumb size", "Bar thickness", "Chapter breaks", "Restore seek bar defaults"], seek + " scrub progress")
        add(.shorts, section: "Right side", ["Like", "Comments", "Save", "Share", "Download", "Sound", "Captions", "Playback speed"], "buttons")
        add(.shorts, section: "Bottom of the screen", ["Channel", "Subscribe", "Title", "Progress bar"])
        add(.shorts, section: "Playback", ["Show captions when available"], "cc subtitles")
        add(.shorts, section: "Playback", ["AirPods and media controls"], shortMediaKeys + " headphones skip double triple tap")
        add(.sponsors, ["SponsorBlock"], sponsorHelp + " videos Shorts")
        add(.sponsors, section: "Category colors and actions", SponsorBlockCategory.allCases.map(\.watchTitle),
            categoryHelp)
        add(.sponsors, ["Restore category defaults"])
        add(.downloads, ["Quality"], "video resolution best available 720p 1080p 1440p 2160p 4K")
        add(.downloads, ["Format"], "audio only " + WatchDownloadOptions.formats.map(\.rawValue).joined(separator: " "))
        add(.downloads, ["Save description and comments"], details + " discussion threads")
        add(.downloads, ["SponsorBlock"], "remove skipped segments cuts")
        add(.feed, ["Show Shorts"])
        if !scope.incognito { add(.feed, ["Show Upload button"], "upload a video to YouTube from Home public unlisted private") }
        add(.layout, section: "Home feed", ["Show offline button", "View counts and dates"], "airplane views")
        add(.layout, section: "While watching", ["Show Up next"], "suggestions recommendations")
        add(.shortcuts, ["Thumbnail shortcuts"], "Drag to reorder. Hold a video card for its full menu. Restore defaults replace buttons " +
            WatchCardShortcut.allCases.map(\.label).joined(separator: " "))
        if available.hidden { add(.feed, ["Reset hidden videos and channels"], "blocked not interested") }
        add(.topics, section: scope.recommendationTitle, [scope.topicsTitle],
            topicsHelp + " " + WatchTopic.allCases.map(\.rawValue).joined(separator: " "))
        if scope.offersSubscriptions { add(.feed, section: "For you", ["Include subscriptions"]) }
        if !scope.incognito {
            add(.feed, ["Hide finished videos"], finished)
            add(.feed, section: scope.recommendationTitle, [scope.personalizeTitle], "suggestions recommendations")
        }
        add(.feed, section: "Previews", ["Play in feed"], previews + " Wi-Fi wifi cellular off")
        add(.feed, section: "Previews", ["Preview captions"], "cc subtitles muted")
        add(.search, ["Search suggestions"], scope.searchHelp)
        add(.breaks, ["Take a break", "After watching for"], breakHelp + " minutes")
        add(.breaks, section: "At the limit", ["Full-screen reminder", "Hide recommendations"], "pause finish current video suggestions prompt queue playlists automatically")
        if scope.incognito {
            add(.account, ["Incognito"], "browse signed out leave")
        } else {
            add(.account, section: "Google account", ["Google sign-in setup"], "OAuth iOS client ID bundle ID enable YouTube Data API v3 personal mode")
            add(.account, section: "Google account", ["Allow YouTube actions"], "read only approval grant permission like comment subscribe edit playlists")
            add(.account, section: "Google account", scope.google ? ["Reconnect this channel", "Disconnect channel"] : ["Sign in with Google"],
                "subscriptions playlists" + (scope.google ? "" : " iOS OAuth client ID"))
            add(.account, section: "Privacy", ["Manage Google access"], "refresh token device Keychain revoke permission")
            if scope.google || scope.usesYouTubeHome { add(.account, ["Incognito"], "browse signed out temporary") }
            if scope.usesYouTubeHome {
                add(.account, section: "YouTubeKit", ["Search with my YouTube account", "Disconnect YouTubeKit"], "ytk personalize results guest searches")
                add(.history, section: "YouTubeKit", ["Sync watch progress with YouTube"], "ytk continue resume")
            } else {
                add(.account, section: "YouTubeKit", ["Sign in with YouTubeKit", "Import my YouTube cookies"], "ytk home recommendations")
            }
            add(.notifications, ["Flow notifications", "Also notify me on this device"], notifications)
            if available.alerts { add(.notifications, ["Clear notifications"], "inbox alerts") }
            add(.history, ["Remember watched videos"], "positions local channel guest history sync")
            add(.history, section: "History file", ["Export history", "Import history"], "JSON Files viewing")
            if available.history { add(.history, ["Clear watch history"]) }
            add(.preferences, ["Save preferences", "Import preferences", "Include recommendation memory"],
                "settings combined Illucet backup Files restore topic scores public channel IDs interests")
            if available.memory { add(.preferences, ["Forget imported memory"]) }
            add(.search, ["Save recent searches"], scope.searchHelp)
            if available.searches { add(.search, ["Clear search history"]) }
            #if DEBUG
            add(.log, ["Record playback issues"], logHelp + " copy clear diagnostics")
            #endif
        }
        return matches.sorted { $0.rank < $1.rank }
    }
}
