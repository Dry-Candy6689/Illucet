import SwiftUI
import WebKit

/// App-owned temporary browser. Saving a profile requires an explicit UI action.
@MainActor
final class YouTubeSignInSession: NSObject, ObservableObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
    enum PageIssue: Equatable {
        case offline, timeout, connection, secureConnection, restricted, blockedLink, blockedRedirect
        case interrupted, closed, failed

        init?(_ error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain {
                switch URLError.Code(rawValue: ns.code) {
                case .cancelled: return nil
                case .notConnectedToInternet: self = .offline
                case .timedOut: self = .timeout
                case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .networkConnectionLost: self = .connection
                case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                     .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: self = .secureConnection
                case .dataNotAllowed, .noPermissionsToReadFile: self = .restricted
                default: self = .failed
                }
            } else if ns.domain == WKError.errorDomain && ns.code == WKError.webContentProcessTerminated.rawValue {
                self = .closed
            } else if ns.domain == "WebKitErrorDomain" && ns.code == 102 {
                // WebKit interrupted navigation to follow another policy decision.
                self = .interrupted
            } else {
                self = .failed
            }
        }

        var message: String {
            switch self {
            case .offline: "You’re offline. Check your connection."
            case .timeout: "The sign-in page took too long to respond."
            case .connection: "The browser couldn’t reach the sign-in page."
            case .secureConnection: "The browser couldn’t verify a secure connection."
            case .restricted: "The system denied access to this page."
            case .blockedLink: "Flow blocked a link outside the sign-in pages."
            case .blockedRedirect: "The return to YouTube was interrupted."
            case .interrupted: "The browser couldn’t finish the redirect."
            case .closed: "The sign-in page closed unexpectedly."
            case .failed: "The sign-in page couldn’t load."
            }
        }
    }

    private let youtubeOnly: Bool
    private var current: WKNavigation?
    private weak var observedStore: WKHTTPCookieStore?
    private var pendingCookieChange = false
    @Published private(set) var signInRevision: UInt = 0
    @Published private(set) var loading = false
    @Published private(set) var issue: PageIssue?
    @Published private(set) var onYouTube = false
    @Published private(set) var webView: WKWebView
    @Published private(set) var location = "Private browser"
    @Published var status = "Sign in, then test extraction."
    @Published var testing = false
    @Published var testURL = "https://www.youtube.com/watch?v=YE7VzlLtp-4"

    init(youtubeOnly: Bool = false) {
        self.youtubeOnly = youtubeOnly
        webView = Self.makeBrowser(youtubeOnly: youtubeOnly)
        super.init()
        webView.navigationDelegate = self
    }

    private static func makeBrowser(youtubeOnly: Bool) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        if youtubeOnly { configuration.mediaTypesRequiringUserActionForPlayback = .all }
        let browser = WKWebView(frame: .zero, configuration: configuration)
        browser.allowsBackForwardNavigationGestures = true
        return browser
    }

    func open(site: MediaSite = .youtube) {
        if youtubeOnly {
            // Let YouTube supply Google's return URL, including its sign-in
            // completion step. A direct return to Home can leave it signed out.
            observeSignInChanges()
            load(URL(string: "https://www.youtube.com/signin?next=%2F")!)
            return
        }
        let url = site == .youtube ? URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F")! : site.loginURL
        load(url)
    }

    func observeSignInChanges() {
        guard youtubeOnly, observedStore == nil else { return }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        store.add(self)
        observedStore = store
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        // A batch of writes must not keep postponing the same check.
        guard cookieStore === observedStore, !pendingCookieChange else { return }
        pendingCookieChange = true
        signInRevision &+= 1
    }

    func beginSignInCheck(revision: UInt) -> WKHTTPCookieStore? {
        guard signInRevision == revision else { return nil }
        pendingCookieChange = false
        return observedStore
    }

    /// A user who already approved the sign-in can visit YouTube in this same
    /// temporary browser. Never refresh a challenge or resubmit a form.
    func openYouTube() {
        load(URL(string: "https://www.youtube.com/")!)
    }

    private func load(_ url: URL) {
        if youtubeOnly { signInRevision &+= 1 }
        issue = nil
        onYouTube = false
        if webView.url == nil { location = "Opening \(url.host() ?? "sign-in page")…" }
        loading = true
        current = webView.load(URLRequest(url: url))
        if current == nil { loading = false; issue = .failed; location = "Private browser" }
    }

    #if DEBUG
    func test(using runtime: RuntimeEnvironment) async {
        guard !testing else { return }
        testing = true
        defer { testing = false }
        status = "Checking temporary session…"
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let records = cookies.compactMap { cookie -> YouTubeSessionProbeCookie? in
            guard ["youtube.com", ".youtube.com", "www.youtube.com", "m.youtube.com"].contains(cookie.domain),
                  cookie.path == "/" else { return nil }
            var expires: Int64?
            if let date = cookie.expiresDate {
                let seconds = date.timeIntervalSince1970
                guard seconds.isFinite, seconds > Date().timeIntervalSince1970,
                      seconds <= 253_402_300_799 else { return nil }
                expires = Int64(seconds)
            }
            return YouTubeSessionProbeCookie(domain: cookie.domain, path: cookie.path,
                name: cookie.name, value: cookie.value, secure: cookie.isSecure, expires: expires)
        }
        guard !records.isEmpty else {
            status = "No YouTube session. Open YouTube and sign in first."
            return
        }
        do {
            let result = try await runtime.probeYouTubeSession(.init(url: testURL, cookies: records))
            guard result.sessionRecognized, result.metadataExtracted, result.formatCount > 0 else {
                status = "Session test FAIL: incomplete result."
                return
            }
            status = "PASS: yt-dlp recognized login cookies and extracted \(result.formatCount) formats. Account-only access is not verified."
        } catch {
            // Do not render arbitrary bridge errors: they may contain transport details.
            if case let ExtractionError.extractorFailure(code, _, _) = error {
                switch code {
                case "login_required": status = "No complete login session. Finish signing in on YouTube."
                case "invalid_session": status = "Session is invalid or expired. Clear and sign in again."
                default: status = "Session test FAIL: extraction did not complete."
                }
            } else {
                status = "Session test FAIL: runtime could not complete the check."
            }
        }
    }

    #endif

    func clear() async {
        guard !testing else { return }
        testing = true
        defer { testing = false }
        let previous = webView
        observedStore?.remove(self)
        observedStore = nil
        pendingCookieChange = false
        previous.stopLoading()
        previous.navigationDelegate = nil
        let store = previous.configuration.websiteDataStore
        current = nil
        loading = false
        onYouTube = false
        issue = nil
        webView = Self.makeBrowser(youtubeOnly: youtubeOnly)
        webView.navigationDelegate = self
        signInRevision = 0
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        location = "Session cleared"
        status = "Session cleared. Sign in to test again."
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        if youtubeOnly { signInRevision &+= 1 }
        current = navigation
        issue = nil
        loading = true
        onYouTube = false
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard youtubeOnly, webView === self.webView, current === navigation else { return }
        signInRevision &+= 1
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === self.webView, loading, current === navigation else { return }
        updatePage()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, loading, current === navigation else { return }
        updatePage()
        current = nil
        loading = false
    }

    private func updatePage() {
        if youtubeOnly { signInRevision &+= 1 }
        location = webView.url?.host() ?? "Local page"
        issue = nil
        onYouTube = Self.isYouTubePage(webView.url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finishFailure(webView, navigation: navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finishFailure(webView, navigation: navigation, error: error)
    }

    private func finishFailure(_ browser: WKWebView, navigation: WKNavigation?, error: Error) {
        guard browser === webView, loading, current === navigation else { return }
        if youtubeOnly { signInRevision &+= 1 }
        current = nil
        loading = false
        location = browser.url?.host() ?? "Private browser"
        // A cancellation can simply mean Google started the next redirect.
        if let failure = PageIssue(error), issue == nil || failure != .interrupted {
            issue = failure
        }
        onYouTube = issue == nil && Self.isYouTubePage(browser.url)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        current = nil
        loading = false
        onYouTube = false
        issue = .closed
    }

    static func isYouTubePage(_ url: URL?) -> Bool {
        guard let url, permitsSignIn(url), let host = url.host else { return false }
        return ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host)
            && !["signin", "logout"].contains(url.pathComponents.dropFirst().first ?? "")
    }

    static func permitsSignIn(_ url: URL) -> Bool {
        guard let host = url.host, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return ["accounts.google.com", "accounts.youtube.com", "www.youtube.com", "m.youtube.com",
                "youtube.com", "consent.youtube.com", "consent.google.com"].contains(host)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              url.scheme == "https" || url.absoluteString == "about:blank" else {
            decisionHandler(.cancel)
            return
        }
        if youtubeOnly && navigationAction.targetFrame?.isMainFrame != false {
            guard webView === self.webView, Self.permitsSignIn(url) else {
                if webView === self.webView, navigationAction.targetFrame?.isMainFrame == true {
                    // Refuse the destination even if the main page just completed
                    // verification. Only the original browser can resume sign-in.
                    let automatic = navigationAction.navigationType == .other || navigationAction.navigationType == .formSubmitted
                    let source = navigationAction.sourceFrame.request.url ?? webView.url
                    let fromAccounts = source.map { Self.permitsSignIn($0) &&
                        ($0.host == "accounts.google.com" || $0.host == "accounts.youtube.com") } ?? false
                    let returning = automatic && navigationAction.sourceFrame.isMainFrame && fromAccounts && url.scheme == "https"
                    current = nil
                    loading = false
                    onYouTube = false
                    issue = returning ? .blockedRedirect : .blockedLink
                    signInRevision &+= 1
                }
                decisionHandler(.cancel)
                return
            }
            // The sign-in sheet has only one browser. Follow a tapped, trusted
            // link targeting a new window here. Never replay a form or script.
            if navigationAction.targetFrame == nil {
                decisionHandler(.cancel)
                if navigationAction.navigationType == .linkActivated,
                   navigationAction.sourceFrame.isMainFrame, navigationAction.request.httpMethod == "GET" {
                    load(url)
                }
                return
            }
        }
        decisionHandler(.allow)
    }
}

struct YouTubeSignInBrowser: UIViewRepresentable {
    let session: YouTubeSignInSession
    func makeUIView(context: Context) -> WKWebView { session.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

#if DEBUG
struct YouTubeSignInProbeView: View {
    let runtime: RuntimeEnvironment
    @StateObject private var session = YouTubeSignInSession()

    var body: some View {
        VStack(spacing: 8) {
            Text("YouTube sign-in test").font(.headline)
            Text("Temporary session • no saved profile").font(.caption)
            HStack {
                Button("Open YouTube") { session.open() }
                Button("Test extraction") { Task { await session.test(using: runtime) } }
                Button("Clear") { Task { await session.clear() } }
            }.buttonStyle(.bordered).disabled(session.testing)
            TextField("Authorized video URL", text: $session.testURL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .keyboardType(.URL).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("sessionProbe.url").disabled(session.testing)
            Text(session.location).font(.caption).accessibilityIdentifier("sessionProbe.location")
            Text(session.issue?.message ?? session.status).font(.caption).accessibilityIdentifier("sessionProbe.status")
            YouTubeSignInBrowser(session: session).id(ObjectIdentifier(session.webView))
                .allowsHitTesting(!session.testing)
        }.padding(.horizontal, 8).padding(.top)
    }
}
#endif
