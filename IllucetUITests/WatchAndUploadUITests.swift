import XCTest

@MainActor
final class WatchAndUploadUITests: XCTestCase {
    private func open(_ tab: String, live: Bool = false, feed: Bool = false, extras: [String] = []) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-empty-state", "--ui-polish-reset",
                               "--ui-dark-appearance", "--ui-tab=\(tab)"] + extras
        if live { app.launchEnvironment["ILLUCET_WATCH_LIVE"] = "1" }
        if ProcessInfo.processInfo.environment["ILLUCET_SEARCH_LIVE"] == "1" {
            app.launchEnvironment["ILLUCET_SEARCH_LIVE"] = "1"
        }
        if feed {
            app.launchEnvironment["ILLUCET_FEED_LIVE"] = "1"
            if ProcessInfo.processInfo.environment["ILLUCET_CHANNEL_LIVE"] == "1" {
                app.launchEnvironment["ILLUCET_CHANNEL_LIVE"] = "1"
            }
        }
        app.launch()
        XCTAssertTrue(waitForWorkspaceShell(app))
        return app
    }

    private func capture(_ element: XCUIElement, _ name: String) {
        // A landscape window can still be attached to a portrait display.
        // Cropping the window in screen coordinates cuts off half the movie.
        let wholeScreen = element is XCUIApplication && element.frame.width > element.frame.height
        let picture = XCTAttachment(screenshot: wholeScreen ? XCUIScreen.main.screenshot() : element.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func waitFor(_ element: XCUIElement, label: String, timeout: TimeInterval = 6) -> Bool {
        let predicate = NSPredicate(format: "label == %@", label)
        let result = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [result], timeout: timeout) == .completed
    }

    private func revealMovieControls(_ app: XCUIApplication) {
        if app.buttons["watch.close"].exists { return }
        app.descendants(matching: .any)["watch.videoSurface"]
            .coordinate(withNormalizedOffset: .init(dx: 0.14, dy: 0.34)).tap()
        XCTAssertTrue(app.buttons["watch.close"].waitForExistence(timeout: 2))
    }

    private func dismissMovie(_ app: XCUIApplication) {
        app.buttons["watch.close"].tap()
        let close = app.buttons["watch.miniClose"]
        if close.waitForExistence(timeout: 1) { close.tap() }
    }

    func testArrowMinimizesPlayingMovieAndRestores() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let play = app.buttons["watch.playPause"]
        if play.label == "Play" { play.tap() }
        XCTAssertTrue(waitFor(play, label: "Pause"))
        app.buttons["watch.close"].tap()
        let mini = app.buttons["watch.miniPlay"]
        XCTAssertTrue(mini.waitForExistence(timeout: 4))
        XCTAssertEqual(mini.label, "Pause")
        capture(app, "Arrow minimized")
        app.buttons["watch.miniClose"].tap()
        XCTAssertTrue(mini.waitForNonExistence(timeout: 3))
    }

    func testSearchHistoryFiltersAndLink() {
        continueAfterFailure = false
        let app = open("watch")
        app.buttons["watch.showSearch"].tap()
        let input = app.textFields["watch.search"]
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        input.tap()
        input.typeText("Blender")
        let predicted = app.buttons.matching(identifier: "watch.suggestion").firstMatch.waitForExistence(timeout: 4)
        capture(app, "Offline suggestions")
        XCTAssertTrue(predicted)
        input.typeText("\n")
        XCTAssertTrue(app.buttons["watch.viewResultChannel"].waitForExistence(timeout: 5))
        app.buttons["watch.filters"].tap()
        let choice = app.buttons["watch.filter.type.videos"]
        XCTAssertTrue(choice.waitForExistence(timeout: 4))
        choice.tap()
        XCTAssertTrue(choice.isSelected)
        capture(app, "Search filters")
        app.buttons["watch.applyFilters"].tap()
        XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["watch.viewResultChannel"].exists)
        app.buttons["watch.clearSearch"].tap()
        XCTAssertTrue(app.buttons["watch.recentSearch"].waitForExistence(timeout: 3))
        input.typeText("youtu.be/YE7VzlLtp-4\n")
        XCTAssertTrue(app.buttons["watch.playPause"].waitForExistence(timeout: 6))
        dismissMovie(app)
        XCTAssertTrue(app.buttons["watch.leaveSearch"].waitForExistence(timeout: 3))
        app.buttons["watch.leaveSearch"].tap()
        XCTAssertTrue(app.buttons["watch.showSearch"].waitForExistence(timeout: 4))
    }

    func testCorrectedVideoLinkLeavesNoStaleErrorBehindPlayer() {
        continueAfterFailure = false
        let app = open("watch")
        app.buttons["watch.showSearch"].tap()
        let input = app.textFields["watch.search"]
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        input.tap()
        input.typeText("ttps://youtu.be/YE7VzlLtp-4\n")
        let message = app.staticTexts["Enter a YouTube video link or a shorter search."]
        XCTAssertTrue(message.waitForExistence(timeout: 4))
        app.buttons["watch.clearSearch"].tap()
        input.typeText("https://youtu.be/YE7VzlLtp-4\n")
        XCTAssertTrue(app.buttons["watch.playPause"].waitForExistence(timeout: 6))
        dismissMovie(app)
        XCTAssertTrue(app.buttons["watch.showSearch"].waitForExistence(timeout: 4))
        XCTAssertFalse(message.exists)
    }

    func testAuthorizedCreatorSearch() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ILLUCET_SEARCH_LIVE"] == "1")
        continueAfterFailure = false
        let app = open("watch")
        defer { XCUIDevice.shared.orientation = .portrait }
        if app.frame.width > 700 { XCUIDevice.shared.orientation = .landscapeLeft }
        app.buttons["watch.showSearch"].tap()
        let input = app.textFields["watch.search"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("mkbhd")
        XCTAssertTrue(app.buttons.matching(identifier: "watch.suggestion").firstMatch.waitForExistence(timeout: 12))
        capture(app, "Public suggestions")
        input.typeText("\n")
        XCTAssertTrue(app.buttons["watch.viewResultChannel"].waitForExistence(timeout: 22))
        XCTAssertTrue(app.staticTexts["Latest videos"].waitForExistence(timeout: 18))
        let shelf = app.staticTexts["Shorts"].firstMatch
        XCTAssertTrue(shelf.waitForExistence(timeout: 12))
        Thread.sleep(forTimeInterval: 2)
        capture(app, "Creator match")
        app.buttons["watch.clearSearch"].tap()
        input.typeText("mrwhosetheboss tech\n")
        XCTAssertTrue(app.buttons["watch.viewResultChannel"].waitForExistence(timeout: 22))
        let poster = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.poster.'")).firstMatch
        XCTAssertTrue(poster.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        capture(app, "Creator and topic")
        app.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        capture(app, "Search Shorts shelf")
        app.buttons["watch.filters"].tap()
        app.buttons["watch.filter.type.channels"].tap()
        capture(app, "Channel filter")
        app.buttons["watch.applyFilters"].tap()
        let channels = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.resultChannel.'"))
        XCTAssertTrue(channels.element(boundBy: 1).waitForExistence(timeout: 22))
        XCTAssertFalse(poster.exists)
        capture(app, "Filtered channels")
    }

    func testAuthorizedBigBuckBunnyPlayback() throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_WATCH_LIVE"] == "1" else {
            throw XCTSkip("Run the separate opt-in watch-live check.")
        }
        let app = open("watch", live: true)
        let sample = app.buttons["watch.video.YE7VzlLtp-4"]
        // The only video permitted to play with sound in this test.
        let speaker = app.buttons["watch.previewSound"]
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        guard speaker.waitForExistence(timeout: 32) else {
            capture(app, "Missing preview controls")
            return XCTFail("Sample preview did not play")
        }
        XCTAssertEqual(speaker.label, "Unmute preview")
        let timeline = app.descendants(matching: .any)["watch.previewTimeline"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 4))
        let cardWidth = UIDevice.current.userInterfaceIdiom == .pad ? (app.frame.width - 44) / 2 : app.frame.width
        XCTAssertEqual(timeline.frame.width, cardWidth, accuracy: 2)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        let frame = app.buttons["watch.previewVideo"].frame
        XCTAssertEqual(timeline.frame.maxY, frame.maxY, accuracy: 2)
        XCTAssertEqual(frame.width, cardWidth, accuracy: 2)
        speaker.tap()
        XCTAssertTrue(waitFor(speaker, label: "Mute preview"))
        timeline.coordinate(withNormalizedOffset: .init(dx: 0.47, dy: 0.83)).tap()
        let sought = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH '4:'"), object: timeline)
        XCTAssertEqual(XCTWaiter.wait(for: [sought], timeout: 10), .completed)
        XCTAssertTrue(waitFor(speaker, label: "Mute preview"))
        capture(app, "Sample preview after seek")
        speaker.tap()
        XCTAssertTrue(waitFor(speaker, label: "Unmute preview"))
        let scrubStart = timeline.coordinate(withNormalizedOffset: .init(dx: 0.47, dy: 0.86))
        let destination = timeline.coordinate(withNormalizedOffset: .init(dx: 0.23, dy: 0.86))
        scrubStart.press(forDuration: 0.15, thenDragTo: destination)
        let dragged = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH '2:'"), object: timeline)
        XCTAssertEqual(XCTWaiter.wait(for: [dragged], timeout: 10), .completed)
        XCTAssertTrue(waitFor(speaker, label: "Unmute preview"))
        capture(app, "Sample preview remuted")
        app.buttons["watch.showSearch"].tap()
        XCTAssertTrue(speaker.waitForNonExistence(timeout: 5))
        let search = app.textFields["watch.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("YE7VzlLtp-4\n")
        XCTAssertTrue(app.buttons["watch.filters"].waitForExistence(timeout: 6))
        if !sample.waitForExistence(timeout: 22) {
            capture(app, "Live search unavailable")
            XCTFail("The guest search did not return the authorized video ID.")
            app.buttons["watch.leaveSearch"].tap()
        }
        guard sample.waitForExistence(timeout: 3) else { return XCTFail("Missing video") }
        capture(app, "Guest search for Big Buck Bunny")
        sample.tap()
        continueAfterFailure = false
        let playPause = app.buttons["watch.playPause"]
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        let scrubber = app.descendants(matching: .any)["watch.timeline"]
        guard surface.waitForExistence(timeout: 45), scrubber.waitForExistence(timeout: 8) else {
            capture(app, "Player unavailable")
            return XCTFail("The native movie did not become ready")
        }
        func seconds() -> Int {
            let time = (scrubber.value as? String ?? "").prefix(while: { $0 != " " })
            return time.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
        }
        let advancing = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value MATCHES %@", "0:(0[2-9]|[1-5][0-9]) of .*"), object: scrubber)
        XCTAssertEqual(XCTWaiter.wait(for: [advancing], timeout: 15), .completed)
        let reveal = surface.coordinate(withNormalizedOffset: .init(dx: 0.18, dy: 0.32))
        XCTAssertTrue(playPause.waitForNonExistence(timeout: 6))
        capture(app, "Streaming Big Buck Bunny")
        reveal.tap()
        XCTAssertTrue(playPause.waitForExistence(timeout: 2))
        capture(app, "Native controls")
        reveal.tap()
        XCTAssertTrue(playPause.waitForNonExistence(timeout: 1.5))
        let normal = seconds()
        let start = ProcessInfo.processInfo.systemUptime
        surface.coordinate(withNormalizedOffset: .init(dx: 0.27, dy: 0.42)).press(forDuration: 4.5)
        let advanced = seconds() - normal
        let wall = ProcessInfo.processInfo.systemUptime - start
        print("Observed \(advanced)s of playback in \(wall)s including a 4.5s hold.")
        XCTAssertGreaterThan(Double(advanced), wall + 1.5)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1×'"), object: surface)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 4), .completed)
        holdAndSlide(surface)
        capture(app, "Speed locked on the film")
        XCTAssertEqual(surface.value as? String, "2×")
        holdAndSlide(surface)
        XCTAssertEqual(surface.value as? String, "1×")
        XCTAssertFalse(app.descendants(matching: .any)["watch.mini"].exists)
        if !playPause.exists { reveal.tap() }
        XCTAssertTrue(playPause.waitForExistence(timeout: 2))
        playPause.tap()
        XCTAssertTrue(waitFor(playPause, label: "Play"))
        let before = seconds()
        doubleTapForward(app)
        XCTAssertEqual(seconds() - before, 10, accuracy: 1)
        app.buttons["watch.fullScreen"].tap()
        XCTAssertTrue(app.buttons["watch.description"].waitForNonExistence(timeout: 2))
        capture(app, "Full screen movie")
        app.buttons["watch.fullScreen"].tap()
        XCTAssertTrue(app.buttons["watch.description"].waitForExistence(timeout: 3))
        app.buttons["watch.options"].tap()
        XCTAssertTrue(app.buttons["watch.rate"].waitForExistence(timeout: 4))
        let resolution = app.descendants(matching: .any)["watch.resolution"]
        XCTAssertTrue(resolution.waitForExistence(timeout: 3))
        if let value = resolution.value as? String { print("Movie settings reported \(value)") }
        capture(app, "Movie settings")
        app.buttons["Done"].tap()
        scrubber.coordinate(withNormalizedOffset: .init(dx: 88.5 / 596, dy: 0.78)).tap()
        let saved = seconds()
        XCTAssertEqual(saved, 88, accuracy: 1)
        dismissMovie(app)
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        let poster = app.buttons["watch.poster.YE7VzlLtp-4"]
        XCTAssertTrue(poster.waitForExistence(timeout: 4))
        XCTAssertTrue((poster.value as? String ?? "").hasPrefix("1:\(saved - 60) of 9:5"))
        capture(app, "Saved position on sample thumbnail")
        app.buttons["watch.leaveSearch"].tap()
        XCTAssertTrue(timeline.waitForExistence(timeout: 35))
        let resumed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value MATCHES %@", "1:(2[6-9]|3[0-5]) of .*"), object: timeline)
        XCTAssertEqual(XCTWaiter.wait(for: [resumed], timeout: 5), .completed)
        XCTAssertTrue(waitFor(speaker, label: "Unmute preview"))
        capture(app, "Preview resumes at saved time")
        // A resumed position alone does not qualify. Let the muted preview
        // actually advance for longer than ten seconds before opening it.
        Thread.sleep(forTimeInterval: 11)
        app.buttons["watch.previewVideo"].tap()
        let restart = app.buttons["watch.startOver"]
        guard restart.waitForExistence(timeout: 8) else {
            capture(app, "Missing preview restart")
            return XCTFail("Start over did not appear after preview playback")
        }
        XCTAssertGreaterThanOrEqual(seconds(), saved + 9)
        restart.tap()
        let restarted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value MATCHES %@", "0:0[0-9] of .*"), object: scrubber)
        XCTAssertEqual(XCTWaiter.wait(for: [restarted], timeout: 5), .completed)
        let afterRestart = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value MATCHES %@", "0:(0[2-9]|1[0-5]) of .*"), object: scrubber)
        XCTAssertEqual(XCTWaiter.wait(for: [afterRestart], timeout: 8), .completed,
                       "Start over should play past zero without another tap")
        XCTAssertTrue(playPause.waitForNonExistence(timeout: 10))

        func switchApps(_ title: String) -> Int {
            let before = seconds()
            XCUIDevice.shared.press(.home)
            let away = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.state == .runningBackground || app.state == .runningBackgroundSuspended
            }, object: app)
            let result = XCTWaiter.wait(for: [away], timeout: 5)
            RunLoop.current.run(until: .now.addingTimeInterval(5))
            let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            picture.name = title
            picture.lifetime = .keepAlways
            add(picture)
            // iPadOS may still report the PiP owner as foreground while the
            // Home Screen is visible. Verify the Home Screen independently.
            if result != .completed || app.state == .runningForeground {
                let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
                XCTAssertTrue(home.icons.firstMatch.waitForExistence(timeout: 3), "Home Screen was not visible")
                XCTAssertTrue(home.icons.firstMatch.isHittable)
            } else {
                XCTAssertTrue(app.state == .runningBackground || app.state == .runningBackgroundSuspended)
            }
            app.activate()
            XCTAssertTrue(scrubber.waitForExistence(timeout: 6))
            let change = seconds() - before
            print("\(title) advanced \(change)s during a five-second trip to the Home Screen.")
            return change
        }

        // Automatic PiP also depends on device capability and the user's iOS
        // setting. Capture the actual result separately from background audio.
        _ = switchApps("Automatic Picture in Picture")
        revealMovieControls(app)
        if playPause.label == "Play" { playPause.tap() }
        app.buttons["watch.navigation.home"].tap()
        let mini = app.descendants(matching: .any)["watch.mini"]
        XCTAssertTrue(mini.waitForExistence(timeout: 4))
        capture(app, "Live mini player")
        openWatchSettings(app)
        XCTAssertTrue(app.buttons["watch.settingsAccount"].waitForExistence(timeout: 4),
                      "Automatic PiP should return to the app without covering the settings button")
        let background = app.buttons["watch.background"]
        for _ in 0..<3 where !background.exists || !background.isHittable { app.swipeUp() }
        if !background.exists { capture(app, "Background setting not found") }
        XCTAssertTrue(background.waitForExistence(timeout: 4))
        background.tap()
        XCTAssertTrue(app.switches["watch.automaticPiP"].waitForExistence(timeout: 4))
        app.switches["watch.automaticPiP"].coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(app.switches["watch.automaticPiP"].value as? String, "0")
        let audio = app.switches["watch.backgroundAudio"]
        XCTAssertEqual(audio.value as? String, "0")
        audio.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(audio.value as? String, "1")
        capture(app, "Listen with the screen locked")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        mini.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.43)).tap()
        XCTAssertTrue(surface.waitForExistence(timeout: 4))
        XCTAssertTrue(playPause.waitForNonExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(switchApps("Audio without Picture in Picture"), 4)
        revealMovieControls(app)
        if playPause.label == "Pause" { playPause.tap() }
        app.buttons["watch.options"].tap()
        let web = app.buttons["watch.embedded"]
        if !web.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(web.waitForExistence(timeout: 5))
        capture(app, "Native playback options")
        let quality = app.buttons["watch.movieQuality"]
        if quality.exists {
            quality.tap()
            capture(app, "Available resolutions")
            if app.buttons["360p"].exists {
                app.buttons["360p"].tap()
                XCTAssertEqual(quality.value as? String, "360p")
            } else { app.buttons["Auto"].tap() }
        }
        if !web.isHittable { app.swipeUp() }
        web.tap()
        XCTAssertTrue(surface.waitForNonExistence(timeout: 5))
        let gear = app.buttons["watch.options"]
        XCTAssertTrue(gear.waitForExistence(timeout: 4))
        gear.tap()
        let native = app.buttons["watch.native"]
        XCTAssertTrue(native.waitForExistence(timeout: 4))
        capture(app, "Return to Illucet")
        if !native.isHittable { app.swipeUp() }
        native.tap()
        XCTAssertTrue(surface.waitForExistence(timeout: 5))
        XCTAssertTrue(scrubber.waitForExistence(timeout: 40))
        revealMovieControls(app)
        gear.tap()
        if !web.isHittable { app.swipeUp() }
        web.tap()
        XCTAssertTrue(surface.waitForNonExistence(timeout: 5))
        let upper = app.coordinate(withNormalizedOffset: .init(dx: 0.28, dy: 0.164))
        upper.press(forDuration: 0.065, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.28, dy: 0.36)))
        XCTAssertTrue(mini.waitForExistence(timeout: 8))
    }
}

extension WatchAndUploadUITests {
    func testVisibilityAndAccountSeparation() {
        let app = open("upload")
        let privacy = app.segmentedControls["upload.visibility"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 5))
        XCTAssertTrue(privacy.buttons["Unlisted"].isSelected)
        capture(app, "Upload with unlisted visibility")
        privacy.buttons["Public"].tap()
        let link = app.switches["Show share link"]
        XCTAssertTrue(link.waitForExistence(timeout: 3))
        link.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
        privacy.buttons["Private"].tap()
        XCTAssertFalse(link.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'No link is shown'")).firstMatch.exists)
        privacy.buttons["Public"].tap()
        XCTAssertEqual(link.value as? String, "0")
        app.buttons["upload.defaults"].tap()
        XCTAssertTrue(app.switches["upload.quick"].waitForExistence(timeout: 4))
        capture(app, "Public upload defaults")
        app.buttons["Done"].tap()
        app.buttons["upload.account"].tap()
        XCTAssertTrue(app.navigationBars["YouTube Upload"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["youtube.connect"].isEnabled)
        capture(app, "Upload connection")
        app.buttons["Done"].tap()
        selectWorkspaceTab("Settings", in: app)
        XCTAssertTrue(app.buttons["settings.accounts"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["settings.upload"].exists)
        XCTAssertFalse(app.buttons["settings.watch"].exists)
        capture(app, "Settings connections")
        selectWorkspaceTab("Watch", in: app)
        openWatchSettings(app)
        app.buttons["watch.settingsAccount"].tap()
        XCTAssertTrue(app.navigationBars["Flow account"].waitForExistence(timeout: 3))
        // Each account must start with its own empty client field. A local
        // example enables the button without opening a real login session.
        let client = app.textFields["youtube.clientID"]
        XCTAssertTrue(client.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["youtube.connect"].isEnabled)
        client.tap()
        client.typeText("123456-test.apps.googleusercontent.com")
        XCTAssertTrue(app.buttons["youtube.connect"].isEnabled)
    }

    func testShortsSearchPlaybackChaptersAndRecent() {
        continueAfterFailure = false
        let app = open("watch")
        let sample = app.buttons["watch.video.YE7VzlLtp-4"]
        let short = app.buttons["watch.video.sampleShort"]
        XCTAssertTrue(sample.waitForExistence(timeout: 5))
        openWatchSettings(app)
        let shorts = app.switches["watch.shorts"]
        XCTAssertTrue(shorts.waitForExistence(timeout: 4))
        shorts.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
        capture(app, "Watch preferences")
        app.buttons["Done"].tap()
        XCTAssertFalse(app.buttons["watch.navigation.shorts"].exists)
        app.buttons["watch.navigation.home"].tap()
        XCTAssertTrue(short.waitForNonExistence(timeout: 3))
        watchSection("Subscriptions", in: app)
        XCTAssertTrue(app.buttons["watch.connect"].waitForExistence(timeout: 4))
        watchSection("For you", in: app)
        app.buttons["watch.showSearch"].tap()
        let search = app.textFields["watch.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.tap()
        search.typeText("Bunny\n")
        XCTAssertTrue(sample.waitForExistence(timeout: 3))
        sample.tap()
        let play = app.buttons["watch.playPause"]
        XCTAssertTrue(play.waitForExistence(timeout: 3))
        capture(app, "Long video preview")
        play.tap()
        doubleTapForward(app)
        XCTAssertTrue(waitFor(app.staticTexts["watch.elapsed"], label: "0:10"))
        XCTAssertFalse(app.switches["watch.sponsor"].exists)
        XCTAssertFalse(app.buttons["watch.chapter.0"].exists)
        revealMovieControls(app)
        app.buttons["watch.options"].tap()
        app.switches["watch.sponsor"].coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Sample segments for this video."].waitForExistence(timeout: 3))
        app.buttons["Done"].tap()
        revealMovieControls(app)
        app.buttons["watch.playPause"].tap()
        capture(app, "Watch with chapter markers")
        app.buttons["watch.chapters"].tap()
        XCTAssertTrue(app.buttons["watch.chapter.45"].waitForExistence(timeout: 4))
        capture(app, "Chapters on demand")
        app.buttons["Done"].tap()
        dismissMovie(app)
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        app.buttons["watch.leaveSearch"].tap()
        watchSection("Recent", in: app)
        XCTAssertTrue(sample.waitForExistence(timeout: 3))
        sample.tap()
        XCTAssertTrue(waitFor(app.staticTexts["watch.elapsed"], label: "0:10"))
        dismissMovie(app)
    }

    func testPhotosVideoReachesReviewWithoutSignIn() throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_PICKER_FIXTURE"] == "1" else {
            throw XCTSkip("Requires a simulator with a generated three-second clip.")
        }
        let app = open("upload")
        let photos = app.buttons["upload.photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 4))
        photos.tap()
        let clip = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] '3 seconds' OR label CONTAINS '0:03'")).firstMatch
        _ = clip.waitForExistence(timeout: 5)
        capture(app, "Photos video picker")
        if clip.exists { clip.tap() }
        else {
            // The first iOS 27 privacy card pushes the single seeded movie down.
            // Its remote view doesn't consistently expose a duration label.
            app.coordinate(withNormalizedOffset: .init(dx: 0.15, dy: 0.40)).tap()
        }
        guard app.navigationBars["Review upload"].waitForExistence(timeout: 12) else {
            capture(app, "Photos video after selection")
            return XCTFail("Photos did not return a movie")
        }
        XCTAssertFalse(app.buttons["upload.submit"].isEnabled)
        capture(app, "Review upload from Photos")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(photos.waitForExistence(timeout: 3))
    }

    func testFilesVideoReachesReviewWithoutSignIn() throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_PICKER_FIXTURE"] == "1" else {
            throw XCTSkip("Requires a simulator with Illucet-sample.mp4 in On My iPhone.")
        }
        let app = open("upload")
        let files = app.buttons["upload.files"]
        XCTAssertTrue(files.waitForExistence(timeout: 4))
        files.tap()
        let browse = app.buttons["Browse"]
        XCTAssertTrue(browse.waitForExistence(timeout: 6))
        browse.tap()
        let onDevice = app.staticTexts["On My iPhone"].firstMatch
        let clip = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH 'Illucet-sample'")).firstMatch
        if onDevice.waitForExistence(timeout: 2), onDevice.isHittable { onDevice.tap() }
        _ = clip.waitForExistence(timeout: 4)
        capture(app, "Files movie picker")
        guard clip.exists else {
            return XCTFail("The local test movie was not visible in Files")
        }
        clip.tap()
        if app.buttons["Open"].waitForExistence(timeout: 2) { app.buttons["Open"].tap() }
        XCTAssertTrue(app.navigationBars["Review upload"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["upload.submit"].isEnabled)
        capture(app, "Review upload from Files")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(files.waitForExistence(timeout: 3))
    }
}

extension WatchAndUploadUITests {
    private func openWatchSettings(_ app: XCUIApplication) {
        let avatar = app.buttons["watch.navigation.you"]
        XCTAssertTrue(avatar.waitForExistence(timeout: 4))
        if !avatar.isSelected { avatar.tap() }
        app.buttons["watch.settings"].tap()
        XCTAssertTrue(app.navigationBars["Flow settings"].waitForExistence(timeout: 4))
    }

    private func revealSetting(_ row: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            if row.exists && row.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(row.exists && row.isHittable, "Setting was unreachable after scrolling")
    }

    func testDraggingAMovieOntoDownloadOpensReviewInUpload() {
        let app = open("download", extras: ["--ui-drag-movie"])
        let source = app.descendants(matching: .any)["fixture.dragMovie"].firstMatch
        guard source.waitForExistence(timeout: 8) else {
            capture(app, "Drag source not ready")
            return XCTFail("The generated drag clip is missing")
        }
        let target = app.coordinate(withNormalizedOffset: .init(dx: 0.66, dy: 0.30))
        source.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.8, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 2)
        guard app.navigationBars["Review upload"].waitForExistence(timeout: 8) else {
            capture(app, "Drag result")
            return XCTFail("Dropping a movie did not show review")
        }
        XCTAssertTrue(app.segmentedControls["upload.visibility"].buttons["Unlisted"].firstMatch.isSelected)
        app.buttons["upload.customize"].tap()
        XCTAssertTrue(app.staticTexts["Quality, Original"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Resolution"].exists)
        XCTAssertTrue(app.staticTexts["Frame rate"].exists)
        capture(app, "Original upload quality")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Upload"].waitForExistence(timeout: 4))
    }

    func testOnlyShareableReceiptHasLinkControls() {
        let app = open("upload", extras: ["--ui-upload-receipts"])
        let copy = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'upload.copy.'"))
        let share = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'upload.share.'"))
        if !copy.firstMatch.waitForExistence(timeout: 3) || !copy.firstMatch.isHittable { app.swipeUp() }
        XCTAssertTrue(copy.firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(share.firstMatch.waitForExistence(timeout: 3))
        if !app.staticTexts["Public sample"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Public sample"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Private sample"].exists)
        XCTAssertEqual(copy.count, 1)
        XCTAssertEqual(share.count, 1)
        let tab = app.buttons["navigation.download"]
        if tab.exists {
            let footer = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Switch apps or lock'")).firstMatch
            for _ in 0..<3 {
                if footer.exists, footer.frame.maxY < tab.frame.minY { break }
                app.swipeUp()
            }
            XCTAssertTrue(footer.exists)
            XCTAssertLessThan(footer.frame.maxY, tab.frame.minY)
        }
        capture(app, "Example completed uploads")
    }
}

extension WatchAndUploadUITests {
    private func watchSection(_ label: String, in app: XCUIApplication) {
        app.buttons["watch.sections"].tap()
        app.buttons[label].tap()
    }

    private func pullToRefresh(_ app: XCUIApplication) {
        app.buttons["watch.navigation.home"].tap()
        let search = app.buttons["watch.showSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        XCTAssertTrue(search.isHittable)
        feedDrag(app, from: UIDevice.current.userInterfaceIdiom == .pad ? 0.18 : 0.085, to: 0.82)
    }

    private func feedDrag(_ app: XCUIApplication, from: Double, to: Double) {
        let start = app.coordinate(withNormalizedOffset: .init(dx: 0.46, dy: from))
        let end = app.coordinate(withNormalizedOffset: .init(dx: 0.46, dy: to))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.35)
    }

    func testWatchBarScrubsBetweenFeedProfileAndShorts() {
        let app = open("watch")
        let home = app.buttons["watch.navigation.home"]
        let profile = app.buttons["watch.navigation.you"]
        let shorts = app.buttons["watch.navigation.shorts"]
        let exit = app.buttons["watch.navigation.exit"]
        XCTAssertTrue(home.waitForExistence(timeout: 4))
        XCTAssertEqual(home.frame.width, profile.frame.width, accuracy: 1)
        XCTAssertEqual(home.frame.width, shorts.frame.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(shorts.frame.height, 44)
        XCTAssertEqual(shorts.label, "Shorts")
        capture(app, "Watch bar in Home")
        for (start, end) in [(home, profile), (profile, shorts), (shorts, home), (home, exit)] {
            XCTAssertTrue(start.isSelected)
            let leaving = end.identifier == "watch.navigation.exit"
            start.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.12, thenDragTo: end.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
            let active = leaving ? app.buttons["navigation.download"] : end
            XCTAssertTrue(active.waitForExistence(timeout: 5))
            XCTAssertTrue(active.isSelected)
            if active.identifier == "watch.navigation.shorts" { capture(app, "Watch bar in Shorts") }
        }
    }

    func testImmediateFlowExitDoesNotSelectProfileDuringLaunch() throws {
        continueAfterFailure = false
        let app = open("download", extras: ["-UIPreferredContentSizeCategoryName",
                                             "UICTContentSizeCategoryAccessibilityLarge"])
        try XCTSkipUnless(app.frame.width < 700, "Exercises the phone launcher")
        let launcher = app.buttons["navigation.watch"]
        let exit = app.buttons["watch.navigation.exit"]
        for _ in 0..<3 {
            XCTAssertTrue(launcher.waitForExistence(timeout: 4))
            launcher.tap()
            // Tap as soon as the new bar appears, before the feed has settled.
            exit.tap()
            XCTAssertTrue(app.buttons["navigation.upload"].waitForExistence(timeout: 4))
            XCTAssertFalse(exit.exists)
        }
    }

    func testWatchLaunchAndExitReplaceBothBars() {
        let app = open("download")
        let home = app.buttons["watch.navigation.home"]
        let exit = app.buttons["watch.navigation.exit"]
        let queue = app.buttons["navigation.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        capture(app, "Watch launcher")
        for fromSettings in [false, true] {
            if fromSettings { selectWorkspaceTab("Settings", in: app) }
            selectWorkspaceTab("Watch", in: app)
            XCTAssertTrue(home.waitForExistence(timeout: 5))
            XCTAssertTrue(home.isSelected)
            XCTAssertFalse(queue.exists)
            XCTAssertFalse(app.buttons["navigation.watch"].exists)
            XCTAssertFalse(app.buttons["Open Flow"].exists)
            XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].waitForExistence(timeout: 5))
            if !fromSettings { capture(app, "Watch home") }
            exit.tap()
            XCTAssertTrue(queue.waitForExistence(timeout: 5))
            XCTAssertTrue(queue.isHittable)
            XCTAssertFalse(home.exists)
        }
    }

    func testWatchMiniAppKeepsHistoryAndExitsToDownload() {
        let app = open("download")
        selectWorkspaceTab("Watch", in: app)
        let home = app.buttons["watch.navigation.home"]
        let shorts = app.buttons["watch.navigation.shorts"]
        let profile = app.buttons["watch.navigation.you"]
        let exit = app.buttons["watch.navigation.exit"]
        XCTAssertTrue(home.waitForExistence(timeout: 4))
        XCTAssertTrue(home.isSelected)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.navigation.'")).count, 4)
        XCTAssertFalse(app.buttons["navigation.download"].exists)
        XCTAssertFalse(app.buttons["watch.settings"].exists)
        XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].waitForExistence(timeout: 5))
        app.buttons["watch.save.YE7VzlLtp-4"].tap()
        app.buttons["watch.video.YE7VzlLtp-4"].tap()
        app.buttons["watch.playPause"].tap()
        doubleTapForward(app)
        XCTAssertTrue(waitFor(app.staticTexts["watch.elapsed"], label: "0:10"))
        dismissMovie(app)
        shorts.tap()
        XCTAssertTrue(waitFor(app.buttons["watch.description"], label: "Sketchbook in motion"))
        XCTAssertTrue(shorts.isSelected)
        app.buttons["watch.playPause"].tap()
        let clipProgress = app.descendants(matching: .any)["watch.timeline"]
        clipProgress.coordinate(withNormalizedOffset: .init(dx: 0.42, dy: 0.5)).tap()
        profile.tap()
        XCTAssertTrue(app.buttons["watch.settings"].waitForExistence(timeout: 4))
        XCTAssertTrue(profile.isSelected)
        XCTAssertTrue(app.buttons["watch.resume.YE7VzlLtp-4"].exists)
        XCTAssertTrue(app.buttons["watch.resume.sampleShort"].exists)
        XCTAssertFalse(app.buttons["watch.playPause"].exists)
        capture(app, "Watch profile")
        app.buttons["watch.signIn"].tap()
        XCTAssertTrue(app.navigationBars["Flow account"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["youtube.connect"].isEnabled)
        capture(app, "Watch sign in")
        app.buttons["Done"].tap()
        app.buttons["watch.history"].tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 4))
        capture(app, "History detail")
        let film = app.buttons["watch.history.YE7VzlLtp-4"]
        let clip = app.buttons["watch.history.sampleShort"]
        XCTAssertTrue(film.exists && clip.exists)
        app.buttons["watch.historyFilter.Shorts"].tap()
        XCTAssertTrue(clip.exists && !film.exists)
        app.buttons["watch.historyFilter.All"].tap()
        let query = app.textFields["watch.historyQuery"]
        query.tap()
        query.typeText("blender\n")
        XCTAssertTrue(film.exists && !clip.exists)
        capture(app, "Search watch history")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["watch.resume.YE7VzlLtp-4"].tap()
        XCTAssertTrue(waitFor(app.staticTexts["watch.elapsed"], label: "0:10"))
        dismissMovie(app)
        app.buttons["watch.profileSearch"].tap()
        XCTAssertTrue(app.textFields["watch.search"].waitForExistence(timeout: 4))
        app.buttons["watch.leaveSearch"].tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 4))
        exit.tap()
        XCTAssertTrue(app.buttons["navigation.download"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["navigation.download"].isSelected)
        XCTAssertFalse(home.exists)
        capture(app, "Exit returns to Download")
    }

    func testShortsBackRequiresARightwardEdgeDrag() {
        continueAfterFailure = false
        let app = open("watch")
        let shorts = app.buttons["watch.navigation.shorts"]
        XCTAssertTrue(shorts.waitForExistence(timeout: 5))
        shorts.tap()
        let surface = app.buttons["watch.playPause"]
        XCTAssertTrue(surface.waitForExistence(timeout: 5))
        let title = app.buttons["watch.description"]
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        let first = title.label
        let middle = surface.coordinate(withNormalizedOffset: .init(dx: 0.32, dy: 0.38))
        let right = surface.coordinate(withNormalizedOffset: .init(dx: 0.82, dy: 0.38))
        middle.press(forDuration: 0.06, thenDragTo: right)
        XCTAssertTrue(shorts.isSelected)
        XCTAssertEqual(title.label, first)

        // A vertical swipe starting near the left edge must still page forward.
        func edge(_ y: CGFloat) -> XCUICoordinate {
            surface.coordinate(withNormalizedOffset: .init(dx: 0, dy: y))
                .withOffset(CGVector(dx: 12, dy: 0))
        }
        edge(0.68).press(forDuration: 0.08, thenDragTo: edge(0.12),
                         withVelocity: .fast, thenHoldForDuration: 0.35)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", first), object: title)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        XCTAssertTrue(shorts.isSelected)
        edge(0.38).press(forDuration: 0.06, thenDragTo: surface.coordinate(withNormalizedOffset: .init(dx: 0.78, dy: 0.38)))
        XCTAssertTrue(app.buttons["watch.showSearch"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["watch.navigation.home"].isSelected)
    }

    func testWatchFeedRefreshFourShortsAndVerticalPaging() {
        let app = open("watch")
        let first = app.buttons["watch.poster.YE7VzlLtp-4"]
        guard first.waitForExistence(timeout: 6) else { return XCTFail("No movies in For you") }
        XCTAssertEqual(first.frame.width, app.frame.width, accuracy: 2)
        for action in ["like", "comments", "save", "more"] {
            let target = app.buttons["watch.\(action).YE7VzlLtp-4"]
            XCTAssertGreaterThanOrEqual(target.frame.width, 44)
            XCTAssertGreaterThanOrEqual(target.frame.height, 44)
        }
        XCTAssertFalse(app.buttons["watch.previewSound"].exists)
        capture(app, "Full width video cards")
        feedDrag(app, from: 0.794, to: 0.097)
        let firstShort = app.buttons["watch.video.sampleShort"]
        let next = app.buttons["watch.video.shortClip01"]
        let below = app.buttons["watch.video.shortClip02"]
        let last = app.buttons["watch.video.shortClip03"]
        guard last.waitForExistence(timeout: 4) else {
            capture(app, "Shelf missing")
            return XCTFail("No complete Shorts shelf")
        }
        capture(app, "Shorts shelf")
        XCTAssertEqual(firstShort.frame.minY, next.frame.minY, accuracy: 1)
        XCTAssertEqual(firstShort.frame.minX, below.frame.minX, accuracy: 1)
        XCTAssertEqual(last.frame.minX, next.frame.minX, accuracy: 1)
        XCTAssertGreaterThan(firstShort.frame.height, firstShort.frame.width)
        XCTAssertLessThan(firstShort.frame.maxX, next.frame.minX)
        XCTAssertLessThan(firstShort.frame.maxY, below.frame.minY)
        next.tap()
        let caption = app.buttons["watch.description"]
        guard waitFor(caption, label: "The sound of light") else {
            capture(app, "Unexpected Short")
            return XCTFail("Did not start at the selected Short")
        }
        capture(app, "Vertical Short")
        XCTAssertTrue(app.buttons["watch.navigation.shorts"].isSelected)
        let surface = app.buttons["watch.playPause"]
        XCTAssertTrue(surface.waitForExistence(timeout: 4))
        XCTAssertEqual(surface.frame.width, app.frame.width, accuracy: 2)
        XCTAssertGreaterThan(surface.frame.height, app.frame.height * 0.7)
        surface.tap()
        XCTAssertTrue(waitFor(surface, label: "Pause"))
        surface.coordinate(withNormalizedOffset: .init(dx: 0.49, dy: 0.23)).press(forDuration: 0.65)
        XCTAssertEqual(surface.label, "Pause")
        XCTAssertFalse(app.staticTexts["watch.shortDescriptionTitle"].exists)
        XCTAssertFalse(app.buttons["watch.rate"].exists)
        XCTAssertFalse(app.buttons["watch.shortSound"].exists)
        XCTAssertFalse(app.buttons["watch.close"].exists)
        XCTAssertFalse(app.buttons["watch.playerQueue"].exists)
        XCTAssertFalse(app.buttons["watch.captions"].exists)
        XCTAssertFalse(app.buttons["watch.fullScreen"].exists)
        app.buttons["watch.shortComments"].tap()
        XCTAssertTrue(app.staticTexts["watch.commentsTitle"].waitForExistence(timeout: 4))
        app.buttons["watch.closeComments"].tap()
        feedDrag(app, from: 0.76, to: 0.12)
        XCTAssertTrue(waitFor(caption, label: "Into the forest"))
        XCTAssertTrue(waitFor(surface, label: "Play"))
        capture(app, "Next vertical Short")
        feedDrag(app, from: 0.21, to: 0.81)
        XCTAssertTrue(waitFor(caption, label: "The sound of light"))
        feedDrag(app, from: 0.21, to: 0.81)
        XCTAssertEqual(caption.label, "The sound of light")
        XCTAssertFalse(app.buttons["watch.like.sampleShort"].exists)
        let edge = surface.coordinate(withNormalizedOffset: .init(dx: 0.01, dy: 0.38))
        edge.press(forDuration: 0.06, thenDragTo: surface.coordinate(withNormalizedOffset: .init(dx: 0.76, dy: 0.38)))
        XCTAssertTrue(firstShort.waitForExistence(timeout: 4))
        pullToRefresh(app)
        capture(app, "After pull to refresh")
        let changed = app.buttons["watch.poster.sampleFilm3"]
        guard changed.waitForExistence(timeout: 5) else { return XCTFail("The pull did not refresh the films") }
        XCTAssertLessThan(changed.frame.minY, app.frame.height / 3)
        feedDrag(app, from: 0.794, to: 0.097)
        XCTAssertTrue(app.buttons["watch.video.shortClip07"].waitForExistence(timeout: 4))
        capture(app, "Refreshed Shorts shelf")
    }

    func testGuestMenuQueuePlaylistsAndFeedback() {
        let app = open("watch")
        let more = app.buttons["watch.more.YE7VzlLtp-4"]
        XCTAssertTrue(more.waitForExistence(timeout: 4))
        app.buttons["watch.save.YE7VzlLtp-4"].tap()
        more.tap()
        XCTAssertTrue(app.buttons["Add to queue"].waitForExistence(timeout: 3))
        capture(app, "Video actions")
        app.buttons["Add to queue"].tap()
        let queue = app.buttons["watch.queue"]
        XCTAssertEqual(queue.value as? String, "1")
        more.tap()
        app.buttons["Add to playlist"].tap()
        XCTAssertTrue(app.buttons["watch.newPlaylist"].waitForExistence(timeout: 4))
        app.buttons["watch.newPlaylist"].tap()
        let title = app.textFields["Playlist name"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        title.typeText("Weekend")
        app.buttons["Create"].tap()
        XCTAssertTrue(queue.waitForExistence(timeout: 4))
        watchSection("Saved", in: app)
        XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].waitForExistence(timeout: 3))
        app.buttons["watch.playlists"].tap()
        let weekend = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Weekend'")).firstMatch
        guard weekend.waitForExistence(timeout: 4) else {
            capture(app, "Local playlist")
            return XCTFail("Saved playlist unavailable")
        }
        capture(app, "Local playlists")
        weekend.tap()
        XCTAssertTrue(app.buttons["watch.listItem.YE7VzlLtp-4"].waitForExistence(timeout: 4))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        queue.tap()
        XCTAssertTrue(app.buttons["watch.playQueue"].waitForExistence(timeout: 4))
        capture(app, "Local queue")
        app.buttons["watch.playQueue"].tap()
        XCTAssertTrue(app.buttons["watch.playPause"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["watch.playerQueue"].value as? String, "1")
        app.buttons["watch.playPause"].tap()
        XCTAssertEqual(app.buttons["watch.playerQueue"].value as? String, "0")
        dismissMovie(app)
        watchSection("For you", in: app)
        more.tap()
        app.buttons["Not interested"].tap()
        XCTAssertTrue(more.waitForNonExistence(timeout: 4))
        app.buttons["watch.more.sampleFilm1"].tap()
        app.buttons["Don’t recommend channel"].tap()
        XCTAssertTrue(app.buttons["watch.more.sampleFilm1"].waitForNonExistence(timeout: 4))
        watchSection("Saved", in: app)
        XCTAssertTrue(more.waitForExistence(timeout: 4))
    }

    func testGuestDiscussionAndYouTubeActionsRequireConnection() {
        let app = open("watch")
        let discussion = app.buttons["watch.comments.YE7VzlLtp-4"]
        XCTAssertTrue(discussion.waitForExistence(timeout: 4))
        discussion.tap()
        let replies = app.buttons["watch.showReplies"].firstMatch
        guard replies.waitForExistence(timeout: 5) else {
            capture(app, "Missing replies")
            return XCTFail("No comment thread")
        }
        replies.tap()
        XCTAssertTrue(app.staticTexts["Thanks for watching!"].waitForExistence(timeout: 3))
        capture(app, "Comments and replies")
        app.buttons["watch.addComment"].tap()
        XCTAssertTrue(app.textFields["youtube.clientID"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.switches["watch.allowActions"].value as? String, "1")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["watch.videoSurface"].exists)
        XCTAssertTrue(app.buttons["watch.sortComments.top"].isSelected)
        app.buttons["watch.sortComments.new"].tap()
        XCTAssertTrue(app.buttons["watch.sortComments.new"].isSelected)
        let list = app.scrollViews["watch.commentsList"]
        XCTAssertTrue(list.waitForExistence(timeout: 4))
        list.coordinate(withNormalizedOffset: .init(dx: 0.6, dy: 0.19))
            .press(forDuration: 0.07, thenDragTo: list.coordinate(withNormalizedOffset: .init(dx: 0.58, dy: 0.74)))
        XCTAssertTrue(app.buttons["watch.closeComments"].waitForNonExistence(timeout: 4))
        app.buttons["watch.channel.YE7VzlLtp-4"].tap()
        XCTAssertTrue(app.buttons["watch.featured.YE7VzlLtp-4"].waitForExistence(timeout: 4))
        app.buttons["watch.channelTab.videos"].tap()
        XCTAssertTrue(app.buttons["watch.channelVideo.YE7VzlLtp-4"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["watch.channelName"].label, "Blender Foundation")
        app.buttons["watch.channelClose"].tap()
        for action in ["watch.like.YE7VzlLtp-4", "watch.dislike.YE7VzlLtp-4", "watch.subscribe"] {
            app.scrollViews["watch.information"].buttons[action].tap()
            XCTAssertTrue(app.navigationBars["Flow account"].waitForExistence(timeout: 4))
            XCTAssertFalse(app.buttons["youtube.connect"].isEnabled)
            app.buttons["Done"].tap()
        }
        revealMovieControls(app)
        dismissMovie(app)
    }
}

extension WatchAndUploadUITests {
    /// Separate read-only opt-in. The feed is public, autoplay is muted and
    /// only these two exact IDs can be opened for full playback or comments.
    func testAuthorizedGuestFeedAndDiscussion() throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_FEED_LIVE"] == "1" else {
            throw XCTSkip("Run the separate opt-in feed-live check.")
        }
        let app = open("watch", feed: true)
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        if tablet { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if tablet { XCUIDevice.shared.orientation = .portrait } }
        let titles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.video.'"))
        let first = titles.firstMatch
        guard first.waitForExistence(timeout: 55) else {
            capture(app, "Feed unavailable")
            return XCTFail("No public results")
        }
        let original = first.identifier
        let muted = app.buttons.matching(NSPredicate(format: "value == 'Playing muted preview'")).firstMatch
        capture(app, "Guest results")
        let captions = app.buttons["watch.previewCaptions"]
        func checkPreview() {
            let sound = app.buttons["watch.previewSound"]
            XCTAssertTrue(sound.waitForExistence(timeout: 5))
            XCTAssertEqual(sound.label, "Unmute preview")
            XCTAssertTrue(captions.waitForExistence(timeout: 5))
            XCTAssertGreaterThanOrEqual(sound.frame.width, 44)
            XCTAssertGreaterThanOrEqual(captions.frame.height, 44)
            XCTAssertEqual(captions.frame.midX, sound.frame.midX, accuracy: 1)
            XCTAssertLessThanOrEqual(sound.frame.maxY, captions.frame.minY)
            let selectable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: captions)
            if XCTWaiter.wait(for: [selectable], timeout: 8) == .completed {
                capture(app, "Before CC")
                let original = captions.value as? String
                XCTAssertEqual(original, "Off")
                let timeline = app.descendants(matching: .any)["watch.previewTimeline"]
                func toggle(_ target: String) {
                    captions.tap()
                    let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", target), object: captions)
                    XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
                    // The actual player should continue while captions change.
                    if timeline.exists, let time = timeline.value as? String {
                        let advanced = XCTNSPredicateExpectation(
                            predicate: NSPredicate(format: "exists == true AND value != %@", time), object: timeline)
                        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 8), .completed)
                    }
                    XCTAssertEqual(captions.value as? String, target)
                }
                toggle(original == "On" ? "Off" : "On")
                capture(app, "Changed caption state")
                toggle(original == "On" ? "On" : "Off")
                capture(app, "After both caption taps")
            } else {
                XCTAssertEqual(captions.value as? String, "Unavailable")
                print("No caption track exposed for this result.")
            }
            XCTAssertEqual(sound.label, "Unmute preview")
            capture(app, "Muted feed")
            let card = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH 'watch.card.'"))
                .containing(.button, identifier: "watch.previewSound").firstMatch
            if card.exists { capture(card, "Preview card") }
        }
        if !muted.waitForExistence(timeout: 30) {
            capture(app, "First previews unavailable")
            // Both top results may disallow embedding. Move past the first
            // Shorts shelf to a new pair without opening either video.
            for _ in 0..<2 { feedDrag(app, from: 0.80, to: 0.09) }
            guard muted.waitForExistence(timeout: 30) else {
                capture(app, "Later previews unavailable")
                return XCTFail("No muted preview played on either set of public results.")
            }
        }
        checkPreview()
        if tablet {
            capture(app, "Guest iPad Home")
            XCUIDevice.shared.orientation = .portrait
        }
        app.buttons["watch.navigation.home"].tap()
        XCTAssertTrue(app.buttons["watch.sections"].waitForExistence(timeout: 5))
        app.buttons["watch.sections"].tap()
        XCTAssertTrue(app.buttons["Subscriptions"].waitForExistence(timeout: 4))
        capture(app, "Guest Watch sections")
        app.buttons["For you"].tap()
        XCTAssertEqual(first.identifier, original)
        if !tablet { feedDrag(app, from: 0.80, to: 0.09) }
        let shelves = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'watch.shelf.'"))
        let shelf = shelves.firstMatch
        guard shelf.waitForExistence(timeout: 6) else {
            capture(app, "No Shorts")
            return XCTFail("Missing public Shorts")
        }
        let originalShelf = shelf.identifier
        let visibleShorts = shelf.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.video.'")).count
        if tablet { XCTAssertGreaterThanOrEqual(visibleShorts, 4) }
        else { XCTAssertEqual(visibleShorts, 4) }
        capture(app, "Public Shorts")
        pullToRefresh(app)
        capture(app, "Live refresh in progress")
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND identifier != %@", original), object: first)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 55), .completed)
        capture(app, "Refreshed videos")
        if !tablet { feedDrag(app, from: 0.80, to: 0.09) }
        XCTAssertTrue(shelf.waitForExistence(timeout: 10))
        XCTAssertNotEqual(originalShelf, shelf.identifier)
        capture(app, "Refreshed public Shorts")
        app.buttons["watch.navigation.home"].tap()
        if tablet {
            // Isolate portrait keyboard events from the landscape refresh animation.
            app.terminate()
            app.launch()
            XCTAssertTrue(waitForWorkspaceShell(app))
        }
        let showSearch = app.buttons["watch.showSearch"]
        guard showSearch.waitForExistence(timeout: 5) else { return XCTFail("Search unavailable") }
        showSearch.tap()
        let input = app.textFields["watch.search"]
        // Exercise portrait Shorts before rotating the movie. On iPad, XCTest
        // can otherwise wait a minute for keyboard animation after rotation.
        let samples = [("https://youtu.be/YE7VzlLtp-4", false), ("https://www.youtube.com/shorts/NhM-Y89s8yo", true)]
        for (index, sample) in (tablet ? Array(samples.reversed()) : samples).enumerated() {
            let (url, short) = sample
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            if index > 0 { input.tap() } // Opening search already focuses the field.
            input.typeText(url + "\n")
            let control = app.buttons["watch.playPause"]
            if short {
                guard control.waitForExistence(timeout: 40) else {
                    capture(app, "Missing Short player")
                    return XCTFail("YouTube player unavailable")
                }
                if !waitFor(control, label: "Pause", timeout: 5) { control.tap() }
                XCTAssertTrue(waitFor(control, label: "Pause", timeout: 15))
            } else {
                let track = app.descendants(matching: .any)["watch.timeline"]
                guard track.waitForExistence(timeout: 55) else {
                    capture(app, "Long player unavailable")
                    return XCTFail("Movie playback unavailable")
                }
            }
            guard app.buttons["watch.subscribe"].waitForExistence(timeout: 60) else {
                capture(app, "Missing channel details")
                return XCTFail("Public video details unavailable")
            }
            if !short {
                // Add to this isolated guest library only, never to YouTube.
                app.buttons["watch.save.YE7VzlLtp-4"].tap()
                let related = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.related.'")).firstMatch
                XCTAssertTrue(related.waitForExistence(timeout: 30))
                let surface = app.descendants(matching: .any)["watch.videoSurface"]
                let track = app.descendants(matching: .any)["watch.timeline"]
                let edge = track.frame.maxY
                if surface.exists {
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        XCUIDevice.shared.orientation = .landscapeLeft
                        let rail = app.scrollViews["watch.recommendationRail"]
                        XCTAssertTrue(rail.waitForExistence(timeout: 5))
                        XCTAssertTrue(app.buttons["watch.description"].exists)
                        revealMovieControls(app)
                        capture(app, "Guest movie with iPad recommendations")
                        app.buttons["watch.commentPreview"].tap()
                        XCTAssertTrue(app.buttons["watch.sortComments.top"].waitForExistence(timeout: 5))
                        capture(app, "Guest iPad comments")
                        app.buttons["watch.closeComments"].tap()
                        XCUIDevice.shared.orientation = .portrait
                        XCTAssertTrue(rail.waitForNonExistence(timeout: 5))
                    }
                    XCTAssertTrue(control.waitForNonExistence(timeout: 5))
                    revealMovieControls(app)
                    capture(app, "Controls over public film")
                    changeMovieSize(app, expand: true)
                    if !control.exists { surface.coordinate(withNormalizedOffset: .init(dx: 0.25, dy: 0.33)).tap() }
                    // The controls fade 2.5 seconds after rotation. Waiting a
                    // whole XCTest polling interval can miss a visible button.
                    XCTAssertTrue(app.buttons["watch.moreVideos"].isHittable)
                    capture(app, "Public film in landscape")
                    let autoplay = app.buttons["watch.autoplayQueue"]
                    XCTAssertEqual(autoplay.value as? String, "Off")
                    for state in ["On", "Off"] {
                        autoplay.tap()
                        XCTAssertEqual(autoplay.value as? String, state)
                        capture(app, "Public film autoplay " + state)
                    }
                    changeMovieSize(app, expand: false)
                    XCTAssertTrue(app.buttons["watch.commentPreview"].isHittable)
                    XCTAssertTrue(control.waitForNonExistence(timeout: 5))
                }
                capture(app, "Playing with recommendations")
                feedDrag(app, from: 0.82, to: 0.56)
                XCTAssertEqual(track.frame.maxY, edge, accuracy: 2)
                capture(app, "Movie pinned over related videos")
                feedDrag(app, from: 0.49, to: 0.84)
                XCTAssertTrue(app.buttons["watch.commentPreview"].isHittable)
            } else {
                XCTAssertTrue(app.buttons["watch.navigation.shorts"].isSelected)
            }
            capture(app, short ? "National Geographic Short" : "Public video with comments")
            let discussionButton = app.buttons[short ? "watch.shortComments" : "watch.commentPreview"]
            XCTAssertTrue(discussionButton.isHittable)
            discussionButton.tap()
            guard app.staticTexts["watch.commentsTitle"].waitForExistence(timeout: 5) else {
                capture(app, "Discussion did not open")
                return XCTFail("No discussion after tap at \(discussionButton.frame) inside \(app.frame)")
            }
            let comments = app.descendants(matching: .any).matching(identifier: "watch.comment")
            XCTAssertTrue(comments.firstMatch.waitForExistence(timeout: 6))
            capture(app, short ? "Short comments" : "Film comments")
            let list = app.scrollViews["watch.commentsList"]
            XCTAssertTrue(list.waitForExistence(timeout: 3))
            let threads = list.buttons.matching(identifier: "watch.showReplies")
            var replies: XCUIElement?
            for _ in 0..<12 {
                replies = threads.allElementsBoundByIndex.first(where: \.isHittable)
                if replies != nil { break }
                let from = list.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.85))
                let to = list.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.18))
                from.press(forDuration: 0.08, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0.3)
            }
            if let replies {
                replies.tap()
                let reply = app.descendants(matching: .any).matching(identifier: "watch.reply").firstMatch
                XCTAssertTrue(reply.waitForExistence(timeout: 4))
                capture(app, short ? "Short replies" : "Film replies")
            } else {
                capture(app, "No available replies")
                XCTFail("No replies in this public sample")
            }
            if !short {
                let newest = app.buttons["watch.sortComments.new"]
                XCTAssertTrue(app.buttons["watch.sortComments.top"].isSelected)
                newest.tap()
                XCTAssertTrue(newest.isSelected)
                XCTAssertTrue(comments.firstMatch.waitForExistence(timeout: 25))
                capture(app, "Newest public comments")
            }
            app.buttons["watch.closeComments"].tap()
            if !short {
                if ProcessInfo.processInfo.environment["ILLUCET_CHANNEL_LIVE"] == "1" {
                    app.buttons["watch.channel.YE7VzlLtp-4"].tap()
                    XCTAssertTrue(app.buttons["watch.channelTab.videos"].waitForExistence(timeout: 12))
                    app.buttons["watch.channelTab.videos"].tap()
                    let films = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.channelVideo.'"))
                    XCTAssertTrue(films.firstMatch.waitForExistence(timeout: 40))
                    XCTAssertGreaterThan(films.count, 1)
                    capture(app, "Blender public channel")
                    app.buttons["watch.channelTab.shorts"].tap()
                    let clips = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.channelShort.'"))
                    XCTAssertTrue(clips.firstMatch.waitForExistence(timeout: 40))
                    capture(app, "Blender channel Shorts")
                    app.buttons["watch.channelClose"].tap()
                }
                revealMovieControls(app)
            } else if control.frame.width > app.frame.width * 0.9 {
                XCTAssertEqual(control.frame.width, app.frame.width, accuracy: 2)
                XCTAssertTrue(waitFor(control, label: "Pause"))
                holdAndSlide(control, start: 0.17, end: 0.42)
                capture(app, "Speed locked on the Short")
                XCTAssertEqual(control.value as? String, "2×")
                holdAndSlide(control, start: 0.17, end: 0.42)
                XCTAssertEqual(control.value as? String, "1×")
                if tablet { XCUIDevice.shared.orientation = .landscapeLeft }
                control.coordinate(withNormalizedOffset: .init(dx: 0.39, dy: 0.67)).press(forDuration: 0.52)
                XCTAssertTrue(app.staticTexts["watch.shortDescriptionTitle"].waitForExistence(timeout: 5))
                if tablet {
                    XCTAssertGreaterThan(app.staticTexts["watch.shortDescriptionTitle"].frame.minX, app.frame.width * 0.61)
                    XCTAssertGreaterThan(app.descendants(matching: .any)["watch.shortPicture"].frame.height, app.frame.height * 0.75)
                }
                capture(app, "Public Short description")
                app.buttons["watch.closeDescription"].tap()
                if tablet { XCUIDevice.shared.orientation = .portrait }
                app.buttons["watch.shortOptions"].tap()
                XCTAssertTrue(app.buttons["watch.shortClear"].waitForExistence(timeout: 4))
                capture(app, "Public Short options")
                app.buttons["watch.shortClear"].tap()
                XCTAssertTrue(waitFor(control, label: "Show controls"))
                capture(app, "Clear Short")
                control.tap()
                XCTAssertTrue(waitFor(control, label: "Pause"))
                XCUIDevice.shared.press(.home)
                XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
                app.activate()
                XCTAssertTrue(waitFor(control, label: "Play"))
                capture(app, "Short paused on return")
            }
            if short { app.buttons["watch.shortOptions"].tap() }
            dismissMovie(app)
        }
        app.buttons["watch.leaveSearch"].tap()
        app.buttons["watch.navigation.you"].tap()
        XCTAssertTrue(app.buttons["watch.resume.NhM-Y89s8yo"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["watch.resume.YE7VzlLtp-4"].exists)
        capture(app, "Public watch history")
        app.buttons["watch.history"].tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 4))
        capture(app, "Watch history page")
    }
}

extension WatchAndUploadUITests {
    func testWatchOwnSettingsOfferPreviewControlsAndIndependentDownloads() {
        continueAfterFailure = false
        let app = open("watch")
        XCTAssertTrue(app.buttons["watch.sections"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["watch.section.Subscriptions"].exists)
        openWatchSettings(app)
        let previews = app.buttons["watch.previews"]
        if !previews.exists || !previews.isHittable { app.swipeUp() }
        XCTAssertTrue(previews.waitForExistence(timeout: 4))
        let prepare = app.switches["watch.prepareVideos"]
        XCTAssertEqual(prepare.value as? String, "1")
        XCTAssertEqual(app.switches["watch.prepareUpcoming"].value as? String, "1")
        XCTAssertEqual(app.switches["watch.prepareQueueCellular"].value as? String, "0")
        XCTAssertEqual(app.switches["watch.previewCaptionsDefault"].value as? String, "0")
        capture(app, "Flow settings")
        previews.tap()
        app.buttons["Off"].tap()
        XCTAssertEqual(prepare.value as? String, "1")
        prepare.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(prepare.value as? String, "0")
        let topics = app.buttons["watch.feedTopics"]
        if !topics.exists || !topics.isHittable { app.swipeDown() }
        topics.tap()
        XCTAssertTrue(app.switches["Science"].waitForExistence(timeout: 3))
        app.switches["Science"].coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        capture(app, "Feed topics")
        app.navigationBars.buttons.firstMatch.tap()
        let downloads = app.buttons["watch.downloadDefaults"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 4))
        downloads.tap()
        let follow = app.switches["watch.followDownload"]
        XCTAssertTrue(follow.waitForExistence(timeout: 4))
        XCTAssertEqual(app.switches["watch.downloadSponsorBlock"].value as? String, "0")
        XCTAssertEqual(follow.value as? String, "0")
        XCTAssertTrue(app.buttons["watch.quality"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["watch.format"].exists)
        XCTAssertFalse(app.buttons["Frame rate"].exists)
        XCTAssertFalse(app.buttons["Video codec"].exists)
        capture(app, "Watch only MP4 defaults")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(downloads.waitForExistence(timeout: 3))
        let summary = downloads.label + (downloads.value as? String ?? "")
        XCTAssertTrue(summary.contains("1080p") && summary.contains("MP4"))
        app.buttons["Done"].tap()
        app.buttons["watch.settings"].tap()
        downloads.tap()
        XCTAssertTrue(follow.waitForExistence(timeout: 4))
        XCTAssertEqual(follow.value as? String, "0")
        app.buttons["watch.quality"].tap()
        XCTAssertTrue(app.buttons["1440p"].firstMatch.waitForExistence(timeout: 3))
        capture(app, "Watch quality choices")
        app.buttons["720p"].firstMatch.tap()
        app.buttons["watch.format"].tap()
        XCTAssertTrue(app.buttons["MP3"].firstMatch.waitForExistence(timeout: 3))
        capture(app, "Watch format choices")
        app.buttons["MP3"].firstMatch.tap()
        XCTAssertTrue(app.buttons["watch.quality"].waitForNonExistence(timeout: 3))
        app.buttons["watch.format"].tap()
        app.buttons["MP4"].firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(downloads.waitForExistence(timeout: 4))
        XCTAssertTrue((downloads.label + (downloads.value as? String ?? "")).contains("720p"))
        downloads.tap()
        follow.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(downloads.waitForExistence(timeout: 4))
        XCTAssertTrue((downloads.value as? String ?? downloads.label).contains("Same as Download") || downloads.label.contains("Same as Download"))
    }
}

extension WatchAndUploadUITests {
    func testWatchPlaybackSpeedsSegmentActionsAndSeekAppearance() {
        continueAfterFailure = false
        let app = open("watch")
        let card = app.buttons["watch.video.YE7VzlLtp-4"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        app.buttons["watch.sections"].tap()
        XCTAssertTrue(app.buttons["Subscriptions"].waitForExistence(timeout: 4))
        capture(app, "Watch sections")
        app.buttons["For you"].tap()
        openWatchSettings(app)

        func show(_ id: String, _ title: String) {
            let link = app.buttons[id]
            revealSetting(link, in: app)
            XCTAssertTrue(link.waitForExistence(timeout: 4))
            link.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 3))
        }
        func back() {
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Flow settings"].waitForExistence(timeout: 4))
        }
        func choose(_ id: String, _ value: String) {
            let menu = app.buttons[id]
            if !menu.exists || !menu.isHittable { app.swipeUp() }
            XCTAssertTrue(menu.waitForExistence(timeout: 4))
            menu.tap()
            let option = app.buttons[value].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 3))
            option.tap()
        }

        show("watch.playback", "Speed and playback")
        choose("watch.videoSpeed", "1.25×")
        choose("watch.shortSpeed", "1.5×")
        choose("watch.jumpSeconds", "15 seconds")
        choose("watch.shortEnd", "Play next")
        XCTAssertEqual(app.switches["watch.movieCaptions"].value as? String, "0")
        XCTAssertEqual(app.switches["watch.captionsAtZero"].value as? String, "0")
        capture(app, "Speed and playback")
        back()
        show("watch.seekSettings", "Seek bar")
        let thumb = app.sliders["watch.seekThumb"]
        XCTAssertTrue(thumb.waitForExistence(timeout: 4))
        thumb.adjust(toNormalizedSliderPosition: 0.81)
        app.sliders["watch.seekThickness"].adjust(toNormalizedSliderPosition: 0.7)
        let updated = thumb.value as? String
        capture(app, "Seek bar settings")
        back()
        show("watch.sponsorSettings", "SponsorBlock")
        let master = app.switches["watch.sponsorDefault"]
        XCTAssertEqual(master.value as? String, "0")
        master.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
        choose("watch.rule.intro", "Ask")
        choose("watch.rule.hook", "Skip")
        choose("watch.rule.filler", "Off")
        capture(app, "SponsorBlock categories")
        app.buttons["watch.rule.poi_highlight"].tap()
        XCTAssertTrue(app.buttons["Mark"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Skip"].firstMatch.exists)
        app.buttons["Mark"].firstMatch.tap()
        back()
        show("watch.seekSettings", "Seek bar")
        XCTAssertEqual(thumb.value as? String, updated)
        back()
        capture(app, "Player settings summary")
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        card.tap()
        let rate = app.buttons["watch.rate"]
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 5))
        XCTAssertEqual(surface.value as? String, "1.25×")
        app.buttons["watch.playPause"].tap()
        doubleTapForward(app)
        let undo = app.buttons["watch.undoSkip"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        capture(app, "Automatic skip with Undo")
        revealMovieControls(app)
        app.buttons["watch.playPause"].tap()
        undo.tap()
        revealMovieControls(app)
        XCTAssertTrue(waitFor(app.staticTexts["watch.elapsed"], label: "0:15"))
        doubleTapForward(app)
        let prompt = app.buttons["watch.skipSegment"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 3))
        capture(app, "Ask to skip intro")
        prompt.tap()
        revealMovieControls(app)
        XCTAssertTrue(waitFor(app.staticTexts["watch.elapsed"], label: "0:59"))
        app.buttons["watch.chapters"].tap()
        XCTAssertTrue(app.buttons["watch.chapter.0"].waitForExistence(timeout: 4))
        app.swipeUp()
        XCTAssertTrue(app.buttons["watch.segment.hook"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["watch.segment.filler"].exists)
        if !app.buttons["watch.segment.sponsor"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["watch.segment.sponsor"].isHittable)
        capture(app, "Chapter style segment navigation")
        app.buttons["watch.segment.sponsor"].tap()
        XCTAssertTrue(waitFor(app.staticTexts["watch.elapsed"], label: "1:47"))
        dismissMovie(app)
        app.buttons["watch.navigation.shorts"].tap()
        XCTAssertTrue(app.buttons["watch.shortOptions"].waitForExistence(timeout: 5))
        capture(app, "Custom Shorts timeline")
        app.buttons["watch.shortOptions"].tap()
        XCTAssertTrue(rate.waitForExistence(timeout: 5))
        XCTAssertEqual(rate.value as? String, "1.5×")
    }
}

extension WatchAndUploadUITests {
    private func doubleTapForward(_ app: XCUIApplication) {
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        surface.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.58)).doubleTap()
    }

    private func startMovie(_ app: XCUIApplication) {
        let sample = app.buttons["watch.video.YE7VzlLtp-4"]
        XCTAssertTrue(sample.waitForExistence(timeout: 5))
        sample.tap()
        let play = app.buttons["watch.playPause"]
        XCTAssertTrue(play.waitForExistence(timeout: 4))
        if play.label == "Play" { play.tap() }
    }

    private func minimizeAndRestoreMovie(_ app: XCUIApplication) {
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        let mini = app.descendants(matching: .any)["watch.mini"]
        let start = surface.coordinate(withNormalizedOffset: .init(dx: 0.19, dy: 0.36))
        start.press(forDuration: 0.07, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.24, dy: 0.53)),
                    withVelocity: .fast, thenHoldForDuration: 0.05)
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        let home = app.buttons["watch.navigation.home"]
        XCTAssertTrue(home.isHittable)
        XCTAssertLessThan(mini.frame.width, app.frame.width * 0.72)
        XCTAssertGreaterThan(mini.frame.midX, app.frame.midX)
        XCTAssertGreaterThan(mini.frame.midY, app.frame.midY)
        XCTAssertLessThan(mini.frame.maxY, home.frame.minY)
        let pause = app.buttons["watch.miniPlay"]
        XCTAssertEqual(pause.label, "Pause")
        capture(app, "Mini player over Home")
        let initial = mini.frame
        let handle = mini.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        handle.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.22, dy: 0.25)))
        XCTAssertLessThan(mini.frame.midX, initial.midX - 35)
        XCTAssertLessThan(mini.frame.midY, initial.midY - 50)
        XCTAssertEqual(mini.frame.minX, 0, accuracy: 1)
        home.tap()
        XCTAssertTrue(mini.exists)
        capture(app, "Moved mini player")
        pause.tap()
        XCTAssertTrue(waitFor(pause, label: "Play"))
        mini.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.42)).tap()
        XCTAssertTrue(surface.waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["watch.playPause"].label, "Play")
    }

    func testMoviePreviousNextQualityAndDoubleTap() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let previous = app.buttons["watch.backward"]
        let next = app.buttons["watch.forward"]
        XCTAssertFalse(previous.isEnabled)
        XCTAssertEqual(next.label, "Next video")
        next.tap()
        XCTAssertTrue(app.buttons["watch.channel.YE7VzlLtp-4"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(previous.waitForExistence(timeout: 4))
        XCTAssertTrue(previous.isEnabled)
        previous.tap()
        XCTAssertTrue(app.buttons["watch.channel.YE7VzlLtp-4"].waitForExistence(timeout: 4))
        doubleTapForward(app)
        XCTAssertTrue(waitFor(app.staticTexts["watch.elapsed"], label: "0:10"))
        capture(app, "Previous and next videos")
        app.buttons["watch.options"].tap()
        let quality = app.buttons["watch.movieQuality"]
        XCTAssertTrue(quality.waitForExistence(timeout: 4))
        capture(app, "Illucet player settings")
        quality.tap()
        app.buttons["720p"].tap()
        XCTAssertEqual(quality.value as? String, "720p")
    }

    func testTabletShortDescriptionKeepsTheFullHeightVideo() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Tablet only") }
        continueAfterFailure = false
        let app = open("watch")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.buttons["watch.navigation.shorts"].tap()
        let picture = app.descendants(matching: .any)["watch.shortPicture"]
        let title = app.buttons["watch.description"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let height = picture.frame.height
        title.tap()
        let panel = app.staticTexts["watch.shortDescriptionTitle"]
        XCTAssertTrue(panel.waitForExistence(timeout: 4))
        let card = app.descendants(matching: .any)["watch.shortDescriptionCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 2))
        XCTAssertLessThanOrEqual(card.frame.width, 391)
        XCTAssertLessThanOrEqual(card.frame.height, 455)
        XCTAssertGreaterThan(panel.frame.minX, app.frame.width * 0.61)
        XCTAssertFalse(app.sheets.firstMatch.exists)
        XCTAssertEqual(picture.frame.height, height, accuracy: 3)
        capture(app, "Short details on iPad")
        app.buttons["watch.closeDescription"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 4))
    }

    func testMovieMiniPlayerMovesAndPreservesState() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        doubleTapForward(app)
        minimizeAndRestoreMovie(app)
        XCTAssertEqual(app.staticTexts["watch.elapsed"].label, "0:10")
        dismissMovie(app)
        XCTAssertTrue(app.buttons["watch.navigation.home"].isHittable)
    }

    func testWatchQuietBreakKeepsMoviePlayingAndRestoresRecommendations() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-break-soon", "--ui-hide-recommendations"])
        startMovie(app)
        let suggestions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.related.'"))
        XCTAssertTrue(suggestions.firstMatch.waitForExistence(timeout: 3))
        let restore = app.buttons["watch.restoreRecommendations"]
        XCTAssertTrue(restore.waitForExistence(timeout: 8))
        XCTAssertFalse(suggestions.firstMatch.exists)
        XCTAssertTrue(app.buttons["watch.commentPreview"].isHittable)
        XCTAssertFalse(app.buttons["watch.breakContinue"].exists)
        capture(app, "Quiet break with undo")
        revealMovieControls(app)
        XCTAssertEqual(app.buttons["watch.playPause"].label, "Pause")
        restore.tap()
        XCTAssertTrue(suggestions.firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(restore.exists)
    }

    func testWatchBreakPromptsAndResumes() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-break-soon"])
        startMovie(app)
        let today = app.buttons["watch.breakToday"]
        XCTAssertTrue(today.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["watch.breakContinue"].isHittable)
        capture(app, "Take a break reminder")
        today.tap()
        XCTAssertTrue(today.waitForNonExistence(timeout: 4))
        revealMovieControls(app)
        XCTAssertEqual(app.buttons["watch.playPause"].label, "Pause")
        dismissMovie(app)
    }

    func testBreakIsOptionalAndStartPageOffersThreeDestinations() {
        continueAfterFailure = false
        let app = open("watch")
        openWatchSettings(app)
        let link = app.buttons["watch.breakSettings"]
        revealSetting(link, in: app)
        XCTAssertTrue(link.waitForExistence(timeout: 4))
        link.tap()
        let enabled = app.switches["watch.breakEnabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 4))
        XCTAssertEqual(enabled.value as? String, "0")
        enabled.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        let quiet = app.buttons["watch.break.hideRecommendations"]
        XCTAssertTrue(quiet.waitForExistence(timeout: 4))
        quiet.tap()
        XCTAssertTrue(quiet.isSelected)
        capture(app, "Break settings")
        app.terminate()
        let main = open("settings")
        let opening = main.buttons["settings.opening"]
        if !opening.isHittable { main.swipeUp() }
        XCTAssertTrue(opening.waitForExistence(timeout: 4))
        opening.tap()
        let start = main.buttons["settings.startPage"]
        XCTAssertTrue(start.waitForExistence(timeout: 4))
        XCTAssertEqual(start.value as? String, "Download")
        start.tap()
        func choice(_ name: String) -> XCUIElement {
            main.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'navigation.')", name)).firstMatch
        }
        for name in ["Flow", "Upload", "Download"] {
            XCTAssertTrue(choice(name).waitForExistence(timeout: 3))
        }
        capture(main, "Start page choices")
        choice("Flow").tap()
        XCTAssertEqual(start.value as? String, "Flow")
        capture(main, "Start in Watch")
    }
}

extension WatchAndUploadUITests {
    func testAuthorizedPublicCreatorPages() throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_CHANNEL_PAGES_LIVE"] == "1" else {
            throw XCTSkip("Run the separate opt-in channel-live check.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["ILLUCET_CHANNEL_PAGES_LIVE"] = "1"
        app.launchArguments = ["--ui-testing", "--ui-polish-reset", "--ui-empty-state", "--ui-tab=watch", "--ui-dark-appearance"]
        app.launch()
        func first(_ stem: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", stem)).firstMatch
        }
        func tab(_ name: String) {
            let button = app.buttons["watch.channelTab." + name]
            XCTAssertTrue(button.waitForExistence(timeout: 12))
            if !button.isHittable {
                app.buttons["watch.channelTab.shorts"].swipeLeft()
            }
            button.tap()
        }
        func snapshot(_ name: String) {
            XCTAssertFalse(app.webViews.firstMatch.exists)
            XCTAssertFalse(app.buttons["watch.playPause"].exists)
            capture(app, name)
        }
        let spotlight = first("watch.featured.")
        guard spotlight.waitForExistence(timeout: 50) else {
            capture(app, "Channel missing")
            return XCTFail("The public channel did not load")
        }
        XCTAssertTrue(app.buttons["watch.channelMore"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["watch.channelName"].label, "Veritasium")
        XCTAssertTrue(app.buttons["watch.subscribe"].exists)
        snapshot("Creator Home")
        app.buttons["watch.channelMore"].tap()
        let link = app.descendants(matching: .any).matching(identifier: "watch.publicLink").firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 30))
        snapshot("About the creator")
        app.buttons["watch.channelClose"].tap()
        tab("videos")
        let video = first("watch.channelVideo.")
        XCTAssertTrue(video.waitForExistence(timeout: 30))
        let newest = video.identifier
        snapshot("Creator videos")
        app.buttons["watch.channelSort.popular"].tap()
        XCTAssertTrue(video.waitForExistence(timeout: 30))
        XCTAssertNotEqual(video.identifier, newest)
        let popular = video.identifier
        app.buttons["watch.channelSort.oldest"].tap()
        XCTAssertTrue(video.waitForExistence(timeout: 30))
        XCTAssertNotEqual(video.identifier, popular)
        XCTAssertNotEqual(video.identifier, newest)
        snapshot("Oldest uploads")
        tab("shorts")
        let short = first("watch.channelShort.")
        XCTAssertTrue(short.waitForExistence(timeout: 30))
        // The channel centers its content on wider screens. Verify that three
        // cards and the two single-point gaps fill that column on both devices.
        let columnWidth = min(app.frame.width, 760)
        XCTAssertEqual(short.frame.minX, app.frame.midX - columnWidth / 2, accuracy: 2)
        XCTAssertEqual(3 * short.frame.width + 2, columnWidth, accuracy: 2)
        snapshot("Creator Shorts")
        tab("playlists")
        let list = first("watch.channelPlaylist.")
        XCTAssertTrue(list.waitForExistence(timeout: 30))
        snapshot("Creator playlists")
        list.tap()
        XCTAssertTrue(video.waitForExistence(timeout: 30))
        snapshot("Inside a public playlist")
        app.buttons["watch.channelClose"].tap()
        XCTAssertTrue(list.waitForExistence(timeout: 30))
        app.buttons["watch.channelSort.updated"].tap()
        XCTAssertTrue(list.waitForExistence(timeout: 30))
        tab("posts")
        let post = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'watch.post.'")).firstMatch
        XCTAssertTrue(post.waitForExistence(timeout: 30))
        snapshot("Creator posts")
        app.buttons["watch.navigation.home"].tap()
        XCTAssertTrue(app.buttons["watch.sections"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["watch.channelClose"].exists)
    }

    func testHomeMinimizesLongMovieAndLeavesChannel() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let home = app.buttons["watch.navigation.home"]
        XCTAssertTrue(home.isHittable)
        home.tap()
        let mini = app.descendants(matching: .any)["watch.mini"]
        XCTAssertTrue(mini.waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["watch.miniPlay"].label, "Pause")
        app.buttons["watch.miniClose"].tap()
        XCTAssertTrue(mini.waitForNonExistence(timeout: 3))
        app.buttons["watch.channel.YE7VzlLtp-4"].tap()
        XCTAssertTrue(app.buttons["watch.channelClose"].waitForExistence(timeout: 5))
        home.tap()
        XCTAssertTrue(app.buttons["watch.sections"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["watch.channelClose"].exists)
    }

    func testSavedPositionOnHomeAndRelatedVideos() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let timeline = app.descendants(matching: .any)["watch.timeline"]
        timeline.coordinate(withNormalizedOffset: .init(dx: 88.5 / 596, dy: 0.78)).tap()
        let saved = timeline.value as? String
        XCTAssertTrue(["1:27 of 9:56", "1:28 of 9:56", "1:29 of 9:56"].contains(saved ?? ""))
        dismissMovie(app)
        let poster = app.buttons["watch.poster.YE7VzlLtp-4"]
        XCTAssertTrue(poster.waitForExistence(timeout: 4))
        XCTAssertEqual(poster.value as? String, saved)
        capture(app, "Saved position on Home")
        app.buttons["watch.video.sampleFilm1"].tap()
        let related = app.buttons["watch.related.YE7VzlLtp-4"]
        for _ in 0..<5 {
            if related.exists, related.isHittable, related.frame.maxY < app.frame.height * 0.9 { break }
            feedDrag(app, from: 0.78, to: 0.44)
        }
        XCTAssertTrue(related.isHittable)
        XCTAssertEqual(related.value as? String, saved)
        capture(app, "Saved position in recommendations")
        related.tap()
        XCTAssertTrue(app.buttons["watch.description"].waitForExistence(timeout: 5))
        XCTAssertEqual(timeline.value as? String, saved)
    }

    #if targetEnvironment(simulator)
    func testWatchHistoryFilesRoundTrip() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let timeline = app.descendants(matching: .any)["watch.timeline"]
        timeline.coordinate(withNormalizedOffset: .init(dx: 88.5 / 596, dy: 0.78)).tap()
        let saved = timeline.value as? String
        dismissMovie(app)
        openWatchSettings(app)
        let history = app.buttons["watch.historySettings"]
        revealSetting(history, in: app)
        XCTAssertTrue(history.waitForExistence(timeout: 4))
        history.tap()
        let export = app.buttons["watch.historyExport"]
        XCTAssertTrue(export.waitForExistence(timeout: 4))
        XCTAssertTrue(export.isEnabled)
        capture(app, "History file settings")
        export.tap()
        let save = app.buttons["DOCPicker.actionButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        let unique = "Flow-\(UUID().uuidString.prefix(8))"
        // Files can display Save before it finishes mounting local storage.
        // The expanding name field can be either a text view or a text field.
        let field = app.descendants(matching: .any)["DOCPicker.filenameTextField"]
        guard field.waitForExistence(timeout: 24) else {
            capture(app, "Files without export name")
            return XCTFail("Files displayed Save but never presented the export name")
        }
        let text = field.value as? String ?? ""
        XCTAssertTrue(text.hasPrefix("Illucet-Flow-History"))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count) + unique)
        save.tap()
        let status = app.staticTexts["watch.historyResult"]
        XCTAssertTrue(waitFor(status, label: "History saved.", timeout: 15))
        let clear = app.buttons["watch.historyClear"]
        clear.tap()
        app.buttons["Clear history"].tap()
        // The dialog can close before SwiftUI publishes the empty library.
        XCTAssertTrue(clear.waitForNonExistence(timeout: 4))
        XCTAssertTrue(export.exists)
        XCTAssertFalse(export.isEnabled)
        func chooseBackup() {
            app.buttons["watch.historyImport"].tap()
            let file = app.cells.matching(NSPredicate(format: "label CONTAINS %@", unique)).firstMatch
            XCTAssertTrue(file.waitForExistence(timeout: 10))
            file.tap()
            XCTAssertTrue(app.alerts["Import into Guest?"].waitForExistence(timeout: 8))
        }
        chooseBackup()
        capture(app, "Review a history import")
        app.alerts.buttons["Cancel"].tap()
        XCTAssertFalse(export.isEnabled)
        chooseBackup()
        app.alerts.buttons["Import"].tap()
        XCTAssertTrue(waitFor(status, label: "1 video added or updated."))
        XCTAssertTrue(export.isEnabled)
        app.navigationBars["History"].buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        let poster = app.buttons["watch.poster.YE7VzlLtp-4"]
        XCTAssertTrue(poster.waitForExistence(timeout: 3))
        XCTAssertEqual(poster.value as? String, saved)
    }
    #endif
}

extension WatchAndUploadUITests {
    private func changeMovieSize(_ app: XCUIApplication, expand: Bool) {
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        XCTAssertTrue(surface.exists || surface.waitForExistence(timeout: 4))
        // Start the return swipe over the title, just below the iOS system edge.
        let start = surface.coordinate(withNormalizedOffset: .init(dx: 0.16, dy: expand ? 0.78 : 0.075))
        let end = surface.coordinate(withNormalizedOffset: .init(dx: 0.16, dy: expand ? 0.12 : 0.74))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.04)
        let description = app.buttons["watch.description"]
        if expand {
            XCTAssertTrue(description.waitForNonExistence(timeout: 3))
            // iPad expands in the current window. Only iPhone requests rotation.
            if UIDevice.current.userInterfaceIdiom == .phone {
                XCTAssertGreaterThan(app.frame.width, app.frame.height)
            }
            XCTAssertFalse(app.buttons["watch.navigation.home"].exists)
        } else {
            if !description.waitForExistence(timeout: 4) {
                capture(app, "Unable to return to portrait")
                XCTFail("The movie did not return to the video page.")
            }
            if UIDevice.current.userInterfaceIdiom == .phone {
                XCTAssertGreaterThan(app.frame.height, app.frame.width)
            }
            XCTAssertEqual(app.state, .runningForeground)
            XCTAssertFalse(app.descendants(matching: .any)["watch.mini"].exists)
        }
    }

    func testTabletQueueAboveRecommendationsAndPlayNextState() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Tablet layout") }
        continueAfterFailure = false
        let app = open("watch")
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        let more = app.buttons["watch.more.sampleFilm1"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        XCTAssertFalse(app.buttons["Open in Download"].exists)
        app.buttons["Play next"].tap()
        more.tap()
        XCTAssertTrue(app.buttons["Up next"].exists)
        XCTAssertFalse(app.buttons["Play next"].exists)
        app.buttons["Remove from queue"].tap()
        more.tap()
        app.buttons["Add to queue"].tap()
        startMovie(app)
        let rail = app.scrollViews["watch.recommendationRail"]
        XCTAssertTrue(rail.buttons["watch.listItem.sampleFilm1"].waitForExistence(timeout: 6))
        XCTAssertFalse(rail.buttons["watch.related.sampleFilm1"].exists)
        capture(app, "Queue above recommendations")
        rail.buttons["watch.listItem.sampleFilm1"].tap()
        XCTAssertTrue(app.buttons["watch.listItem.sampleFilm1"].waitForNonExistence(timeout: 5))
    }

    func testEstimatedDislikesAppearOnlyBelowThePlayer() {
        continueAfterFailure = false
        let app = open("watch")
        let card = app.buttons["watch.video.YE7VzlLtp-4"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        openWatchSettings(app)
        let enabled = app.switches["watch.dislikes"]
        XCTAssertTrue(app.navigationBars["Flow settings"].waitForExistence(timeout: 4))
        if UIDevice.current.userInterfaceIdiom == .pad {
            // The last partially visible row extends below the floating form.
            app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.65))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.47)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        for _ in 0..<3 where !enabled.exists || !enabled.isHittable { app.swipeUp() }
        XCTAssertEqual(enabled.value as? String, "0")
        enabled.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(enabled.value as? String, "1")
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        let estimates = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] 'Estimated dislikes'"))
        XCTAssertFalse(estimates.firstMatch.waitForExistence(timeout: 1))
        card.tap()
        XCTAssertTrue(estimates.firstMatch.waitForExistence(timeout: 5))
        capture(app, "Estimated dislikes below the player")
        let surface = app.descendants(matching: .any)["watch.videoSurface"].frame
        // VoiceOver also exposes the caption through its containing button.
        // Check every matching frame, including any on the recommendation rail.
        for element in estimates.allElementsBoundByIndex {
            XCTAssertGreaterThanOrEqual(element.frame.minY, surface.maxY - 1)
            XCTAssertLessThanOrEqual(element.frame.maxX, surface.maxX + 1)
        }
        app.buttons["watch.navigation.home"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        XCTAssertTrue(estimates.firstMatch.waitForNonExistence(timeout: 3))
    }

    func testOfflineLibraryAndWatchSetup() {
        continueAfterFailure = false
        let app = open("watch")
        XCTAssertTrue(app.buttons["watch.offline"].waitForExistence(timeout: 5))
        app.buttons["watch.offline"].tap()
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 4))
        app.buttons["watch.leaveOffline"].tap()
        let profile = app.buttons["watch.navigation.you"]
        profile.tap()
        app.buttons["watch.signIn"].tap()
        XCTAssertTrue(app.textFields["youtube.clientID"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["youtube.connect"].isEnabled)
        XCTAssertTrue(app.buttons["youtube.copyBundleID"].exists)
        capture(app, "Watch Google sign in")
        app.buttons["Done"].tap()
        let saved = app.buttons["watch.savedVideos"]
        for _ in 0..<3 where !saved.isHittable { app.swipeUp() }
        saved.tap()
        XCTAssertTrue(app.navigationBars["Saved videos"].waitForExistence(timeout: 4))
        XCTAssertTrue(profile.isSelected)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["watch.libraryDownloads"].tap()
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 4))
        app.buttons["watch.leaveOffline"].tap()
        XCTAssertTrue(profile.isSelected)
        app.buttons["watch.settings"].tap()
        app.buttons["watch.offlineSettings"].tap()
        XCTAssertTrue(app.buttons["watch.offlineTop"].waitForExistence(timeout: 4))
        capture(app, "Offline download limits")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["watch.layout"].tap()
        let toggle = app.switches["watch.showOffline"]
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        XCTAssertFalse(app.buttons["watch.offline"].exists)
        XCTAssertTrue(app.buttons["watch.showSearch"].isHittable && app.buttons["watch.queue"].isHittable)
    }

    func testWatchHomeFillsInPlaceWhileLoading() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-feed-stages"])
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { XCUIDevice.shared.orientation = .portrait }
        let placeholders = app.descendants(matching: .any)["watch.loadingFeed"]
        let first = app.buttons["watch.video.YE7VzlLtp-4"]
        XCTAssertTrue(placeholders.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["No videos found"].exists)
        XCTAssertFalse(first.exists)
        capture(app, "Home loading")
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(first.isHittable)
        XCTAssertTrue(placeholders.exists)
        let initial = first.frame
        capture(app, "Home first card")
        XCTAssertTrue(placeholders.waitForNonExistence(timeout: 10))
        XCTAssertTrue(first.isHittable)
        XCTAssertEqual(first.frame.minX, initial.minX, accuracy: 1)
        XCTAssertEqual(first.frame.minY, initial.minY, accuracy: 1)
        XCTAssertTrue(app.buttons["watch.video.sampleFilm1"].waitForExistence(timeout: 4))
        capture(app, "Home loaded")
    }

    func testTabletHomeReflowsAndScrollsShorts() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Tablet layout") }
        continueAfterFailure = false
        let app = open("watch")
        defer { XCUIDevice.shared.orientation = .portrait }
        let first = app.buttons["watch.poster.YE7VzlLtp-4"]
        let second = app.buttons["watch.poster.sampleFilm1"]
        let third = app.buttons["watch.poster.sampleFilm2"]
        let clip = app.buttons["watch.video.sampleShort"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertEqual(first.frame.minY, second.frame.minY, accuracy: 2)
        XCTAssertGreaterThan(clip.frame.minY, first.frame.maxY)
        XCTAssertGreaterThan(third.frame.minY, clip.frame.maxY)
        capture(app, "iPad Home portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertEqual(first.frame.minY, third.frame.minY, accuracy: 2)
        XCTAssertGreaterThan(third.frame.minX, second.frame.maxX)
        capture(app, "iPad Home landscape")
        XCTAssertTrue(clip.isHittable)
        app.buttons["watch.video.shortClip04"].swipeLeft()
        XCTAssertTrue(app.buttons["watch.video.shortClip07"].isHittable)
        XCTAssertLessThan(app.buttons["watch.video.shortClip04"].frame.midX, app.frame.midX)
    }

    func testLandscapeOpensOnVideoPageAndKeepsManualFullScreenClean() {
        continueAfterFailure = false
        let app = open("watch")
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["watch.navigation.home"].waitForExistence(timeout: 5))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        startMovie(app)
        XCTAssertTrue(app.buttons["watch.description"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["watch.navigation.home"].isHittable)
        let rail = app.scrollViews["watch.recommendationRail"]
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(rail.waitForExistence(timeout: 3))
            XCTAssertGreaterThanOrEqual(rail.frame.minX, app.buttons["watch.description"].frame.maxX)
            XCTAssertTrue(app.buttons["watch.commentPreview"].isHittable)
            app.buttons["watch.commentPreview"].tap()
            XCTAssertTrue(app.staticTexts["watch.commentsTitle"].waitForExistence(timeout: 4))
            capture(app, "Discussion beside the movie")
            XCTAssertTrue(app.buttons["watch.sortComments.top"].isSelected)
            app.buttons["watch.sortComments.new"].tap()
            XCTAssertTrue(app.buttons["watch.sortComments.new"].isSelected)
            app.buttons["watch.closeComments"].tap()
            XCTAssertTrue(rail.waitForExistence(timeout: 4))
        }
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.buttons["watch.description"].waitForExistence(timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(rail.waitForExistence(timeout: 4))
        }
        revealMovieControls(app)
        capture(app, "Video page in landscape")
        changeMovieSize(app, expand: true)
        capture(app, "Manual full screen without Watch bar")
        changeMovieSize(app, expand: false)
        XCTAssertTrue(app.buttons["watch.navigation.home"].waitForExistence(timeout: 4))
    }

    func testOpeningFullScreenIsOptionalAndHasItsOwnBarChoice() {
        continueAfterFailure = false
        let app = open("watch")
        defer { XCUIDevice.shared.orientation = .portrait }
        let home = app.buttons["watch.navigation.home"]
        for showBar in [false, true] {
            openWatchSettings(app)
            let link = app.buttons["watch.gestures"]
            revealSetting(link, in: app)
            link.tap()
            let enabled = app.switches["watch.openFullScreen"]
            XCTAssertTrue(enabled.waitForExistence(timeout: 4))
            XCTAssertEqual(enabled.value as? String, showBar ? "1" : "0")
            let bar = app.switches["watch.autoFullScreenBar"]
            if !showBar {
                XCTAssertFalse(bar.exists)
                enabled.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
            }
            XCTAssertTrue(bar.waitForExistence(timeout: 3))
            XCTAssertEqual(bar.value as? String, "0")
            if showBar { bar.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap() }
            capture(app, "Automatic full screen settings \(showBar)")
            app.navigationBars.buttons.firstMatch.tap()
            app.buttons["Done"].tap()
            home.tap()
            startMovie(app)
            // Keep the controls visible while checking layout and taking screenshots.
            let playback = app.buttons["watch.playPause"]
            playback.tap()
            XCTAssertTrue(waitFor(playback, label: "Play"))
            XCTAssertTrue(app.staticTexts["watch.movieTitle"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["watch.description"].exists)
            XCTAssertEqual(home.exists, showBar)
            if showBar {
                XCTAssertLessThanOrEqual(app.buttons["watch.moreVideos"].frame.maxY, home.frame.minY)
            }
            capture(app, "Automatic full screen bar \(showBar)")
            changeMovieSize(app, expand: false)
            XCTAssertTrue(home.waitForExistence(timeout: 4))
            if !showBar {
                revealMovieControls(app)
                dismissMovie(app)
                XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].waitForExistence(timeout: 5))
            }
        }
    }

    func testLoadingVideoCanExpandCollapseMinimizeAndClose() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-loading"])
        defer { XCUIDevice.shared.orientation = .portrait }
        let sample = app.buttons["watch.video.YE7VzlLtp-4"]
        XCTAssertTrue(sample.waitForExistence(timeout: 5))
        sample.tap()
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 4))
        XCTAssertEqual(surface.label, "Loading video")
        changeMovieSize(app, expand: true)
        changeMovieSize(app, expand: false)
        let start = surface.coordinate(withNormalizedOffset: .init(dx: 0.32, dy: 0.25))
        let end = surface.coordinate(withNormalizedOffset: .init(dx: 0.32, dy: 0.88))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.04)
        XCTAssertTrue(app.buttons["watch.miniClose"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["watch.miniPlay"].exists)
        XCTAssertTrue(app.buttons["watch.navigation.home"].isHittable)
        capture(app, "Minimized during loading")
        app.buttons["watch.miniClose"].tap()
        XCTAssertTrue(app.buttons["watch.miniClose"].waitForNonExistence(timeout: 3))
    }

    func testShortCommentsFromSearch() {
        continueAfterFailure = false
        let app = open("watch")
        app.buttons["watch.showSearch"].tap()
        let input = app.textFields["watch.search"]
        input.tap()
        input.typeText("https://www.youtube.com/shorts/NhM-Y89s8yo\n")
        let comments = app.buttons["watch.shortComments"]
        XCTAssertTrue(comments.waitForExistence(timeout: 8))
        XCTAssertTrue(comments.isHittable)
        comments.tap()
        if !app.buttons["watch.sortComments.top"].waitForExistence(timeout: 4) {
            capture(app, "Short opened by URL")
            XCTFail("Missing comment filters after opening a Short from search.")
        }
    }

    func testShortCommentsKeepPagerOnSelectedVideo() {
        continueAfterFailure = false
        let app = open("watch")
        app.buttons["watch.navigation.shorts"].tap()
        let original = app.buttons["watch.save.sampleShort"]
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        app.buttons["watch.shortComments"].tap()
        let heading = app.staticTexts["watch.commentsTitle"]
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        let compose = app.buttons["watch.addComment"]
        let from = compose.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        let to = heading.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.08, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0.3)
        XCTAssertTrue(heading.exists, "Dragging over the discussion must not advance the Shorts feed.")
        let list = app.scrollViews["watch.commentsList"]
        XCTAssertTrue(list.exists)
        list.swipeUp()
        XCTAssertTrue(heading.exists)
        capture(app, "Short comments after scrolling")
        to.press(forDuration: 0.08, thenDragTo: from, withVelocity: .fast, thenHoldForDuration: 0.1)
        XCTAssertTrue(heading.waitForNonExistence(timeout: 4))
        XCTAssertTrue(original.isHittable)
        feedDrag(app, from: 0.72, to: 0.18)
        XCTAssertTrue(app.buttons["watch.save.shortClip01"].waitForExistence(timeout: 5))
    }

    func testShortCommentsOpenFromTheRail() {
        continueAfterFailure = false
        let app = open("watch")
        app.buttons["watch.navigation.shorts"].tap()
        let comments = app.buttons["watch.shortComments"]
        XCTAssertTrue(comments.waitForExistence(timeout: 5))
        comments.tap()
        let heading = app.staticTexts["watch.commentsTitle"]
        if !heading.waitForExistence(timeout: 4) {
            capture(app, "Short comments missing")
            return XCTFail("Tapping the comment count should open the discussion.")
        }
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "watch.comment").firstMatch.exists)
        app.buttons["watch.closeComments"].tap()
        XCTAssertTrue(heading.waitForNonExistence(timeout: 3))
    }

    func testMovieSwipesEnterLandscapeAndExitToNormalPage() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let play = app.buttons["watch.playPause"]
        play.tap()
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        surface.twoFingerTap()
        revealMovieControls(app)
        XCTAssertEqual(play.label, "Play")
        doubleTapForward(app)
        changeMovieSize(app, expand: true)
        XCTAssertTrue(app.staticTexts["watch.movieTitle"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["watch.share"].isHittable)
        let more = app.buttons["watch.moreVideos"]
        XCTAssertTrue(more.isHittable)
        capture(app, "Landscape player controls")
        let autoplay = app.buttons["watch.autoplayQueue"]
        XCTAssertEqual(autoplay.value as? String, "Off")
        for state in ["On", "Off"] {
            autoplay.tap()
            XCTAssertEqual(autoplay.value as? String, state)
            XCTAssertEqual(app.staticTexts["watch.autoplayNotice"].label, "Autoplay is " + state.lowercased())
            capture(app, "Movie autoplay " + state)
            XCTAssertEqual(play.label, "Play")
        }
        more.tap()
        XCTAssertTrue(app.navigationBars["More videos"].waitForExistence(timeout: 4))
        app.buttons["Done"].tap()
        changeMovieSize(app, expand: false)
        XCTAssertTrue(app.buttons["watch.commentPreview"].isHittable)
        XCTAssertEqual(app.staticTexts["watch.elapsed"].label, "0:10")
        dismissMovie(app)
    }

    func testMoreVideosCanHideIndependently() {
        continueAfterFailure = false
        let app = open("watch")
        openWatchSettings(app)
        let link = app.buttons["watch.gestures"]
        revealSetting(link, in: app)
        link.tap()
        let toggle = app.switches["watch.fullScreenMoreVideos"]
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        capture(app, "Hide More videos only")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        startMovie(app)
        app.buttons["watch.playPause"].tap()
        changeMovieSize(app, expand: true)
        XCTAssertFalse(app.buttons["watch.moreVideos"].exists)
        XCTAssertTrue(app.staticTexts["watch.movieTitle"].exists)
        XCTAssertTrue(app.buttons["watch.share"].isHittable)
        XCTAssertTrue(app.buttons["watch.autoplayQueue"].isHittable)
        capture(app, "Full screen without More videos")
        changeMovieSize(app, expand: false)
        let related = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.related.'")).firstMatch
        XCTAssertTrue(related.waitForExistence(timeout: 5))
    }

    private func configurePlayer(_ app: XCUIApplication, minimal: Bool) {
        openWatchSettings(app)
        let link = app.buttons["watch.gestures"]
        revealSetting(link, in: app)
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        let both = app.switches["watch.twoFingerPause"]
        XCTAssertTrue(both.waitForExistence(timeout: 4))
        XCTAssertEqual(both.value as? String, "0")
        both.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        let title = app.switches["watch.fullScreenTitle"]
        XCTAssertEqual(title.value as? String, "1")
        app.switches[minimal ? "watch.minimalControls" : "watch.fullScreenTitle"]
            .coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(title.isEnabled, !minimal)
        capture(app, minimal ? "Minimal controls settings" : "Full screen and gestures")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
    }

    func testMovieOnlyPlaybackButtonsAndTwoFingerTap() {
        continueAfterFailure = false
        let app = open("watch")
        configurePlayer(app, minimal: true)
        startMovie(app)
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        let play = app.buttons["watch.playPause"]
        surface.twoFingerTap()
        XCTAssertTrue(waitFor(play, label: "Play"))
        changeMovieSize(app, expand: true)
        XCTAssertFalse(app.staticTexts["watch.movieTitle"].exists)
        XCTAssertFalse(app.buttons["watch.options"].exists)
        XCTAssertFalse(app.buttons["watch.moreVideos"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["watch.timeline"].exists)
        XCTAssertTrue(app.buttons["watch.backward"].isHittable)
        XCTAssertTrue(play.isHittable)
        XCTAssertTrue(app.buttons["watch.forward"].isHittable)
        capture(app, "Only playback buttons")
        surface.twoFingerTap()
        XCTAssertTrue(waitFor(play, label: "Pause"))
        changeMovieSize(app, expand: false)
        XCTAssertTrue(app.buttons["watch.options"].isHittable)
    }

    func testFullScreenCanHideJustTitle() {
        continueAfterFailure = false
        let app = open("watch")
        configurePlayer(app, minimal: false)
        startMovie(app)
        app.buttons["watch.playPause"].tap()
        app.buttons["watch.fullScreen"].tap()
        XCTAssertTrue(app.buttons["watch.description"].waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["watch.movieTitle"].exists)
        XCTAssertTrue(app.buttons["watch.options"].isHittable)
        XCTAssertTrue(app.buttons["watch.share"].isHittable)
        capture(app, "Full screen without title")
        app.buttons["watch.fullScreen"].tap()
        XCTAssertTrue(app.buttons["watch.description"].waitForExistence(timeout: 3))
    }
}

extension WatchAndUploadUITests {
    func testShortControlsMoveTogetherAndClearScreenReverses() {
        continueAfterFailure = false
        let app = open("watch")
        app.buttons["watch.navigation.shorts"].tap()
        let surface = app.buttons["watch.playPause"]
        XCTAssertTrue(surface.waitForExistence(timeout: 5))
        let options = app.buttons["watch.shortOptions"]
        let like = app.buttons["watch.like.sampleShort"]
        let save = app.buttons["watch.save.sampleShort"]
        let comments = app.buttons["watch.shortComments"]
        XCTAssertTrue(comments.exists && like.exists && save.exists)
        let baseline = save.frame.midY
        let gap = save.frame.minY - comments.frame.maxY
        let before = like.frame.midY
        XCTAssertEqual(gap, comments.frame.minY - like.frame.maxY, accuracy: 1)
        surface.tap()
        surface.coordinate(withNormalizedOffset: .init(dx: 0.32, dy: 0.67)).press(forDuration: 0.56)
        let title = app.staticTexts["watch.shortDescriptionTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Sketchbook in motion")
        capture(app, "Short lower hold")
        // Seven short lines overflow the collapsed card even with very few characters.
        let more = app.buttons["watch.expandDescription"]
        XCTAssertTrue(more.waitForExistence(timeout: 3))
        if !more.isHittable { app.swipeUp() }
        more.tap()
        XCTAssertTrue(waitFor(more, label: "Show less"))
        more.tap()
        XCTAssertTrue(waitFor(more, label: "More"))
        app.buttons["watch.closeDescription"].tap()
        XCTAssertTrue(waitFor(surface, label: "Pause"))
        app.buttons["watch.description"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        app.buttons["watch.closeDescription"].tap()
        options.tap()
        let captions = app.buttons["watch.captions"]
        let sound = app.buttons["watch.shortSound"]
        let scroll = app.switches["watch.shortAutoscroll"]
        XCTAssertTrue(captions.waitForExistence(timeout: 4))
        XCTAssertEqual(captions.value as? String, "Off")
        captions.tap()
        XCTAssertEqual(captions.value as? String, "On")
        sound.tap()
        XCTAssertTrue(waitFor(sound, label: "Unmute"))
        XCTAssertEqual(scroll.value as? String, "0")
        scroll.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(scroll.value as? String, "1")
        XCTAssertEqual(app.buttons["watch.rate"].value as? String, "1×")
        app.buttons["watch.shortCustomize"].tap()
        let hidden = app.switches["watch.shortControl.comments"]
        XCTAssertTrue(hidden.waitForExistence(timeout: 4))
        hidden.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        capture(app, "Customize Shorts buttons")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["watch.shortDescription"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        app.buttons["watch.closeDescription"].tap()
        XCTAssertTrue(options.waitForExistence(timeout: 4))
        XCTAssertFalse(comments.exists)
        XCTAssertEqual(baseline, save.frame.midY, accuracy: 1)
        XCTAssertGreaterThan(like.frame.midY, before + 43)
        XCTAssertEqual(save.frame.minY - like.frame.maxY, gap, accuracy: 1)
        capture(app, "Short without Comments")
        options.tap()
        app.buttons["watch.shortClear"].tap()
        XCTAssertTrue(waitFor(surface, label: "Show controls"))
        XCTAssertFalse(app.buttons["watch.navigation.home"].exists)
        XCTAssertFalse(options.exists)
        XCTAssertFalse(save.exists)
        surface.tap()
        XCTAssertTrue(waitFor(surface, label: "Pause"))
        XCTAssertTrue(options.exists && save.exists)
        XCTAssertFalse(comments.exists)
        options.tap()
        dismissMovie(app)
        // Back to Flow runs after the options sheet finishes dismissing.
        let home = app.buttons["watch.navigation.home"]
        XCTAssertTrue(home.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertFalse(options.exists)
        openWatchSettings(app)
        let layout = app.buttons["watch.shortControls"]
        revealSetting(layout, in: app)
        layout.tap()
        XCTAssertEqual(hidden.value as? String, "0")
        XCTAssertEqual(app.switches["watch.shortCaptionsDefault"].value as? String, "0")
    }
}

extension WatchAndUploadUITests {
    private func holdAndSlide(_ surface: XCUIElement, start: CGFloat = 0.26, end: CGFloat = 0.73) {
        let point = surface.coordinate(withNormalizedOffset: .init(dx: 0.14, dy: start))
        let lower = surface.coordinate(withNormalizedOffset: .init(dx: 0.14, dy: end))
        point.press(forDuration: 0.6, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.14)
    }

    func testSlideLockCannotMinimizeMovieOrPageShort() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let movie = app.descendants(matching: .any)["watch.videoSurface"]
        let mini = app.descendants(matching: .any)["watch.mini"]
        XCTAssertEqual(movie.value as? String, "1×")
        holdAndSlide(movie)
        capture(app, "Long video speed locked")
        XCTAssertFalse(mini.exists)
        XCTAssertEqual(movie.value as? String, "2×")
        holdAndSlide(movie)
        XCTAssertFalse(mini.exists)
        XCTAssertEqual(movie.value as? String, "1×")
        revealMovieControls(app)
        dismissMovie(app)
        app.buttons["watch.navigation.shorts"].tap()
        let short = app.buttons["watch.playPause"]
        XCTAssertTrue(short.waitForExistence(timeout: 4))
        short.tap()
        holdAndSlide(short, start: 0.17, end: 0.42)
        capture(app, "Short speed locked")
        let title = app.buttons["watch.description"]
        XCTAssertEqual(title.label, "Sketchbook in motion")
        XCTAssertEqual(short.value as? String, "2×")
        XCTAssertEqual(short.label, "Pause")
        feedDrag(app, from: 0.76, to: 0.13)
        XCTAssertTrue(waitFor(title, label: "The sound of light"))
        XCTAssertEqual(short.value as? String, "2×")
        holdAndSlide(short, start: 0.13, end: 0.39)
        capture(app, "Short speed unlocked")
        XCTAssertEqual(title.label, "The sound of light")
        XCTAssertEqual(short.value as? String, "1×")
        XCTAssertTrue(app.staticTexts["watch.speedLockNotice"].waitForNonExistence(timeout: 4))
        app.buttons["watch.navigation.home"].tap()
        startMovie(app)
        XCTAssertEqual(movie.value as? String, "1×")
    }
}

extension WatchAndUploadUITests {
    func testSessionRatesStaySeparateAndSpeedLockCanBeDisabled() {
        continueAfterFailure = false
        let app = open("watch")
        func configure() {
            openWatchSettings(app)
            let link = app.buttons["watch.playback"]
            revealSetting(link, in: app)
            link.tap()
            XCTAssertTrue(app.switches["watch.speedLock"].waitForExistence(timeout: 4))
        }
        func home() {
            app.navigationBars.buttons.firstMatch.tap()
            app.buttons["Done"].tap()
            app.buttons["watch.navigation.home"].tap()
        }
        let lock = app.switches["watch.speedLock"]
        let message = app.switches["watch.speedLockNoticeSetting"]
        configure()
        XCTAssertEqual(lock.value as? String, "1")
        XCTAssertEqual(message.value as? String, "1")
        message.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
        home()
        startMovie(app)
        let movie = app.descendants(matching: .any)["watch.videoSurface"]
        app.buttons["watch.playPause"].tap()
        app.buttons["watch.options"].tap()
        let rate = app.buttons["watch.rate"]
        rate.tap()
        app.buttons["1.25×"].firstMatch.tap()
        app.buttons["Done"].tap()
        XCTAssertEqual(movie.value as? String, "1.25×")
        holdAndSlide(movie)
        XCTAssertEqual(movie.value as? String, "2×")
        XCTAssertFalse(app.staticTexts["watch.speedLockNotice"].exists)
        revealMovieControls(app)
        dismissMovie(app)
        app.buttons["watch.navigation.shorts"].tap()
        let clip = app.buttons["watch.playPause"]
        XCTAssertTrue(clip.waitForExistence(timeout: 4))
        XCTAssertEqual(clip.value as? String, "1×")
        app.buttons["watch.shortOptions"].tap()
        rate.tap()
        app.buttons["1.5×"].firstMatch.tap()
        dismissMovie(app)
        app.buttons["watch.navigation.shorts"].tap()
        XCTAssertTrue(clip.waitForExistence(timeout: 5))
        XCTAssertEqual(clip.value as? String, "1.5×")
        app.buttons["watch.navigation.home"].tap()
        startMovie(app)
        XCTAssertEqual(movie.value as? String, "2×")
        dismissMovie(app)
        configure()
        lock.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
        XCTAssertFalse(message.isEnabled)
        home()
        startMovie(app)
        XCTAssertEqual(movie.value as? String, "1.25×")
        holdAndSlide(movie)
        XCTAssertEqual(movie.value as? String, "1.25×")
        XCTAssertFalse(app.descendants(matching: .any)["watch.mini"].exists)
    }
}
