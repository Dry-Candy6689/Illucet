import Foundation
import Testing
import WebKit
@testable import Illucet

@Suite("YouTubeKit sign-in") @MainActor
struct YouTubeSignInTests {
    private typealias Handoff = YouTubeSignInHandoff

    private func marker(_ name: String, _ domain: String, secure: Bool = true,
                        path: String = "/", expires: Date? = nil) throws -> HTTPCookie {
        var fields: [HTTPCookiePropertyKey: Any] = [
            .name: name, .domain: domain, .path: path, .value: "fixture"
        ]
        if secure { fields[.secure] = "TRUE" }
        if let expires { fields[.expires] = expires }
        return try #require(HTTPCookie(properties: fields))
    }

    @Test func pendingVerificationStaysPutAndACompletedGoogleSessionVisitsHomeFirst() {
        for method in ["totp", "ipp", "dp"] {
            var handoff = Handoff()
            let page = URL(string: "https://accounts.google.com/v3/signin/challenge/\(method)")
            let home = URL(string: "https://www.youtube.com/")
            #expect(handoff.next(at: page, progress: .waiting) == nil)
            #expect(handoff.next(at: page, progress: .google) == .home)
            #expect(handoff.next(at: page, progress: .google) == nil)
            #expect(handoff.next(at: home, progress: .google) == .signIn)
            #expect(handoff.next(at: home, progress: .google) == nil)
            #expect(handoff.next(at: page, progress: .google) == nil)
            #expect(handoff.next(at: home, progress: .youtube) == nil)
            #expect(handoff.finished)
            #expect(handoff.next(at: page, progress: .google) == nil)
        }
    }

    // Both pages are simulated locally. Only the real WebKit policy callback
    // can cancel the top-level redirect and wake the sign-in check.
    @Test func cancelledReturnAfterTwoStepVerificationRecoversInTheSameBrowser() async throws {
        let session = YouTubeSignInSession(youtubeOnly: true)
        session.observeSignInChanges()
        let browser = session.webView
        let store = browser.configuration.websiteDataStore.httpCookieStore
        let page = try #require(URL(string: "https://accounts.google.com/v3/signin/challenge/totp"))
        let home = try #require(URL(string: "https://www.youtube.com/"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        func waitFor(_ condition: () -> Bool) async throws {
            while !condition() && .now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(condition())
        }

        let html = #"<meta http-equiv="refresh" content="0;url=https://redirect.invalid/finish">"#
        _ = browser.loadSimulatedRequest(URLRequest(url: page), responseHTML: html)
        try await waitFor { session.issue != nil }
        try #require(session.issue == .blockedRedirect)
        #expect(browser.url == page)
        #expect(!session.onYouTube)
        #expect(!session.loading)
        let blocked = try #require(session.handoffRevision)
        #expect(await session.handoffProgress(for: blocked) == .waiting)
        let google = try ["SID", "HSID", "SAPISID"].map { try marker($0, ".google.com") }
        await store.setCookies(google)
        try await waitFor { session.signInRevision > blocked }
        #expect(await session.handoffProgress(for: blocked) == nil)
        var handoff = Handoff()
        func check() async throws -> Handoff.Destination? {
            // Wait for the last write in a batch, as in the sign-in sheet.
            try await Task.sleep(for: .milliseconds(300))
            let revision = try #require(session.handoffRevision)
            let progress = await session.handoffProgress(for: revision)
            return handoff.next(at: browser.url, progress: try #require(progress), blockedReturn: session.issue == .blockedRedirect)
        }
        let first = try await check()
        try #require(first == .home)
        _ = browser.loadSimulatedRequest(URLRequest(url: home), responseHTML: "Home")
        try await waitFor { session.onYouTube && !session.loading }
        #expect(session.issue == nil)
        let second = try await check()
        try #require(second == .signIn)
        let duplicate = try await check()
        #expect(duplicate == nil)
        let youtube = try ["SAPISID", "LOGIN_INFO"].map { try marker($0, ".youtube.com") }
        await store.setCookies(youtube)
        let complete = try await check()
        #expect(complete == nil)
        #expect(handoff.finished)
        #expect(session.webView === browser)
        #expect(session.webView.configuration.websiteDataStore.httpCookieStore === store)
        await session.clear()
        #expect(session.handoffRevision == nil)
    }

    @Test func systemDenialAndCertificateFailuresNeverTriggerTheReturn() async throws {
        let session = YouTubeSignInSession(youtubeOnly: true)
        let view = session.webView
        session.observeSignInChanges()
        for reason in [URLError.Code.dataNotAllowed, .noPermissionsToReadFile, .serverCertificateUntrusted, .notConnectedToInternet] {
            let request = try #require(view.loadHTMLString("test", baseURL: nil))
            session.webView(view, didStartProvisionalNavigation: request)
            session.webView(view, didFailProvisionalNavigation: request, withError: URLError(reason))
            #expect(session.issue != .blockedRedirect)
            #expect(session.handoffRevision == nil)
            #expect(await session.handoffProgress(for: session.signInRevision) == nil)
        }
        await session.clear()
    }

    @Test func completedSignInOnlyNeedsHomeWhenTheReturnIsStuck() {
        var stalled = Handoff()
        let page = URL(string: "https://accounts.youtube.com/accounts/SetSID")
        #expect(stalled.next(at: page, progress: .youtube) == .home)
        #expect(stalled.next(at: page, progress: .youtube) == nil)
        var complete = Handoff()
        let home = URL(string: "https://www.youtube.com/")
        #expect(complete.next(at: home, progress: .youtube) == nil)
        #expect(complete.finished)
        #expect(complete.next(at: page, progress: .google) == nil)
        var guest = Handoff()
        #expect(guest.next(at: home, progress: .google) == .signIn)
        #expect(guest.next(at: home, progress: .google) == nil)
        #expect(guest.next(at: home, progress: .youtube) == nil)
        #expect(guest.finished)
    }

    @Test func noRecoveryOnConsentAccountChoicePasswordsOrAfterManualRestart() {
        var handoff = Handoff()
        for address in ["https://consent.google.com/", "https://consent.youtube.com/",
                        "https://accounts.google.com/AccountChooser", "https://accounts.google.com/v3/signin/identifier",
                        "https://accounts.google.com/v3/signin/challenge/pwd", "https://accounts.google.com/v3/signin/challenge/selection",
                        "https://accounts.google.com/o/oauth2/auth", "https://www.youtube.com/account",
                        "https://www.youtube.com.evil.example/", "http://www.youtube.com/"] {
            #expect(handoff.next(at: URL(string: address), progress: .google) == nil)
            #expect(handoff.next(at: URL(string: address), progress: .youtube) == nil)
            #expect(handoff.next(at: URL(string: address), progress: .google, blockedReturn: true) == nil)
        }
        #expect(!handoff.finished)
        handoff.stop()
        #expect(handoff.next(at: URL(string: "https://accounts.google.com/CheckCookie"), progress: .youtube) == nil)
        #expect(!YouTubeSignInSession.isYouTubePage(URL(string: "https://www.youtube.com/signin?next=%2F")))
    }

    @Test func anotherChallengeRequiresBothACancelledRedirectAndSignInEvidence() {
        let page = URL(string: "https://accounts.google.com/v3/signin/challenge/another")
        let home = URL(string: "https://www.youtube.com/")
        var handoff = Handoff()
        #expect(handoff.next(at: page, progress: .google) == nil)
        #expect(handoff.next(at: page, progress: .waiting, blockedReturn: true) == nil)
        #expect(handoff.next(at: page, progress: .google, blockedReturn: true) == .home)
        #expect(handoff.next(at: home, progress: .youtube) == nil)
        #expect(handoff.finished)
    }

    @Test func incompleteExpiredOrAmbiguousMarkersCannotTriggerRecovery() throws {
        let google = try ["SID", "HSID", "SAPISID"].map { try marker($0, ".google.com") }
        let login = try marker("LOGIN_INFO", ".youtube.com")
        let key = try marker("SAPISID", ".youtube.com")
        #expect(Handoff.Progress.detect([]) == .waiting)
        #expect(Handoff.Progress.detect(Array(google.dropLast())) == .waiting)
        #expect(Handoff.Progress.detect(google) == .google)
        #expect(Handoff.Progress.detect([key] + google) == .google)
        #expect(Handoff.Progress.detect([key, login] + google) == .youtube)
        #expect(Handoff.Progress.detect([key]) == .waiting)
        #expect(Handoff.Progress.detect([key, key, login]) == .waiting)
        for invalid in [try marker("SAPISID", ".youtube.com.evil.example"),
                        try marker("SAPISID", ".youtube.com", path: "/signin"),
                        try marker("SAPISID", ".youtube.com", secure: false),
                        try marker("SAPISID", ".youtube.com", expires: Date(timeIntervalSinceNow: -60))] {
            #expect(Handoff.Progress.detect([invalid, login]) == .waiting)
        }
    }

    @Test func webKitChangesWakeAStalledPageAndOnlyYouTubeIsAvailableToUseFeed() async throws {
        let session = YouTubeSignInSession(youtubeOnly: true)
        session.observeSignInChanges()
        let store = session.webView.configuration.websiteDataStore.httpCookieStore
        // WebKit may deliver a second write while the first snapshot is
        // being read. Consume that pending wakeup as the view does.
        var consumed: UInt = 0
        func awaitChange() async throws -> WKHTTPCookieStore {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while session.signInRevision == consumed && .now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(session.signInRevision > consumed, "No new change after revision \(consumed)")
            #expect(session.beginSignInCheck(revision: consumed) == nil)
            consumed = session.signInRevision
            return try #require(session.beginSignInCheck(revision: consumed))
        }
        #expect(await Handoff.Progress.read(from: store) == .waiting)
        let google = try ["SID", "HSID", "SAPISID"].map { try marker($0, ".google.com") }
        await store.setCookies(google)
        let googleChange = try await awaitChange()
        #expect(await Handoff.Progress.read(from: googleChange) == .google)
        #expect(await Handoff.youTubeCookies(in: store).isEmpty)
        let youtube = try ["SAPISID", "LOGIN_INFO"].map { try marker($0, ".youtube.com") }
        await store.setCookies(youtube)
        let youtubeChange = try await awaitChange()
        #expect(await Handoff.Progress.read(from: youtubeChange) == .youtube)
        let filtered = await Handoff.youTubeCookies(in: store)
        #expect(filtered.count == 2)
        #expect(filtered.allSatisfy { $0.domain == ".youtube.com" })
        await session.clear()
        session.cookiesDidChange(in: store)
        #expect(session.signInRevision == 0)
        #expect(await Handoff.Progress.read(from: session.webView.configuration.websiteDataStore.httpCookieStore) == .waiting)
    }

    @Test func downloaderDoesNotObserveChangesAndNewNavigationInvalidatesPendingChecks() async throws {
        let download = YouTubeSignInSession()
        download.observeSignInChanges()
        download.cookiesDidChange(in: download.webView.configuration.websiteDataStore.httpCookieStore)
        #expect(download.signInRevision == 0)
        #expect(download.beginSignInCheck(revision: 0) == nil)
        let session = YouTubeSignInSession(youtubeOnly: true)
        session.observeSignInChanges()
        let store = session.webView.configuration.websiteDataStore.httpCookieStore
        session.cookiesDidChange(in: store)
        let revision = session.signInRevision
        session.cookiesDidChange(in: store)
        #expect(revision == session.signInRevision)
        let view = session.webView
        let navigation = try #require(view.loadHTMLString("next", baseURL: nil))
        session.webView(view, didStartProvisionalNavigation: navigation)
        #expect(session.beginSignInCheck(revision: revision) == nil)
        await session.clear()
    }

    @Test func credentialsCanOnlyBeUsedOnYouTube() throws {
        for host in ["accounts.google.com", "accounts.youtube.com", "consent.google.com", "consent.youtube.com"] {
            let page = try #require(URL(string: "https://\(host)/"))
            #expect(YouTubeSignInSession.permitsSignIn(page))
            #expect(!YouTubeSignInSession.isYouTubePage(page))
        }
        for host in ["m.youtube.com", "www.youtube.com", "youtube.com"] {
            let page = try #require(URL(string: "https://\(host)/"))
            #expect(YouTubeSignInSession.isYouTubePage(page))
        }
        for address in ["https://youtube.com.example.org/", "http://www.youtube.com/", "https://www.youtube.com:8080/",
                        "https://example.org@youtube.com/", "https://accounts.google.com.example.org/"] {
            let page = try #require(URL(string: address))
            #expect(!YouTubeSignInSession.permitsSignIn(page))
            #expect(!YouTubeSignInSession.isYouTubePage(page))
        }
        #expect(!YouTubeSignInSession.isYouTubePage(nil))
    }

    @Test func redirectsClearErrorsAndStaleFailuresDoNotInterruptVerification() throws {
        let session = YouTubeSignInSession(youtubeOnly: true)
        let view = session.webView
        let first = try #require(view.loadHTMLString("first", baseURL: nil))
        let second = try #require(view.loadHTMLString("second", baseURL: nil))
        let timeout = URLError(.timedOut)
        session.webView(view, didStartProvisionalNavigation: first)
        session.webView(view, didFailProvisionalNavigation: first, withError: timeout)
        #expect(session.issue == .timeout && !session.loading)
        session.webView(view, didStartProvisionalNavigation: second)
        #expect(session.loading && session.issue == nil)
        session.webView(view, didFailProvisionalNavigation: first, withError: timeout)
        #expect(session.loading && session.issue == nil)
        session.webView(view, didFinish: second)
        #expect(!session.loading && session.issue == nil)
        session.webView(view, didFail: first, withError: timeout)
        session.webView(view, didFailProvisionalNavigation: nil, withError: timeout)
        #expect(session.issue == nil)
        session.webView(view, didStartProvisionalNavigation: second)
        session.webView(view, didFailProvisionalNavigation: second, withError: URLError(.cancelled))
        #expect(!session.loading && session.issue == nil)
    }

    @Test func browserDistinguishesConnectionFailuresFromCancelledRedirects() {
        typealias Issue = YouTubeSignInSession.PageIssue
        #expect(Issue(URLError(.notConnectedToInternet)) == .offline)
        #expect(Issue(URLError(.serverCertificateUntrusted)) == .secureConnection)
        #expect(Issue(URLError(.cancelled)) == nil)
        #expect(Issue(NSError(domain: "WebKitErrorDomain", code: 102)) == .interrupted)
        #expect(Issue(NSError(domain: "other", code: 102)) == .failed)
    }

    @Test func pageFailuresStayPrivateAndResetOnDismissal() async throws {
        let session = YouTubeSignInSession(youtubeOnly: true)
        let original = session.webView
        let load = try #require(original.loadHTMLString("step", baseURL: nil))
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost,
                            userInfo: [NSLocalizedDescriptionKey: "never display this text"])
        session.webView(original, didStartProvisionalNavigation: load)
        session.webView(original, didFail: load, withError: error)
        #expect(session.issue == .connection)
        #expect(session.issue?.message.contains("never display") == false)
        session.webViewWebContentProcessDidTerminate(original)
        #expect(session.issue == .closed && !session.onYouTube)
        await session.clear()
        session.webViewWebContentProcessDidTerminate(original)
        #expect(session.issue == nil && !session.loading && !session.onYouTube)
        #expect(session.webView !== original)
        #expect(!session.webView.configuration.websiteDataStore.isPersistent)
        #expect(session.webView.configuration.mediaTypesRequiringUserActionForPlayback == .all)
    }

    // Opt-in smoke test of the public landing pages. No form interaction,
    // page inspection, cookie export, or account connection.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ILLUCET_SIGNIN_PAGE_LIVE"] == "1"))
    func signedOutPagesUseOnePrivateBrowser() async throws {
        let session = YouTubeSignInSession(youtubeOnly: true)
        let browser = session.webView
        let store = browser.configuration.websiteDataStore
        try #require(!store.isPersistent)
        func settle() async throws {
            let start = ContinuousClock.now
            while session.loading && start.duration(to: .now) < .seconds(25) {
                try await Task.sleep(for: .milliseconds(50))
            }
            print("Public page load \(start.duration(to: .now))")
            try #require(!session.loading)
            try #require(session.issue == nil)
        }
        session.open()
        try await settle()
        #expect(session.location == "accounts.google.com")
        #expect(!session.onYouTube)
        #expect(await Handoff.Progress.read(from: store.httpCookieStore) == .waiting)
        session.openYouTube()
        try await settle()
        #expect(session.onYouTube)
        #expect(await Handoff.Progress.read(from: store.httpCookieStore) == .waiting)
        // Without an approved Google session this same journey must return
        // to Google and leave the user in control.
        session.open()
        try await settle()
        #expect(session.location == "accounts.google.com")
        #expect(!session.onYouTube)
        #expect(await Handoff.Progress.read(from: store.httpCookieStore) == .waiting)
        #expect(session.webView === browser)
        #expect(session.webView.configuration.websiteDataStore === store)
        await session.clear()
        #expect(session.webView.configuration.websiteDataStore !== store)
    }
}
