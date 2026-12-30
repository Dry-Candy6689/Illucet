import WebKit

extension YouTubeSignInSession {
    /// The app cancelling an off-site redirect is different from a system
    /// network denial. Only the former can start a new, trusted navigation.
    var handoffRevision: UInt? {
        guard signInRevision > 0 else { return nil }
        switch issue {
        case nil, .interrupted, .timeout, .blockedRedirect: return signInRevision
        default: return nil
        }
    }

    func handoffProgress(for revision: UInt) async -> YouTubeSignInHandoff.Progress? {
        guard !Task.isCancelled, handoffRevision == revision,
              let store = beginSignInCheck(revision: revision),
              YouTubeSignInHandoff.canResume(at: webView.url, blockedReturn: issue == .blockedRedirect) else { return nil }
        let browser = webView
        let progress = await YouTubeSignInHandoff.Progress.read(from: store)
        guard !Task.isCancelled, handoffRevision == revision, browser === webView else { return nil }
        return progress
    }
}

/// Only for a newly opened, nonpersistent YouTubeKit browser. These hints
/// can resume navigation but cannot establish or save an account.
@MainActor
struct YouTubeSignInHandoff {
    enum Destination { case signIn, home }
    private enum Step { case verifying, openingHome, requestedSignIn, finished }
    private var step = Step.verifying
    var openingHome: Bool { step == .openingHome }
    var finished: Bool { step == .finished }

    // Do not repeat an automatic handoff after a deliberate manual restart.
    mutating func stop() { step = .finished }

    static func canResume(at url: URL?, blockedReturn: Bool = false) -> Bool {
        guard let url, YouTubeSignInSession.permitsSignIn(url) else { return false }
        let path = url.path
        switch url.host {
        case "accounts.google.com":
            if path == "/ServiceLogin" || path == "/CheckCookie" { return true }
            let challenges = ["/v3/signin/challenge/", "/signin/v2/challenge/", "/signin/challenge/"]
            guard let prefix = challenges.first(where: path.hasPrefix) else { return false }
            let method = String(path.dropFirst(prefix.count))
            if ["totp", "dp", "ipp", "idv", "sms"].contains(method) { return true }
            // New challenge names are eligible only after WebKit actually
            // refused a return from Accounts, and still require session proof.
            return blockedReturn && !method.isEmpty && method.allSatisfy(\.isLetter)
                && !["pwd", "password", "selection", "consent", "chooser"].contains(method.lowercased())
        case "accounts.youtube.com":
            return path == "/accounts/SetSID" || path == "/CheckCookie"
        case "www.youtube.com", "m.youtube.com", "youtube.com":
            return path == "/" || path == "/signin" || path == "/feed/you"
        default: return false
        }
    }

    static func youTubeCookies(in store: WKHTTPCookieStore) async -> [HTTPCookie] {
        if #available(iOS 27.0, *) {
            return await store.cookies(for: URL(string: "https://www.youtube.com/")!)
        }
        return await store.allCookies().filter { YouTubeAccountCookie.domains.contains($0.domain) }
    }

    enum Progress {
        case waiting, google, youtube

        // Inspect only names and scope in WebKit. Never copy a Google cookie
        // value, inspect form fields or treat elapsed time as approval.
        static func detect(_ cookies: [HTTPCookie], now: Date = .now) -> Self {
            let active = cookies.filter { $0.path == "/" && ($0.expiresDate.map { $0 > now } ?? true) }
            let youtube = active.filter { $0.domain == ".youtube.com" || $0.domain == "www.youtube.com" }
            let keys = youtube.filter { $0.name == "SAPISID" }
            if let key = keys.first {
                guard keys.count == 1, key.isSecure else { return .waiting }
                if youtube.contains(where: { $0.name == "LOGIN_INFO" }) { return .youtube }
            }
            let google = active.filter { $0.domain == ".google.com" }
            guard google.contains(where: { $0.name == "SAPISID" && $0.isSecure }),
                  google.contains(where: { $0.name == "SID" }),
                  google.contains(where: { $0.name == "HSID" }) else { return .waiting }
            return .google
        }

        static func read(from store: WKHTTPCookieStore) async -> Self {
            if #available(iOS 27.0, *) {
                let youtube = await YouTubeSignInHandoff.youTubeCookies(in: store)
                if detect(youtube) == .youtube { return .youtube }
                guard !Task.isCancelled else { return .waiting }
                let google = await store.cookies(for: URL(string: "https://accounts.google.com/")!)
                return detect(youtube + google)
            }
            return detect(await store.allCookies())
        }
    }

    mutating func next(at url: URL?, progress: Progress, blockedReturn: Bool = false) -> Destination? {
        guard !finished, Self.canResume(at: url, blockedReturn: blockedReturn) else { return nil }
        switch progress {
        case .waiting: return nil
        case .google:
            guard step != .requestedSignIn else { return nil }
            // Reproduce opening YouTube, then choosing Sign in. Let Home
            // finish the return itself when it can. Never replay a Google form.
            if !YouTubeSignInSession.isYouTubePage(url) {
                guard !openingHome else { return nil }
                step = .openingHome
                return .home
            }
            step = .requestedSignIn
            return .signIn
        case .youtube:
            step = .finished
            return YouTubeSignInSession.isYouTubePage(url) ? nil : .home
        }
    }
}
