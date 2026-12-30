import XCTest

@MainActor
final class WatchAndUploadUITests: XCTestCase {
    private func open(_ tab: String, live: Bool = false, feed: Bool = false, extras: [String] = []) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-empty-state", "--ui-polish-reset", "--ui-tab=\(tab)"] + extras
        if !extras.contains("--ui-light-appearance") { app.launchArguments.append("--ui-dark-appearance") }
        if live { app.launchEnvironment["ILLUCET_WATCH_LIVE"] = "1" }
        if ProcessInfo.processInfo.environment["ILLUCET_SHELF_LIVE"] == "1" ||
            (extras.contains("--ui-watch-resume") && ProcessInfo.processInfo.environment["ILLUCET_RESUME_LIVE"] == "1") {
            app.launchEnvironment["ILLUCET_SHELF_LIVE"] = "1"
            app.launchEnvironment["ILLUCET_SHELF_SHORT_ID"] = ProcessInfo.processInfo.environment["ILLUCET_SHELF_SHORT_ID"]
            app.launchEnvironment["ILLUCET_SHELF_TAP_MS"] = ProcessInfo.processInfo.environment["ILLUCET_SHELF_TAP_MS"]
        }
        if ProcessInfo.processInfo.environment["ILLUCET_SWIPE_LIVE"] == "1" {
            app.launchEnvironment["ILLUCET_SWIPE_LIVE"] = "1"
        }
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
        // First use of the simulator's video encoder can take longer than
        // the shell itself when generating real local test files.
        XCTAssertTrue(waitForWorkspaceShell(app, timeout: extras.contains("--ui-watch-local-files") ? 40 : 8))
        return app
    }

    private func capture(_ element: XCUIElement, _ name: String) {
        // A landscape window can still be attached to a portrait display.
        // Cropping the window in screen coordinates cuts off half the movie.
        let shot: XCUIScreenshot
        if let app = element as? XCUIApplication, movieWindow(app).width > app.frame.width + 2 {
            // When unfolded, XCTest can still think the inactive cover is
            // the main screen. Capture the larger display.
            shot = XCUIScreen.screens.map { $0.screenshot() }.max {
                $0.image.size.width * $0.image.size.height < $1.image.size.width * $1.image.size.height
            } ?? element.screenshot()
        } else if element is XCUIApplication && element.frame.width > element.frame.height {
            shot = XCUIScreen.main.screenshot()
        } else {
            shot = element.screenshot()
        }
        let picture = XCTAttachment(screenshot: shot)
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func waitFor(_ element: XCUIElement, label: String, timeout: TimeInterval = 6) -> Bool {
        let predicate = NSPredicate(format: "label == %@", label)
        let result = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [result], timeout: timeout) == .completed
    }

    private func goBack(_ app: XCUIApplication) {
        // With a vertical toolbar the system back button lives outside the title bar.
        let back = app.buttons["BackButton"].firstMatch
        if back.exists && back.isHittable { back.tap() }
        else { app.navigationBars.buttons.firstMatch.tap() }
    }

    private func revealMovieControls(_ app: XCUIApplication) {
        let close = app.buttons["watch.close"]
        if close.exists { return }
        app.descendants(matching: .any)["watch.videoSurface"]
            .coordinate(withNormalizedOffset: .init(dx: 0.14, dy: 0.34)).tap()
        // Check immediately so XCTest's first polling interval does not use
        // up half the time before the playing movie hides its controls.
        XCTAssertTrue(close.exists || close.waitForExistence(timeout: 2))
    }

    private func dismissMovie(_ app: XCUIApplication) {
        app.buttons["watch.close"].tap()
        let close = app.buttons["watch.miniClose"]
        if close.waitForExistence(timeout: 1) { close.tap() }
    }

    func testDockedMovieKeepsHomePagingAutomatically() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-docked-paging"])
        startMovie(app)
        app.buttons["watch.close"].tap()
        let mini = app.buttons["watch.miniPlay"]
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        let next = app.buttons["watch.video.nextPage001"]
        for _ in 0..<16 {
            if next.exists { break }
            feedDrag(app, from: 0.66, to: 0.12)
        }
        XCTAssertTrue(next.waitForExistence(timeout: 4))
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        capture(app, "Automatic next page with a docked movie")
    }

    func testMiniPlayerSurvivesShortsDownloadsAndSettings() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        app.buttons["watch.close"].tap()
        let mini = app.buttons["watch.miniPlay"]
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        let shorts = app.buttons["watch.navigation.shorts"]
        let home = app.buttons["watch.navigation.home"]
        shorts.tap()
        XCTAssertTrue(app.buttons["watch.description"].waitForExistence(timeout: 5))
        XCTAssertTrue(mini.waitForNonExistence(timeout: 3))
        home.tap()
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        mini.tap()
        XCTAssertTrue(waitFor(mini, label: "Play"))
        shorts.tap()
        let clip = app.buttons["watch.playPause"]
        XCTAssertTrue(clip.waitForExistence(timeout: 4))
        let start = clip.coordinate(withNormalizedOffset: .init(dx: 0.75, dy: 0.36))
        start.press(forDuration: 0.07, thenDragTo: clip.coordinate(withNormalizedOffset: .init(dx: 0.16, dy: 0.36)))
        XCTAssertTrue(waitFor(mini, label: "Play"))
        XCTAssertTrue(home.isSelected)
        mini.tap()
        app.buttons["watch.offline"].tap()
        XCTAssertTrue(app.buttons["watch.leaveOffline"].waitForExistence(timeout: 4))
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        app.buttons["watch.leaveOffline"].tap()
        openWatchSettings(app)
        let alerts = app.buttons["watch.alertSettings"]
        XCTAssertTrue(alerts.waitForExistence(timeout: 4))
        alerts.tap()
        let enabled = app.switches["watch.alertsEnabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 4))
        XCTAssertEqual(enabled.value as? String, "1")
        XCTAssertEqual(app.switches["watch.alertsSystem"].value as? String, "0")
        enabled.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        goBack(app)
        app.buttons["Done"].tap()
        home.tap()
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        XCTAssertFalse(app.buttons["watch.alerts"].exists)
        XCTAssertTrue(shorts.isHittable)
    }

    func testMiniPlayerKeepsItsStateInYouAndLibrary() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let profile = app.buttons["watch.navigation.you"]
        profile.tap()
        let mini = app.buttons["watch.miniPlay"]
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        let lists = app.buttons["Playlists"]
        for _ in 0..<3 where !lists.isHittable { app.swipeUp() }
        lists.tap()
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        let downloads = app.buttons["watch.libraryDownloads"]
        for _ in 0..<3 where !downloads.isHittable { app.swipeUp() }
        downloads.tap()
        let close = app.buttons["watch.leaveOffline"]
        XCTAssertTrue(close.waitForExistence(timeout: 4))
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        mini.tap()
        XCTAssertTrue(waitFor(mini, label: "Play"))
        let edge = app.coordinate(withNormalizedOffset: .init(dx: 0.01, dy: 0.43))
        edge.press(forDuration: 0.12, thenDragTo: edge.withOffset(.init(dx: 181, dy: 4)))
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        XCTAssertTrue(profile.isSelected)
        XCTAssertTrue(waitFor(mini, label: "Play"))
        app.buttons["watch.navigation.home"].tap()
        XCTAssertTrue(waitFor(mini, label: "Play"))
    }

    func testMiniPlayerCanTravelOutsideFlowAndResize() {
        continueAfterFailure = false
        let app = open("watch")
        openWatchSettings(app)
        app.buttons["watch.playerSettings"].tap()
        let options = app.buttons["watch.background"]
        for _ in 0..<4 where !options.isHittable { app.swipeUp() }
        options.tap()
        let keep = app.switches["watch.keepOnExit"]
        XCTAssertTrue(keep.waitForExistence(timeout: 4))
        XCTAssertEqual(keep.value as? String, "0")
        XCTAssertEqual(app.switches["watch.lockScreen"].value as? String, "1")
        keep.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        goBack(app)
        goBack(app)
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        startMovie(app)
        app.buttons["watch.navigation.exit"].tap()
        let mini = app.descendants(matching: .any)["watch.mini"]
        XCTAssertTrue(mini.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["navigation.queue"].isHittable)
        XCTAssertFalse(app.buttons["watch.navigation.home"].exists)
        let original = mini.frame.width
        mini.pinch(withScale: 1.45, velocity: 2)
        XCTAssertGreaterThan(mini.frame.width, original + 10)
        capture(app, "Movable movie in Illucet")
        mini.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.42)).tap()
        XCTAssertTrue(app.buttons["watch.navigation.home"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitFor(app.buttons["watch.playPause"], label: "Pause"))
    }

    func testHeaderReturnsBeforeReachingTopAndAlertsOpen() throws {
        continueAfterFailure = false
        let app = open("watch")
        let alerts = app.buttons["watch.alerts"]
        XCTAssertTrue(alerts.waitForExistence(timeout: 4))
        alerts.tap()
        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 4))
        app.buttons["Done"].tap()
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let sections = app.buttons["watch.sections"]
        let search = app.buttons["watch.showSearch"]
        XCTAssertTrue(sections.waitForExistence(timeout: 3))
        let vertical = abs(alerts.frame.midY - search.frame.midY) > 24
        let first = app.buttons["watch.poster.YE7VzlLtp-4"]
        let second = app.buttons["watch.poster.sampleFilm1"]
        let multipleColumns = first.exists && second.exists && first.frame.maxX <= second.frame.minX
        let headerY = sections.frame.midY
        if multipleColumns {
            XCTAssertFalse(vertical, "The wide feed keeps its actions in the pinned header")
            XCTAssertEqual(search.frame.midY, headerY, accuracy: 6)
        }
        if vertical {
            XCTAssertTrue(search.isHittable && app.buttons["watch.queue"].isHittable && app.buttons["watch.offline"].isHittable)
            capture(app, "Flow controls beside feed")
        }
        feedDrag(app, from: 0.75, to: 0.21)
        if multipleColumns {
            XCTAssertTrue(sections.exists)
            XCTAssertEqual(sections.frame.midY, headerY, accuracy: 1)
        } else {
            XCTAssertTrue(sections.waitForNonExistence(timeout: 3))
        }
        if vertical {
            XCTAssertTrue(alerts.isHittable)
        } else if multipleColumns {
            // Hit-testing the pinned row in the second display's coordinate
            // space is unreliable in XCTest. Verify the actual tap instead.
            alerts.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 4))
            app.buttons["Done"].tap()
        } else {
            XCTAssertTrue(alerts.waitForNonExistence(timeout: 3))
        }
        feedDrag(app, from: 0.33, to: 0.48)
        XCTAssertTrue(sections.waitForExistence(timeout: 4))
        XCTAssertTrue(alerts.waitForExistence(timeout: 4))
        XCTAssertTrue(!first.exists || first.frame.minY < 0)
        capture(app, "Flow controls back during scroll")
        alerts.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 4))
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
        // The card's accessibility container can span the side status bar.
        // The second poster shares this column width without the extended background.
        let posterBesidePreview = app.buttons["watch.poster.sampleFilm1"]
        XCTAssertTrue(posterBesidePreview.exists)
        let cardWidth = posterBesidePreview.frame.width
        XCTAssertGreaterThan(cardWidth, 200)
        XCTAssertEqual(timeline.frame.width, cardWidth, accuracy: 2)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        let frame = app.buttons["watch.previewVideo"].frame
        XCTAssertEqual(timeline.frame.maxY, frame.maxY, accuracy: 2)
        XCTAssertEqual(frame.width, cardWidth, accuracy: 2)
        XCTAssertEqual(timeline.frame.minX, frame.minX, accuracy: 2)
        XCTAssertEqual(frame.width / frame.height, 16.0 / 9.0, accuracy: 0.03)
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
        app.buttons["watch.description"].tap()
        let descriptionTitle = app.staticTexts["watch.movieDescriptionTitle"]
        XCTAssertTrue(descriptionTitle.waitForExistence(timeout: 4))
        let whileReading = seconds()
        let tick = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", scrubber.value as? String ?? ""), object: scrubber)
        XCTAssertEqual(XCTWaiter.wait(for: [tick], timeout: 8), .completed)
        XCTAssertGreaterThan(seconds(), whileReading, "Opening the description must keep the movie playing")
        capture(app, "Guest playback with description")
        reveal.tap()
        XCTAssertTrue(playPause.waitForExistence(timeout: 2))
        XCTAssertTrue(descriptionTitle.exists)
        app.buttons["watch.closeDescription"].tap()
        XCTAssertTrue(descriptionTitle.waitForNonExistence(timeout: 2))
        XCTAssertTrue(playPause.waitForNonExistence(timeout: 6))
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
            let result = XCTWaiter.wait(for: [away], timeout: 3)
            let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            // The simulated Home button can target the inactive display.
            // In that case use the system gesture from the active screen.
            #if targetEnvironment(simulator)
            if result != .completed, app.state == .runningForeground,
               !home.icons.firstMatch.exists || !home.icons.firstMatch.isHittable {
                // A slow drag opens the app switcher. Flick through the bottom edge.
                let bottom = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.998))
                bottom.press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.65)),
                             withVelocity: XCUIGestureVelocity(rawValue: 2400), thenHoldForDuration: 0)
            }
            #endif
            RunLoop.current.run(until: .now.addingTimeInterval(5))
            let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            picture.name = title
            picture.lifetime = .keepAlways
            add(picture)
            // iPadOS may still report the PiP owner as foreground while the
            // Home Screen is visible. Verify the Home Screen independently.
            if app.state == .runningForeground {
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
        let gear = app.buttons["watch.options"]
        let automaticStarts = try XCTUnwrap(Int(gear.value as? String ?? ""))
        print("Automatic PiP started \(automaticStarts) times")
        if playPause.label == "Play" { playPause.tap() }
        app.buttons["watch.navigation.home"].tap()
        let mini = app.descendants(matching: .any)["watch.mini"]
        XCTAssertTrue(mini.waitForExistence(timeout: 4))
        capture(app, "Live mini player")
        openWatchSettings(app)
        XCTAssertTrue(app.buttons["watch.settingsAccount"].waitForExistence(timeout: 4),
                      "Automatic PiP should return to the app without covering the settings button")
        app.buttons["watch.playerSettings"].tap()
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
        goBack(app)
        goBack(app)
        app.buttons["Done"].tap()
        mini.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.43)).tap()
        XCTAssertTrue(surface.waitForExistence(timeout: 4))
        XCTAssertTrue(playPause.waitForNonExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(switchApps("Audio without Picture in Picture"), 4)
        revealMovieControls(app)
        XCTAssertEqual(Int(gear.value as? String ?? ""), automaticStarts, "Audio-only playback opened a PiP window")
        func openOptions() {
            XCTAssertTrue((gear.exists && gear.isHittable)
                          || gear.wait(for: \.isHittable, toEqual: true, timeout: 4))
            gear.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 4))
        }
        revealMovieControls(app)
        if playPause.label == "Pause" { playPause.tap() }
        XCTAssertTrue(waitFor(playPause, label: "Play"))
        openOptions()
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
        XCTAssertFalse(scrubber.exists, "The YouTube player supplies its own timeline")
        let embeddedClock = app.buttons["watch.options"]
        let startedWeb = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            Int(embeddedClock.value as? String ?? "") != nil
        }, object: embeddedClock)
        guard XCTWaiter.wait(for: [startedWeb], timeout: 22) == .completed else {
            capture(app, "Manual player could not start")
            return XCTFail("Manually selected YouTube playback never started")
        }
        // Sample beyond two complete stall detection intervals. A single
        // PLAYING event or a working first second isn't proof of playback.
        var samples = [Int]()
        for index in 0...15 {
            if index > 0 { RunLoop.current.run(until: .now.addingTimeInterval(2)) }
            samples.append(Int(embeddedClock.value as? String ?? "") ?? -1)
        }
        print("Manual YouTube playback over thirty seconds \(samples)")
        capture(app, "YouTube playback progress")
        XCTAssertTrue(zip(samples, samples.dropFirst()).allSatisfy { $1 > $0 }, "Manual playback stopped advancing")
        // Web playback should pause outside the app. Check that we don't
        // reload it, switch engines, lose position or show two timelines.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4) || app.state == .runningBackgroundSuspended)
        RunLoop.current.run(until: .now.addingTimeInterval(4))
        app.activate()
        XCTAssertTrue(embeddedClock.waitForExistence(timeout: 6))
        XCTAssertFalse(scrubber.exists)
        let webPosition = try XCTUnwrap(Int(embeddedClock.value as? String ?? ""))
        let prior = try XCTUnwrap(samples.last)
        print("Manual YouTube left at \(prior)s, returned at \(webPosition)s")
        XCTAssertEqual(Double(prior), Double(webPosition), accuracy: 2)
        openOptions()
        let native = app.buttons["watch.native"]
        XCTAssertTrue(native.waitForExistence(timeout: 4))
        capture(app, "Return to Illucet")
        if !native.isHittable { app.swipeUp() }
        native.tap()
        XCTAssertTrue(surface.waitForExistence(timeout: 5))
        XCTAssertTrue(scrubber.waitForExistence(timeout: 40))
        // The initial overlay timer starts while the movie reconnects. Reveal
        // fresh controls instead of racing that timer on a slower display.
        if playPause.exists { _ = playPause.waitForNonExistence(timeout: 5) }
        revealMovieControls(app)
        openOptions()
        if !web.isHittable { app.swipeUp() }
        web.tap()
        XCTAssertTrue(surface.waitForNonExistence(timeout: 5))
        let upper = app.coordinate(withNormalizedOffset: .init(dx: 0.28, dy: 0.164))
        upper.press(forDuration: 0.065, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.28, dy: 0.36)))
        XCTAssertTrue(mini.waitForExistence(timeout: 8))
        XCTAssertFalse(scrubber.exists)
        XCTAssertFalse(app.buttons["watch.miniPlay"].exists, "YouTube owns playback controls")
        capture(app, "YouTube player in Flow")
        mini.tap()
        XCTAssertTrue(gear.waitForExistence(timeout: 6))
        XCTAssertFalse(scrubber.exists)
        app.buttons["watch.close"].tap()
        XCTAssertTrue(mini.waitForExistence(timeout: 6))

        // A capable simulator just used automatic PiP. With automatic startup
        // now disabled, a deliberate request should still open a system window.
        if automaticStarts > 0 {
            mini.tap()
            XCTAssertTrue(gear.waitForExistence(timeout: 5))
            openOptions()
            if !native.isHittable { app.swipeUp() }
            native.tap()
            XCTAssertTrue(scrubber.waitForExistence(timeout: 40))
            if playPause.exists { _ = playPause.waitForNonExistence(timeout: 4) }
            revealMovieControls(app)
            if playPause.label == "Play" { playPause.tap() }
            openOptions()
            let request = app.buttons["watch.startPicture"]
            if !request.isHittable { app.swipeUp() }
            XCTAssertTrue(request.waitForExistence(timeout: 3))
            request.tap()
            XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: 3))
            RunLoop.current.run(until: .now.addingTimeInterval(2))
            capture(app, "Manual Picture in Picture")
            revealMovieControls(app)
            let manualStarts = try XCTUnwrap(Int(gear.value as? String ?? ""))
            print("Manual PiP started \(manualStarts - automaticStarts) times")
            XCTAssertEqual(manualStarts, automaticStarts + 1)
        }
    }
}

extension WatchAndUploadUITests {
    func testYouTubeKitIsAvailableWithGoogleActionsConnected() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-upload-flow-channel"])
        app.buttons["watch.navigation.you"].tap()
        let accounts = app.buttons["watch.accounts"]
        XCTAssertTrue(accounts.waitForExistence(timeout: 5))
        accounts.tap()
        XCTAssertTrue(app.navigationBars["Flow account"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Sample channel"].firstMatch.exists)
        XCTAssertTrue(app.buttons["youtube.reconnect"].exists)
        XCTAssertEqual(app.switches["watch.allowActions"].firstMatch.value as? String, "1")
        let signIn = app.buttons["watch.youtubeHomeSignIn"]
        revealSetting(signIn, in: app)
        XCTAssertEqual(signIn.label, "Sign in with YouTubeKit")
        XCTAssertTrue(app.buttons["watch.youtubeHomeImport"].exists)
        capture(app, "YouTubeKit below connected Google channel")
        signIn.tap()
        XCTAssertTrue(app.navigationBars["YouTubeKit"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["watch.useYouTubeHome"].isEnabled)
        goBack(app)
        XCTAssertTrue(signIn.waitForExistence(timeout: 5))
        let reconnect = app.buttons["youtube.reconnect"]
        for _ in 0..<3 where !reconnect.isHittable {
            feedDrag(app, from: 0.4, to: 0.68)
        }
        XCTAssertTrue(reconnect.isHittable)
        XCTAssertTrue(app.staticTexts["Sample channel"].firstMatch.exists)
    }

    func testOptionalHomeSignInKeepsGoogleSeparate() {
        continueAfterFailure = false
        let app = open("watch")
        app.buttons["watch.sections"].tap()
        XCTAssertTrue(app.buttons["Subscriptions"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Continue from YouTube"].exists)
        app.buttons["For you"].tap()
        app.buttons["watch.navigation.you"].tap()
        XCTAssertTrue(app.buttons["watch.signIn"].waitForExistence(timeout: 4))
        app.buttons["watch.signIn"].tap()
        XCTAssertTrue(app.navigationBars["Flow account"].waitForExistence(timeout: 4))
        let guide = app.buttons["What each sign-in adds"]
        XCTAssertTrue(guide.waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["Both"].exists)
        capture(app, "Sign-in folded")
        guide.tap()
        XCTAssertTrue(app.staticTexts["Both"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["YouTubeKit"].exists)
        XCTAssertFalse(app.staticTexts["Upload"].exists)
        capture(app, "Sign-in choices")
        app.buttons["Done"].tap()
        XCTAssertTrue(guide.waitForNonExistence(timeout: 3))
        app.buttons["watch.signIn"].tap()
        XCTAssertTrue(guide.waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["Both"].exists)
        XCTAssertFalse(app.buttons["youtube.connect"].isEnabled)
        XCTAssertFalse(app.switches["watch.saveYouTubePlays"].exists)
        let browser = app.buttons["watch.youtubeHomeSignIn"]
        revealSetting(browser, in: app)
        XCTAssertEqual(browser.label, "Sign in with YouTubeKit")
        XCTAssertTrue(app.buttons["watch.youtubeHomeImport"].exists)
        for note in ["YouTube can save your searches and watch progress", "Keep cookie files private"] {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", note)).firstMatch.exists)
        }
        capture(app, "Sign-in options")
        browser.tap()
        XCTAssertTrue(app.navigationBars["YouTubeKit"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "turn either off in Accounts")).firstMatch.exists)
        XCTAssertFalse(app.buttons["watch.useYouTubeHome"].isEnabled)
        XCTAssertFalse(app.buttons["Try again"].exists)
        app.buttons["watch.signInHelp"].tap()
        XCTAssertTrue(app.buttons["Open YouTube"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Restart Google sign-in"].exists)
        capture(app, "Sign-in help")
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            app.navigationBars["YouTubeKit"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.buttons["Open YouTube"].waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["watch.useYouTubeHome"].isEnabled)
        goBack(app)
        XCTAssertFalse(app.buttons["youtube.connect"].isEnabled)
        XCTAssertFalse(app.switches["watch.youtubeHomeSearch"].exists)
    }

    func testOptionalUploadButtonReturnsToFlowAndKeepsWorkspaceClean() {
        continueAfterFailure = false
        let app = open("watch")
        let upload = app.buttons["watch.upload"]
        XCTAssertFalse(upload.exists)
        openWatchSettings(app)
        app.buttons["watch.feedSettings"].tap()
        let toggle = app.switches["watch.showUpload"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        goBack(app)
        XCTAssertTrue(app.navigationBars["Flow settings"].waitForExistence(timeout: 4))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Flow settings"].waitForNonExistence(timeout: 4))
        let home = app.buttons["watch.navigation.home"]
        home.tap()
        XCTAssertTrue(home.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(upload.waitForExistence(timeout: 4))
        capture(app, "Flow header with Upload")
        // Exercise a real finger location in the pinned header.
        upload.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["upload.files"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.segmentedControls["upload.visibility"].exists)
        app.buttons["upload.close"].tap()
        XCTAssertTrue(upload.waitForExistence(timeout: 4))
        app.buttons["watch.navigation.exit"].tap()
        XCTAssertTrue(waitForWorkspaceShell(app))
        XCTAssertFalse(app.buttons["navigation.upload"].exists)
        selectWorkspaceTab("Settings", in: app)
        app.buttons["settings.upload"].tap()
        XCTAssertTrue(app.buttons["upload.files"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.segmentedControls["upload.visibility"].exists)
        app.buttons["upload.close"].tap()
        XCTAssertTrue(app.buttons["settings.upload"].waitForExistence(timeout: 4))
    }

    func testUploadShowsFlowChannelAndOffersOverrideOnlyInSettings() {
        continueAfterFailure = false
        let app = open("upload", extras: ["--ui-upload-flow-channel"])
        let status = app.descendants(matching: .any)["upload.destination"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 4))
        XCTAssertTrue(status.label.contains("Sample channel"))
        XCTAssertFalse(app.buttons["upload.account"].exists)
        XCTAssertFalse(app.segmentedControls["upload.visibility"].exists)
        XCTAssertFalse(app.buttons["youtube.connect"].exists)
        capture(app, "Upload using Flow")
        app.buttons["upload.defaults"].tap()
        app.buttons["upload.accounts"].tap()
        let change = app.buttons["upload.changeDestination"]
        XCTAssertTrue(change.waitForExistence(timeout: 4))
        XCTAssertFalse(app.textFields["youtube.clientID"].exists)
        XCTAssertFalse(app.buttons["youtube.connect"].exists)
        capture(app, "Upload channel selection")
        change.tap()
        XCTAssertTrue(app.textFields["youtube.clientID"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["youtube.connect"].isEnabled)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["YouTube Upload"].waitForNonExistence(timeout: 4))
        app.buttons["Done"].tap()
        XCTAssertTrue(status.waitForExistence(timeout: 4))
        XCTAssertTrue(status.label.contains("Sample channel"))
    }

    func testVisibilityAndAccountSeparation() {
        let app = open("upload")
        let privacy = app.segmentedControls["upload.visibility"]
        XCTAssertTrue(app.buttons["upload.defaults"].waitForExistence(timeout: 5))
        XCTAssertFalse(privacy.exists)
        app.buttons["upload.defaults"].tap()
        XCTAssertTrue(privacy.waitForExistence(timeout: 5))
        XCTAssertTrue(privacy.buttons["Unlisted"].isSelected)
        capture(app, "Upload with unlisted visibility")
        privacy.buttons["Public"].tap()
        let link = app.switches["Show share link"]
        XCTAssertTrue(link.waitForExistence(timeout: 3))
        XCTAssertEqual(link.value as? String, "1")
        // The switch's accessibility frame spans the row, even on iPad.
        link.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5)).withOffset(.init(dx: -25, dy: 0)).tap()
        XCTAssertEqual(link.value as? String, "0")
        privacy.buttons["Private"].tap()
        XCTAssertFalse(link.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'No link is shown'")).firstMatch.exists)
        privacy.buttons["Public"].tap()
        XCTAssertEqual(link.value as? String, "0")
        XCTAssertTrue(app.switches["upload.quick"].waitForExistence(timeout: 4))
        capture(app, "Public upload defaults")
        app.buttons["Done"].tap()
        app.buttons["upload.account"].tap()
        XCTAssertTrue(app.navigationBars["YouTube Upload"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["youtube.connect"].isEnabled)
        XCTAssertFalse(app.buttons["watch.youtubeHomeSignIn"].exists)
        XCTAssertFalse(app.buttons["watch.youtubeHomeImport"].exists)
        XCTAssertFalse(app.buttons["What each sign-in adds"].exists)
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
        app.buttons["watch.feedSettings"].tap()
        let shorts = app.switches["watch.shorts"]
        XCTAssertTrue(shorts.waitForExistence(timeout: 4))
        shorts.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
        capture(app, "Watch preferences")
        goBack(app)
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
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "0:10"))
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
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "0:10"))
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
            feedDrag(app, from: 0.72, to: 0.34)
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
        goBack(app)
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
        // Upload now occupies a sheet above every workspace. It has no
        // floating navigation bar of its own.
        let footer = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Switch apps or lock'")).firstMatch
        for _ in 0..<3 where !footer.isHittable || footer.frame.maxY > app.frame.maxY { app.swipeUp() }
        XCTAssertTrue(footer.isHittable)
        XCTAssertLessThanOrEqual(footer.frame.maxY, app.frame.maxY)
        XCTAssertTrue(app.buttons["upload.close"].isHittable)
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
        // Pull on the feed itself, below the floating title and action buttons.
        feedDrag(app, from: 0.18, to: 0.82)
    }

    private func feedDrag(_ app: XCUIApplication, from: Double, to: Double, velocity: XCUIGestureVelocity = .fast) {
        // On an open Duo the application can still report the cover display's bounds.
        let window = app.windows.firstMatch
        let base: XCUIElement = window.frame.isEmpty ? app : window
        let start = base.coordinate(withNormalizedOffset: .init(dx: 0.46, dy: from))
        let end = base.coordinate(withNormalizedOffset: .init(dx: 0.46, dy: to))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0.35)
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
            if leaving && UIDevice.current.userInterfaceIdiom == .pad {
                XCTAssertTrue(app.buttons["navigation.queue"].waitForExistence(timeout: 5))
                XCTAssertFalse(home.exists)
                XCTAssertTrue(app.staticTexts["Save it for later."].exists)
                continue
            }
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
            XCTAssertTrue(app.buttons["navigation.download"].waitForExistence(timeout: 4))
            XCTAssertFalse(app.buttons["navigation.upload"].exists)
            XCTAssertFalse(exit.exists)
        }
    }

    func testDirectFlowLaunchBuildsDownloadOnFirstExit() {
        let app = open("watch")
        let exit = app.buttons["watch.navigation.exit"]
        XCTAssertTrue(exit.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["navigation.queue"].exists)
        exit.tap()
        XCTAssertTrue(app.buttons["navigation.queue"].waitForExistence(timeout: 6))
        XCTAssertFalse(exit.exists)
        selectWorkspaceTab("Watch", in: app)
        XCTAssertTrue(exit.waitForExistence(timeout: 6))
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
            XCTAssertFalse(app.staticTexts["watch.memoryBadge"].exists)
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
        saveFirstHomeVideo(app)
        app.buttons["watch.video.YE7VzlLtp-4"].tap()
        app.buttons["watch.playPause"].tap()
        doubleTapForward(app)
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "0:10"))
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
        goBack(app)
        app.buttons["watch.resume.YE7VzlLtp-4"].tap()
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "0:10"))
        dismissMovie(app)
        app.buttons["watch.profileSearch"].tap()
        XCTAssertTrue(app.textFields["watch.search"].waitForExistence(timeout: 4))
        app.buttons["watch.leaveSearch"].tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 4))
        exit.tap()
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(app.buttons["navigation.queue"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["download.paste"].isHittable)
        } else {
            XCTAssertTrue(app.buttons["navigation.download"].waitForExistence(timeout: 4))
            XCTAssertTrue(app.buttons["navigation.download"].isSelected)
        }
        XCTAssertFalse(home.exists)
        capture(app, "Exit returns to Download")
    }

    func testShelfShortReturnsToDockedMovieAfterCommentsAndSlowEdgeDrag() throws {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        app.buttons["watch.close"].tap()
        let mini = app.buttons["watch.miniPlay"]
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        let card = app.buttons["watch.video.shortClip01"]
        if !card.isHittable { feedDrag(app, from: 0.794, to: 0.097) }
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        card.tap()
        let comments = app.buttons["watch.shortComments"]
        XCTAssertTrue(comments.waitForExistence(timeout: 4))
        XCTAssertTrue(mini.waitForNonExistence(timeout: 3))
        comments.tap()
        let close = app.buttons["watch.closeComments"]
        XCTAssertTrue(close.waitForExistence(timeout: 4))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 4))
        let page = app.buttons["watch.playPause"]
        XCTAssertTrue(page.waitForExistence(timeout: 4))
        // Rest a thumb at the screen edge before committing to Back.
        // The speed hold and the vertical pager should leave this drag alone.
        let edge = app.coordinate(withNormalizedOffset: .init(dx: 0, dy: 0.36)).withOffset(.init(dx: 16, dy: 0))
        let destination = app.coordinate(withNormalizedOffset: .init(dx: 0.72, dy: 0.37))
        edge.press(forDuration: 0.42, thenDragTo: destination, withVelocity: .default, thenHoldForDuration: 0)
        XCTAssertTrue(comments.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["watch.navigation.home"].isSelected)
        XCTAssertTrue(waitFor(mini, label: "Pause"))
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
        let window = movieWindow(app)
        let tablet = window.width >= 620 && window.height >= 520
        // The Duo cover reserves a side strip for the status bar and
        // vertical tools. Only that strip may sit outside a phone card.
        let toolbar = app.buttons["watch.queue"].frame
        let beside = !tablet && (toolbar.midX > first.frame.maxX || toolbar.midX < first.frame.minX)
        var width = beside ? first.frame.width : window.width
        if tablet {
            let second = app.buttons["watch.poster.sampleFilm1"]
            XCTAssertTrue(second.exists)
            if UIDevice.current.userInterfaceIdiom == .phone {
                // Unfolded phones also reserve a side inset. Both cards
                // and the Short must fill the same usable display.
                width = first.frame.union(second.frame).width + 32
                XCTAssertGreaterThan(width, window.width * 0.9)
                XCTAssertLessThanOrEqual(width, window.width + 1)
                XCTAssertTrue(abs(first.frame.minX - window.minX - 16) <= 1 || abs(window.maxX - second.frame.maxX - 16) <= 1)
            }
            XCTAssertEqual(first.frame.width, (width - 44) / 2, accuracy: 2)
            XCTAssertEqual(first.frame.minY, second.frame.minY, accuracy: 1)
            XCTAssertEqual(second.frame.minX - first.frame.maxX, 12, accuracy: 1)
        } else if beside {
            let offline = app.buttons["watch.offline"].frame
            XCTAssertEqual(toolbar.midX, offline.midX, accuracy: 2)
            XCTAssertTrue(window.contains(toolbar) && !toolbar.intersects(first.frame))
            XCTAssertTrue(abs(first.frame.minX - window.minX) <= 1 || abs(first.frame.maxX - window.maxX) <= 1)
            XCTAssertGreaterThan(width, window.width * 0.8)
            XCTAssertLessThanOrEqual(abs(first.frame.midX - toolbar.midX) - width * 0.5, toolbar.width + 4)
        } else {
            XCTAssertEqual(first.frame.width, window.width, accuracy: 2)
        }
        for action in tablet ? ["more"] : ["like", "comments", "save", "more"] {
            let target = app.buttons["watch.\(action).YE7VzlLtp-4"]
            XCTAssertGreaterThanOrEqual(target.frame.width, 44)
            XCTAssertGreaterThanOrEqual(target.frame.height, 44)
        }
        XCTAssertFalse(app.buttons["watch.previewSound"].exists)
        capture(app, tablet ? "Two movie columns" : "Full width video cards")
        func revealShelf(_ tile: XCUIElement) {
            guard !tablet else { return }
            if window.width <= window.height {
                feedDrag(app, from: 0.794, to: 0.097)
                return
            }
            // On a folded phone in landscape each movie fills most of
            // the screen. Start above the navigation bar on each drag.
            for _ in 0..<6 {
                if tile.exists && tile.frame.minY < window.midY && tile.isHittable { return }
                feedDrag(app, from: 0.68, to: 0.10)
            }
        }
        let firstShort = app.buttons["watch.video.sampleShort"]
        let next = app.buttons["watch.video.shortClip01"]
        let below = app.buttons["watch.video.shortClip02"]
        let last = app.buttons["watch.video.shortClip03"]
        revealShelf(next)
        guard last.waitForExistence(timeout: 4) else {
            capture(app, "Shelf missing")
            return XCTFail("No complete Shorts shelf")
        }
        capture(app, "Shorts shelf")
        XCTAssertEqual(firstShort.value as? String, "New")
        XCTAssertEqual(next.value as? String, "New")
        XCTAssertNotEqual(below.value as? String, "New")
        XCTAssertNotEqual(last.value as? String, "New")
        XCTAssertEqual(firstShort.frame.minY, next.frame.minY, accuracy: 1)
        if tablet {
            XCTAssertEqual(last.frame.minY, firstShort.frame.minY, accuracy: 1)
            XCTAssertLessThan(next.frame.maxX, below.frame.minX)
            XCTAssertLessThan(below.frame.maxX, last.frame.minX)
            if UIDevice.current.userInterfaceIdiom == .phone {
                let second = app.buttons["watch.poster.sampleFilm1"]
                XCTAssertEqual(firstShort.frame.minX, first.frame.minX, accuracy: 1)
                XCTAssertLessThanOrEqual(last.frame.maxX, second.frame.maxX + 1)
            }
        } else {
            XCTAssertEqual(firstShort.frame.minX, below.frame.minX, accuracy: 1)
            XCTAssertEqual(last.frame.minX, next.frame.minX, accuracy: 1)
            XCTAssertLessThan(firstShort.frame.maxY, below.frame.minY)
        }
        XCTAssertGreaterThan(firstShort.frame.height, firstShort.frame.width)
        XCTAssertLessThan(firstShort.frame.maxX, next.frame.minX)
        if !tablet && window.width > window.height {
            // A landscape tile can be taller than the screen. Tap its
            // visible center above the bar, without XCTest auto-scrolling.
            let visible = next.frame.intersection(window.insetBy(dx: 0, dy: 88))
            XCTAssertFalse(visible.isEmpty)
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                .withOffset(.init(dx: visible.midX - window.minX, dy: visible.midY - window.minY)).tap()
        } else {
            next.tap()
        }
        let caption = app.buttons["watch.description"]
        guard waitFor(caption, label: "The sound of light") else {
            capture(app, "Unexpected Short")
            return XCTFail("Did not start at the selected Short")
        }
        capture(app, "Vertical Short")
        XCTAssertTrue(app.buttons["watch.navigation.shorts"].isSelected)
        let surface = app.buttons["watch.playPause"]
        XCTAssertTrue(surface.waitForExistence(timeout: 4))
        XCTAssertEqual(surface.frame.width, width, accuracy: 2)
        XCTAssertGreaterThan(surface.frame.height, window.height * 0.7)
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
        // The scrubber and tab bar take up more of a landscape cover.
        // Exercise the video itself in every orientation.
        func dragPicture(from: CGFloat, to: CGFloat, velocity: XCUIGestureVelocity = .fast) {
            let start = surface.coordinate(withNormalizedOffset: .init(dx: 0.46, dy: from))
            let end = surface.coordinate(withNormalizedOffset: .init(dx: 0.46, dy: to))
            start.press(forDuration: 0.08, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0.35)
        }
        // Releasing a short drag should keep the original clip and its audio.
        dragPicture(from: 0.73, to: 0.56, velocity: .slow)
        XCTAssertEqual(caption.label, "The sound of light")
        XCTAssertEqual(surface.label, "Pause")
        dragPicture(from: 0.76, to: 0.12)
        XCTAssertTrue(waitFor(caption, label: "Into the forest"))
        XCTAssertTrue(waitFor(surface, label: "Play"))
        capture(app, "Next vertical Short")
        dragPicture(from: 0.21, to: 0.81)
        XCTAssertTrue(waitFor(caption, label: "The sound of light"))
        dragPicture(from: 0.21, to: 0.81)
        XCTAssertEqual(caption.label, "The sound of light")
        XCTAssertFalse(app.buttons["watch.like.sampleShort"].exists)
        let edge = surface.coordinate(withNormalizedOffset: .init(dx: 0.01, dy: 0.38))
        edge.press(forDuration: 0.06, thenDragTo: surface.coordinate(withNormalizedOffset: .init(dx: 0.76, dy: 0.38)))
        XCTAssertTrue(firstShort.waitForExistence(timeout: 4))
        pullToRefresh(app)
        capture(app, "After pull to refresh")
        let changed = app.buttons["watch.poster.sampleFilm3"]
        guard changed.waitForExistence(timeout: 5) else { return XCTFail("The pull did not refresh the films") }
        XCTAssertLessThan(changed.frame.minY, window.height / 3)
        revealShelf(app.buttons["watch.video.shortClip07"])
        XCTAssertTrue(app.buttons["watch.video.shortClip07"].waitForExistence(timeout: 4))
        capture(app, "Refreshed Shorts shelf")
    }

    func testTimestampInsertsAtTheCurrentPositionWithoutSubmitting() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-flow-comment-draft"])
        startMovie(app)
        app.buttons["watch.playPause"].tap()
        doubleTapForward(app)
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "0:10"))
        app.buttons["watch.commentPreview"].tap()
        let add = app.buttons["watch.addComment"]
        XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 4))
        add.tap()
        let insert = app.buttons["watch.commentTimestamp"]
        XCTAssertTrue(insert.waitForExistence(timeout: 4))
        XCTAssertTrue(insert.label.contains("0:10"))
        insert.tap()
        let draft = app.descendants(matching: .any)["watch.commentDraft"].firstMatch
        XCTAssertEqual(draft.value as? String, "0:10")
        XCTAssertFalse(app.buttons["Post"].isEnabled)
        capture(app, "Timestamp in comment draft")
        insert.tap()
        XCTAssertEqual(draft.value as? String, "0:10 0:10")
        draft.coordinate(withNormalizedOffset: .init(dx: 0.88, dy: 0.13)).tap()
        draft.typeText(" Nice")
        // typeText may switch iPad to its hardware keyboard bar mid-tap.
        // Wait for the edited value and the sheet's new tap location.
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0:10 0:10 Nice"),
                                               object: draft)
        XCTAssertEqual(XCTWaiter.wait(for: [typed], timeout: 4), .completed)
        XCTAssertTrue(insert.isHittable)
        insert.tap()
        XCTAssertEqual(draft.value as? String, "0:10 0:10 Nice 0:10")
        XCTAssertFalse(app.buttons["Post"].isEnabled)
    }

    func testSavePickerAndSessionAreSharedByFeedAndPlayer() {
        continueAfterFailure = false
        let app = open("watch")
        let save = app.buttons["watch.save.YE7VzlLtp-4"]
        let choice = app.buttons["watch.pickSaved"]
        XCTAssertTrue(save.waitForExistence(timeout: 4))
        save.tap()
        XCTAssertTrue(choice.waitForExistence(timeout: 4))
        capture(app, "Choose a playlist")
        choice.tap()
        XCTAssertTrue(waitFor(save, label: "Remove from Saved in Illucet"))
        startMovie(app)
        XCTAssertTrue(waitFor(save, label: "Remove from Saved in Illucet"))
        save.tap()
        XCTAssertTrue(waitFor(save, label: "Save to playlist"))
        save.tap()
        XCTAssertTrue(choice.waitForExistence(timeout: 4))
        choice.tap()
        revealMovieControls(app)
        dismissMovie(app)
        XCTAssertTrue(waitFor(save, label: "Remove from Saved in Illucet"))
        app.swipeUp(velocity: .slow)
        let another = app.buttons["watch.save.sampleFilm1"]
        XCTAssertTrue(another.waitForExistence(timeout: 4))
        XCTAssertEqual(another.label, "Save to Saved in Illucet")
        another.tap()
        XCTAssertTrue(waitFor(another, label: "Remove from Saved in Illucet"))
        XCTAssertFalse(choice.exists)
    }

    func testThumbnailShortcutsCanReplaceRemoveAndAddWithoutWrapping() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-flow-long-byline"])
        let like = app.buttons["watch.like.YE7VzlLtp-4"]
        let more = app.buttons["watch.more.YE7VzlLtp-4"]
        XCTAssertTrue(like.waitForExistence(timeout: 5))
        XCTAssertEqual(like.frame.midY, more.frame.midY, accuracy: 2)
        let avatar = app.buttons["watch.channel.YE7VzlLtp-4"].firstMatch
        XCTAssertTrue(avatar.label.contains("The Infographics Show"))
        XCTAssertEqual(avatar.frame.midY, like.frame.midY, accuracy: 4)
        capture(app, "Thumbnail shortcut row")
        openWatchSettings(app)
        app.buttons["watch.feedSettings"].tap()
        let layout = app.buttons["watch.layout"]
        revealSetting(layout, in: app)
        layout.tap()
        app.buttons["watch.feedActions"].tap()
        let replace = app.buttons["watch.shortcut.replace.next"]
        XCTAssertTrue(replace.waitForExistence(timeout: 4))
        capture(app, "Choose thumbnail shortcuts")
        replace.tap()
        app.buttons["Replace Comments"].tap()
        let remove = app.buttons["watch.shortcut.remove.next"]
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        remove.tap()
        let add = app.buttons["watch.shortcut.add.next"]
        XCTAssertTrue(add.waitForExistence(timeout: 4))
        add.tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        goBack(app)
        goBack(app)
        goBack(app)
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        let next = app.buttons["watch.next.YE7VzlLtp-4"]
        XCTAssertTrue(next.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["watch.comments.YE7VzlLtp-4"].exists)
        XCTAssertGreaterThan(next.frame.midX, more.frame.midX)
        XCTAssertEqual(next.frame.midY, like.frame.midY, accuracy: 2)
        next.tap()
        XCTAssertTrue(waitFor(next, label: "Up next"))
        capture(app, "Custom thumbnail shortcuts")
    }

    private func saveFirstHomeVideo(_ app: XCUIApplication) {
        if UIDevice.current.userInterfaceIdiom == .pad {
            app.buttons["watch.more.YE7VzlLtp-4"].tap()
            app.buttons["Save in Illucet"].tap()
        } else {
            app.buttons["watch.save.YE7VzlLtp-4"].tap()
            app.buttons["watch.pickSaved"].tap()
        }
    }

    func testGuestMenuQueuePlaylistsAndFeedback() {
        let app = open("watch")
        let more = app.buttons["watch.more.YE7VzlLtp-4"]
        XCTAssertTrue(more.waitForExistence(timeout: 4))
        saveFirstHomeVideo(app)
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
        let weekend = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Weekend'")).firstMatch
        guard weekend.waitForExistence(timeout: 4) else {
            capture(app, "Local playlist")
            return XCTFail("Saved playlist unavailable")
        }
        capture(app, "Local playlists")
        weekend.tap()
        XCTAssertTrue(app.buttons["watch.listItem.YE7VzlLtp-4"].waitForExistence(timeout: 4))
        goBack(app)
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
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        if tablet { startMovie(app) }
        let discussion = app.buttons[tablet ? "watch.commentPreview" : "watch.comments.YE7VzlLtp-4"]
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
        let mini = app.descendants(matching: .any)["watch.mini"]
        XCTAssertTrue(mini.waitForExistence(timeout: 3))
        mini.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.42)).tap()
        XCTAssertTrue(app.buttons["watch.commentPreview"].waitForExistence(timeout: 4))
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
                func toggle(_ target: String) -> Bool {
                    captions.tap()
                    // An uninspected caption hint is resolved on the first tap.
                    // A live result can legitimately have no usable text track.
                    let predicate = target == "On"
                        ? NSPredicate(format: "value == 'On' OR (value == 'Unavailable' AND enabled == false)")
                        : NSPredicate(format: "value == %@", target)
                    let changed = XCTNSPredicateExpectation(predicate: predicate, object: captions)
                    XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
                    // The actual player should continue while captions change.
                    if timeline.exists, let time = timeline.value as? String {
                        let advanced = XCTNSPredicateExpectation(
                            predicate: NSPredicate(format: "exists == true AND value != %@", time), object: timeline)
                        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 8), .completed)
                    }
                    if target == "On", captions.value as? String == "Unavailable" {
                        XCTAssertFalse(captions.isEnabled)
                        print("No usable caption track after checking the live result.")
                        return false
                    }
                    XCTAssertEqual(captions.value as? String, target)
                    return true
                }
                if toggle("On") {
                    capture(app, "Changed caption state")
                    if captions.isEnabled { XCTAssertTrue(toggle("Off")) }
                    else { XCTAssertEqual(captions.value as? String, "Unavailable") }
                }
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
        // Complete both text entries before rotating the movie. On either
        // device XCTest can miss keyboard animation completion after rotation.
        let samples = [("https://www.youtube.com/shorts/NhM-Y89s8yo", true), ("https://youtu.be/YE7VzlLtp-4", false)]
        for (index, sample) in samples.enumerated() {
            let (url, short) = sample
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            if index > 0 { input.tap() } // Opening search already focuses the field.
            // After rotating the iPad, submitting in the same keyboard event as
            // the URL can leave XCTest waiting for an animation on every tap.
            input.typeText(url)
            let entered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", url), object: input)
            guard XCTWaiter.wait(for: [entered], timeout: 4) == .completed else {
                return XCTFail("The search field did not receive the full video link")
            }
            input.typeText("\n")
            let control = app.buttons["watch.playPause"]
            if short {
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    control.exists || app.staticTexts["watch.liveShortIssue"].exists
                }, object: app)
                guard XCTWaiter.wait(for: [ready], timeout: 40) == .completed, control.exists else {
                    capture(app, "Missing Short player")
                    let issue = app.staticTexts["watch.liveShortIssue"]
                    return XCTFail(issue.exists ? issue.label : "No Short playback controls appeared")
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
                app.buttons["watch.pickSaved"].tap()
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
            let reply = app.descendants(matching: .any).matching(identifier: "watch.reply").firstMatch
            let empty = list.staticTexts.matching(identifier: "watch.noReplies")
            var attempts = 0
            for _ in 0..<12 {
                if let button = threads.allElementsBoundByIndex.first(where: \.isHittable) {
                    // A public thread can still advertise deleted or hidden replies.
                    // Try another only after the app explicitly reports an empty result.
                    let before = empty.count
                    button.tap()
                    attempts += 1
                    if reply.waitForExistence(timeout: 3) { break }
                    guard empty.count > before, attempts < 3 else { break }
                    continue
                }
                let from = list.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.85))
                let to = list.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.18))
                from.press(forDuration: 0.08, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0.3)
            }
            XCTAssertTrue(reply.waitForExistence(timeout: 2), "No real reply in the public discussion")
            capture(app, short ? "Short replies" : "Film replies")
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
                control.coordinate(withNormalizedOffset: .init(dx: 0.39, dy: 0.76)).press(forDuration: 0.52)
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
            if short {
                let from = control.coordinate(withNormalizedOffset: .init(dx: 0.01, dy: 0.38))
                from.press(forDuration: 0.07, thenDragTo: control.coordinate(withNormalizedOffset: .init(dx: 0.82, dy: 0.38)))
                XCTAssertTrue(input.waitForExistence(timeout: 5))
            } else { dismissMovie(app) }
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
    func testFlowSettingsFindVideosAndOpenTheMatchingControls() {
        continueAfterFailure = false
        let app = open("watch")
        openWatchSettings(app)
        let field = app.textFields["watch.findSetting"]
        XCTAssertTrue(field.waitForExistence(timeout: 4) && field.isHittable)
        XCTAssertFalse(app.buttons["watch.downloadDefaults"].exists)
        capture(app, "Flow settings")
        field.tap()
        field.typeText("videos\n")
        let speed = app.buttons["watch.match.Speed and playback.Videos"]
        XCTAssertTrue(speed.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["watch.match.Speed and playback.Show captions on long videos"].exists)
        let end = app.buttons["watch.match.Speed and playback.After a Short"]
        revealSetting(end, in: app)
        capture(app, "Find video settings")
        end.tap()
        XCTAssertTrue(app.navigationBars["Speed and playback"].waitForExistence(timeout: 4))
        let control = app.buttons["watch.shortEnd"]
        XCTAssertTrue(control.waitForExistence(timeout: 4) && control.isHittable)
        capture(app, "Jump to autoplay")
        goBack(app)
        let clear = app.buttons["watch.clearSettingsSearch"]
        if !clear.isHittable { app.swipeDown() }
        clear.tap()
        field.tap()
        field.typeText("memory wifi\n")
        let preload = app.buttons["watch.match.Speed and playback.Aggressive preloading"]
        XCTAssertTrue(preload.waitForExistence(timeout: 3))
        preload.tap()
        let toggle = app.switches["watch.aggressivePreloading"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3) && toggle.isHittable)
        goBack(app)
        clear.tap()
        field.tap()
        field.typeText("xyzzy\n")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'No Results'")).firstMatch.waitForExistence(timeout: 3))
        clear.tap()
        app.buttons["watch.playerSettings"].tap()
        XCTAssertTrue(app.switches["watch.shareTime"].waitForExistence(timeout: 3))
        capture(app, "Player settings")
    }

    func testCellularHomePreloadingIsOptInAndSearchable() {
        continueAfterFailure = false
        let app = open("watch")
        openWatchSettings(app)
        let field = app.textFields["watch.findSetting"]
        field.tap()
        field.typeText("5G\n")
        let hit = app.buttons["watch.match.Speed and playback.Preload on cellular"]
        XCTAssertTrue(hit.waitForExistence(timeout: 4))
        hit.tap()
        let option = app.switches["watch.preloadOnCellular"]
        XCTAssertTrue(option.waitForExistence(timeout: 4) && option.isHittable)
        XCTAssertEqual(option.value as? String, "0")
        let position = option.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5))
        position.tap()
        XCTAssertEqual(option.value as? String, "1")
        goBack(app)
        hit.tap()
        XCTAssertTrue(option.waitForExistence(timeout: 4))
        XCTAssertEqual(option.value as? String, "1")
        position.tap()
        XCTAssertEqual(option.value as? String, "0")
    }

    func testFlowSettingsSearchOpensDownloadChoicesAndGoogleSetupInLightMode() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-light-appearance"])
        openWatchSettings(app)
        let field = app.textFields["watch.findSetting"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        capture(app, "Light Flow settings")
        field.tap()
        field.typeText("offline replies\n")
        let details = app.buttons["watch.match.Offline downloads.Save description and comments"]
        XCTAssertTrue(details.waitForExistence(timeout: 3))
        details.tap()
        let choice = app.switches["watch.saveOfflineDetails"]
        XCTAssertTrue(choice.waitForExistence(timeout: 4) && choice.isHittable)
        XCTAssertEqual(choice.value as? String, "1")
        capture(app, "Light Offline downloads")
        goBack(app)
        let clear = app.buttons["watch.clearSettingsSearch"]
        clear.tap()
        field.tap()
        field.typeText("bundle id\n")
        let setup = app.buttons["watch.match.Account.Google sign-in setup"]
        XCTAssertTrue(setup.waitForExistence(timeout: 4))
        setup.tap()
        XCTAssertTrue(app.navigationBars["Google sign-in setup"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["youtube.bundleID"].waitForExistence(timeout: 3))
        goBack(app)
        XCTAssertTrue(app.navigationBars["Flow account"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.textFields["youtube.clientID"].exists)
    }

    func testWatchOwnSettingsOfferPreviewControlsAndIndependentDownloads() {
        continueAfterFailure = false
        let app = open("watch")
        XCTAssertTrue(app.buttons["watch.sections"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["watch.section.Subscriptions"].exists)
        openWatchSettings(app)
        app.buttons["watch.feedSettings"].tap()
        capture(app, "Feed settings")
        let previews = app.buttons["watch.previews"]
        if !previews.exists || !previews.isHittable { app.swipeUp() }
        XCTAssertTrue(previews.waitForExistence(timeout: 4))
        for key in ["prepareVideos", "prepareUpcoming", "prepareQueue", "prepareQueueCellular", "shortsAhead"] {
            XCTAssertFalse(app.switches["watch." + key].exists)
        }
        XCTAssertEqual(app.switches["watch.previewCaptionsDefault"].value as? String, "0")
        previews.tap()
        app.buttons["Off"].tap()
        XCTAssertFalse(app.switches["watch.previewCaptionsDefault"].exists)
        let topics = app.buttons["watch.feedTopics"]
        if !topics.exists || !topics.isHittable { app.swipeDown() }
        topics.tap()
        XCTAssertTrue(app.switches["Science"].waitForExistence(timeout: 3))
        app.switches["Science"].coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        capture(app, "Feed topics")
        goBack(app)
        goBack(app)
        let downloads = app.buttons["watch.offlineSettings"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 4))
        downloads.tap()
        let follow = app.switches["watch.followDownload"]
        let details = app.switches["watch.saveOfflineDetails"]
        XCTAssertTrue(details.waitForExistence(timeout: 4))
        XCTAssertEqual(details.value as? String, "1")
        XCTAssertFalse(follow.exists)
        XCTAssertFalse(app.switches["Original thumbnail"].exists)
        XCTAssertFalse(app.buttons["watch.offlineTop"].exists)
        XCTAssertFalse(app.buttons["watch.offlineReplies"].exists)
        XCTAssertEqual(app.switches["watch.downloadSponsorBlock"].value as? String, "0")
        XCTAssertTrue(app.buttons["watch.quality"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["watch.format"].exists)
        XCTAssertFalse(app.buttons["Frame rate"].exists)
        XCTAssertFalse(app.buttons["Video codec"].exists)
        capture(app, "Watch only MP4 defaults")
        goBack(app)
        XCTAssertTrue(downloads.waitForExistence(timeout: 3))
        let summary = downloads.label + (downloads.value as? String ?? "")
        XCTAssertTrue(summary.contains("1080p") && summary.contains("MP4"))
        app.buttons["Done"].tap()
        app.buttons["watch.settings"].tap()
        downloads.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 4))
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
        goBack(app)
        XCTAssertTrue(downloads.waitForExistence(timeout: 4))
        XCTAssertTrue((downloads.label + (downloads.value as? String ?? "")).contains("720p"))
        downloads.tap()
        details.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        let cuts = app.switches["watch.downloadSponsorBlock"]
        cuts.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["watch.downloadCuts"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["watch.downloadCuts"].label.contains("Sponsor"))
        capture(app, "Offline downloads with cuts")
        goBack(app)
        XCTAssertTrue(downloads.waitForExistence(timeout: 4))
        downloads.tap()
        XCTAssertEqual(details.value as? String, "0")
        XCTAssertEqual(cuts.value as? String, "1")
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
            goBack(app)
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

        show("watch.playerSettings", "Player")
        show("watch.playback", "Speed and playback")
        choose("watch.videoSpeed", "1.25×")
        choose("watch.shortSpeed", "1.5×")
        choose("watch.jumpSeconds", "15 seconds")
        choose("watch.shortEnd", "Play next")
        XCTAssertEqual(app.switches["watch.movieCaptions"].value as? String, "0")
        XCTAssertEqual(app.switches["watch.captionsAtZero"].value as? String, "0")
        let aggressive = app.switches["watch.aggressivePreloading"]
        revealSetting(aggressive, in: app)
        XCTAssertEqual(aggressive.value as? String, "0")
        aggressive.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(aggressive.value as? String, "1")
        capture(app, "Speed and playback")
        goBack(app)
        show("watch.seekSettings", "Seek bar")
        let thumb = app.sliders["watch.seekThumb"]
        XCTAssertTrue(thumb.waitForExistence(timeout: 4))
        thumb.adjust(toNormalizedSliderPosition: 0.81)
        app.sliders["watch.seekThickness"].adjust(toNormalizedSliderPosition: 0.7)
        let updated = thumb.value as? String
        capture(app, "Seek bar settings")
        goBack(app)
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
        show("watch.playerSettings", "Player")
        show("watch.seekSettings", "Seek bar")
        XCTAssertEqual(thumb.value as? String, updated)
        goBack(app)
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
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "0:15"))
        doubleTapForward(app)
        let prompt = app.buttons["watch.skipSegment"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 3))
        capture(app, "Ask to skip intro")
        prompt.tap()
        revealMovieControls(app)
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "0:59"))
        app.buttons["watch.chapters"].tap()
        XCTAssertTrue(app.buttons["watch.chapter.0"].waitForExistence(timeout: 4))
        app.swipeUp()
        XCTAssertTrue(app.buttons["watch.segment.hook"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["watch.segment.filler"].exists)
        if !app.buttons["watch.segment.sponsor"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["watch.segment.sponsor"].isHittable)
        capture(app, "Chapter style segment navigation")
        app.buttons["watch.segment.sponsor"].tap()
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "1:47"))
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
        handle.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.08, dy: 0.25)))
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

    func testMovieAllContinuesBeyondSixteenWithNearbyTopics() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-recommendations"])
        startMovie(app)
        let all = app.buttons["watch.recommendations.all"]
        let related = app.buttons["watch.recommendations.related"]
        let adjacent = app.buttons["watch.related.row00000001"]
        let fromSecondPage = app.buttons["watch.related.row00000017"]
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        defer { XCUIDevice.shared.orientation = .portrait }
        let area = UIDevice.current.userInterfaceIdiom == .pad ? app.scrollViews["watch.recommendationRail"] : app.scrollViews["watch.information"]
        for _ in 0..<5 where !related.isHittable { area.swipeUp(velocity: .slow) }
        XCTAssertTrue(related.isHittable)
        related.tap()
        XCTAssertTrue(related.isSelected)
        XCTAssertFalse(adjacent.isHittable)
        all.tap()
        XCTAssertTrue(all.isSelected)
        for _ in 0..<3 where !adjacent.isHittable { area.swipeUp(velocity: .slow) }
        XCTAssertTrue(adjacent.isHittable)
        capture(app, "All mixes nearby topics")
        for _ in 0..<17 where !fromSecondPage.isHittable { area.swipeUp(velocity: .fast) }
        XCTAssertTrue(fromSecondPage.isHittable)
        capture(app, "All continues past sixteen")
    }

    func testPreviousAfterOpeningRecommendationRestoresSavedPosition() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let timeline = app.descendants(matching: .any)["watch.timeline"]
        timeline.coordinate(withNormalizedOffset: .init(dx: 88.5 / 596, dy: 0.78)).tap()
        let saved = timeline.value as? String
        XCTAssertTrue(["1:27 of 9:56", "1:28 of 9:56", "1:29 of 9:56"].contains(saved ?? ""))
        let related = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.related.'")).firstMatch
        for _ in 0..<5 {
            if related.exists, related.isHittable, related.frame.maxY < app.frame.height * 0.9 { break }
            feedDrag(app, from: 0.78, to: 0.44)
        }
        XCTAssertTrue(related.isHittable)
        related.tap()
        XCTAssertTrue(app.buttons["watch.channel.YE7VzlLtp-4"].waitForNonExistence(timeout: 4))
        let previous = app.buttons["watch.backward"]
        XCTAssertTrue(previous.waitForExistence(timeout: 3))
        previous.tap()
        XCTAssertTrue(app.buttons["watch.channel.YE7VzlLtp-4"].waitForExistence(timeout: 4))
        // Static fixtures always start paused. The native guest playback test
        // covers advancement and the audio track after each actual handoff.
        XCTAssertEqual(timeline.value as? String, saved)
    }

    func testMovieDescriptionKeepsPictureInteractiveAndShowsDetails() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-oled"])
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        if tablet { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { XCUIDevice.shared.orientation = .portrait }
        startMovie(app)
        let play = app.buttons["watch.playPause"]
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        let initial = surface.frame
        app.buttons["watch.description"].tap()
        let title = app.staticTexts["watch.movieDescriptionTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        XCTAssertEqual(title.label, "Big Buck Bunny")
        XCTAssertTrue(app.buttons["watch.descriptionChannel"].exists)
        XCTAssertTrue(app.staticTexts["Video details"].exists)
        XCTAssertTrue(app.staticTexts["An offline preview."].exists)
        XCTAssertFalse(app.buttons["watch.navigation.home"].exists)
        XCTAssertEqual(initial.width, surface.frame.width, accuracy: 2)
        XCTAssertEqual(initial.height, surface.frame.height, accuracy: 2)
        if tablet {
            XCTAssertGreaterThanOrEqual(title.frame.minX, surface.frame.maxX)
        } else {
            XCTAssertGreaterThanOrEqual(title.frame.minY, surface.frame.maxY)
        }
        // Let automatic hiding finish before tapping to reveal. A test running
        // exactly at 2.5 seconds otherwise taps the disappearing play control.
        XCTAssertTrue(play.waitForNonExistence(timeout: 5))
        revealMovieControls(app)
        play.tap()
        XCTAssertEqual(play.label, "Play")
        XCTAssertTrue(title.exists)
        capture(app, "Movie information while paused")
        doubleTapForward(app)
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "0:10"))
        XCTAssertTrue(title.exists)
        app.buttons["watch.closeDescription"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["watch.navigation.home"].waitForExistence(timeout: 3))
        app.buttons["watch.description"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        let start = title.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 145)))
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["watch.navigation.home"].waitForExistence(timeout: 3))
    }

    func testLongDescriptionScrollsPastTheTitleAndAlwaysHasACloseButton() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-long-description"])
        startMovie(app)
        app.buttons["watch.playPause"].tap()
        app.buttons["watch.description"].tap()
        let more = app.buttons["watch.expandDescription"]
        let close = app.buttons["watch.closeDescription"]
        let title = app.staticTexts["watch.movieDescriptionTitle"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        let top = close.frame.minY
        if !more.isHittable { feedDrag(app, from: 0.85, to: 0.57) }
        more.tap()
        XCTAssertTrue(waitFor(more, label: "Show less"))
        feedDrag(app, from: 0.87, to: 0.46)
        XCTAssertFalse(title.isHittable)
        XCTAssertEqual(close.frame.minY, top, accuracy: 2)
        XCTAssertTrue(app.buttons["watch.playPause"].isHittable)
        capture(app, "Expanded video description")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["watch.description"].isHittable)
    }

    func testMissingMovieDescriptionDoesNotHideThePlayer() {
        continueAfterFailure = false
        let app = open("watch")
        let card = app.buttons["watch.video.sampleFilm1"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        let info = app.buttons["watch.description"]
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        info.tap()
        let empty = app.staticTexts["watch.noDescription"]
        XCTAssertTrue(empty.waitForExistence(timeout: 4))
        XCTAssertEqual(empty.label, "No description available.")
        XCTAssertTrue(app.buttons["watch.playPause"].isHittable)
        app.buttons["watch.close"].tap()
        XCTAssertTrue(app.buttons["watch.mini"].waitForExistence(timeout: 3))
        XCTAssertFalse(empty.exists)
        XCTAssertTrue(app.buttons["watch.navigation.home"].exists)
    }

    func testBackgroundReturnKeepsTheSameFeedRowInPlace() throws {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-docked-paging"])
        let first = app.buttons["watch.poster.YE7VzlLtp-4"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        feedDrag(app, from: 0.76, to: 0.17)
        XCTAssertFalse(first.isHittable)
        let visible = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.poster.'"))
        let anchor = try XCTUnwrap(visible.allElementsBoundByIndex.first(where: \.isHittable))
        let id = anchor.identifier
        let top = anchor.frame.minY
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        app.activate()
        let restored = app.buttons[id]
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        XCTAssertTrue(restored.isHittable)
        XCTAssertEqual(restored.frame.minY, top, accuracy: 1)
        capture(app, "Feed after app switching")
    }

    func testBackgroundReturnKeepsThePausedMovieAndPlayhead() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let play = app.buttons["watch.playPause"]
        play.tap()
        doubleTapForward(app)
        let clock = app.buttons["watch.elapsed"]
        XCTAssertTrue(waitFor(clock, label: "0:10"))
        for _ in 0..<2 {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
            app.activate()
            XCTAssertTrue(app.buttons["watch.description"].waitForExistence(timeout: 5))
            XCTAssertTrue(waitFor(clock, label: "0:10"))
            XCTAssertEqual(play.label, "Play")
        }
        capture(app, "Paused movie after app switching")
        play.tap()
        XCTAssertTrue(waitFor(play, label: "Pause"))
    }

    #if targetEnvironment(simulator)
    func testUpdateBannerOpensSettingsFromFlow() throws {
        try checkUpdateBanner(cold: false)
    }

    func testDeliveredUpdateOpensSettingsAfterTermination() throws {
        try checkUpdateBanner(cold: true)
    }

    private func checkUpdateBanner(cold: Bool) throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_PICKER_FIXTURE"] == "1" else {
            throw XCTSkip("Requires an isolated simulator with local notification permission.")
        }
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-update-alert"])
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let prompt = board.alerts.containing(NSPredicate(format: "label CONTAINS[c] 'Notifications' OR label CONTAINS[c] 'Illucet'")).firstMatch
        if prompt.waitForExistence(timeout: 3) { prompt.buttons["Allow"].tap() }
        XCTAssertTrue(app.buttons["watch.navigation.home"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        let banner = board.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] 'yt-dlp update available'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        capture(board, "Update notification")
        if cold {
            app.terminate()
            XCTAssertEqual(app.state, .notRunning)
        }
        banner.tap()
        XCTAssertTrue(app.buttons["updates.check"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(app.staticTexts["updates.availableVersion"], label: "2026.12.28.231500"))
        XCTAssertTrue(app.buttons["updates.install"].exists)
        capture(app, "Update notification destination")
    }
    #endif

    func testElapsedTimerTogglesRemainingWithoutSeekingOrPausing() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        doubleTapForward(app)
        let clock = app.buttons["watch.elapsed"]
        XCTAssertTrue(waitFor(clock, label: "0:10"))
        clock.tap()
        XCTAssertTrue(waitFor(clock, label: "-9:46"))
        XCTAssertEqual(clock.value as? String, "of 9:56")
        XCTAssertEqual(app.buttons["watch.playPause"].label, "Pause")
        capture(app, "Remaining time inline")
        app.buttons["watch.playPause"].tap()
        changeMovieSize(app, expand: true)
        XCTAssertTrue(clock.waitForExistence(timeout: 2))
        XCTAssertEqual(clock.label, "-9:46")
        capture(app, "Remaining time in full screen")
        clock.tap()
        XCTAssertEqual(clock.label, "0:10")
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
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "0:10"))
        capture(app, "Previous and next videos")
        app.buttons["watch.options"].tap()
        let quality = app.buttons["watch.movieQuality"]
        XCTAssertTrue(quality.waitForExistence(timeout: 4))
        let qualityFooter = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Buffered video'")).firstMatch
        XCTAssertFalse(qualityFooter.exists)
        capture(app, "Illucet player settings")
        quality.tap()
        app.buttons["720p"].tap()
        XCTAssertEqual(quality.value as? String, "720p")
        XCTAssertFalse(qualityFooter.exists)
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
        XCTAssertEqual(app.buttons["watch.elapsed"].label, "0:10")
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
        let start = main.buttons["settings.startPage"]
        func openStartPageSetting() {
            let opening = main.buttons["settings.opening"]
            // On compact screens the floating bar can cover the row’s center.
            if !opening.exists || !opening.isHittable || opening.frame.maxY > main.frame.maxY - 120 {
                feedDrag(main, from: 0.69, to: 0.41)
            }
            XCTAssertTrue(opening.waitForExistence(timeout: 4))
            opening.tap()
            XCTAssertTrue(start.waitForExistence(timeout: 4))
        }
        openStartPageSetting()
        XCTAssertEqual(start.value as? String, "Download")
        start.tap()
        func choice(_ name: String) -> XCUIElement {
            // The iPad tab bar can also have a Download button.
            main.buttons.matching(NSPredicate(
                format: "label == %@ AND NOT (identifier BEGINSWITH 'navigation.') AND NOT (identifier IN {'arrow.down.circle', 'arrow.up.circle'})",
                name)).firstMatch
        }
        for name in ["Flow", "Upload", "Download"] {
            XCTAssertTrue(choice(name).waitForExistence(timeout: 3))
        }
        capture(main, "Start page choices")
        choice("Flow").tap()
        XCTAssertEqual(start.value as? String, "Flow")
        capture(main, "Start in Flow")

        // A new process must use the saved preference, without a forced tab
        // or the reset flag that would replace the user's choice.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(main.wait(for: .runningBackground, timeout: 5))
        main.terminate()
        main.launchArguments = ["--ui-testing", "--ui-empty-state", "--ui-dark-appearance"]
        main.launch()
        let home = main.buttons["watch.navigation.home"]
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        XCTAssertTrue(home.isSelected)
        XCTAssertFalse(main.buttons["navigation.queue"].exists)
        capture(main, "Flow after cold launch")

        main.buttons["watch.navigation.exit"].tap()
        selectWorkspaceTab("Settings", in: main)
        openStartPageSetting()
        start.tap()
        choice("Download").tap()
        XCTAssertEqual(start.value as? String, "Download")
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
        // This section follows the video limit. It must still be reachable without a second page.
        let home = app.scrollViews["watch.channelPage"]
        let links = home.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.featuredChannel.'"))
        func visibleLink() -> XCUIElement? {
            links.allElementsBoundByIndex.first { $0.isHittable }
        }
        for _ in 0..<14 {
            if visibleLink() != nil { break }
            home.swipeUp(velocity: .fast)
        }
        let linked = try XCTUnwrap(visibleLink())
        XCTAssertTrue(linked.label.contains("@"))
        snapshot("Veritasium featured channels")
        for _ in 0..<14 {
            if app.buttons["watch.channelMore"].isHittable { break }
            home.swipeDown(velocity: .fast)
        }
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

        app.terminate()
        app.launchArguments.append("--ui-featured-creator")
        app.launch()
        XCTAssertTrue(spotlight.waitForExistence(timeout: 50))
        XCTAssertEqual(app.staticTexts["watch.channelName"].label, "Marques Brownlee")
        let studio = revealFeaturedChannel("UCG7J20LhUeLl6y_Emi7OJrA", in: app)
        XCTAssertTrue(studio.label.contains("The Studio"))
        XCTAssertTrue(studio.label.contains("@TheStudio"))
        XCTAssertTrue(studio.label.contains("subscribers"))
        XCTAssertTrue(app.buttons["watch.featuredSubscribe.UCG7J20LhUeLl6y_Emi7OJrA"].isHittable)
        snapshot("MKBHD featured channels")
        let position = studio.frame.minY
        studio.tap()
        XCTAssertTrue(waitFor(app.staticTexts["watch.channelName"], label: "The Studio"))
        XCTAssertTrue(app.buttons["watch.channelMore"].waitForExistence(timeout: 40))
        snapshot("The Studio channel")
        app.buttons["watch.channelClose"].tap()
        XCTAssertTrue(studio.waitForExistence(timeout: 4))
        XCTAssertEqual(studio.frame.minY, position, accuracy: 5)
        XCTAssertTrue(studio.isHittable)
        snapshot("Returned to creator shelf")
    }

    private func revealFeaturedChannel(_ id: String, in app: XCUIApplication) -> XCUIElement {
        let channel = app.buttons["watch.featuredChannel." + id]
        let scroll = app.scrollViews["watch.channelPage"]
        let from = scroll.coordinate(withNormalizedOffset: .init(dx: 0.47, dy: 0.73))
        let to = scroll.coordinate(withNormalizedOffset: .init(dx: 0.47, dy: 0.30))
        for _ in 0..<14 {
            if channel.exists && channel.isHittable && channel.frame.midY < app.frame.height * 0.67 { return channel }
            from.press(forDuration: 0.08, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0.28)
        }
        capture(app, "Missing featured channel")
        XCTFail("The featured channel was not reachable")
        return channel
    }

    func testFeaturedChannelNavigationAndGuestSubscriptionKeepMovie() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-featured-channels"])
        startMovie(app)
        let mini = app.buttons["watch.miniPlay"]
        let avatar = app.buttons["watch.channel.YE7VzlLtp-4"].firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 5))
        avatar.tap()
        XCTAssertTrue(app.buttons["watch.featured.YE7VzlLtp-4"].waitForExistence(timeout: 4))
        let id = "UC" + String(repeating: "A", count: 22)
        let row = revealFeaturedChannel(id, in: app)
        XCTAssertTrue(row.label.contains("@StudioFilms"))
        XCTAssertTrue(app.staticTexts["From the studio"].exists)
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        capture(app, "Channel recommendations with movie")
        let position = row.frame.minY
        row.tap()
        capture(app, "Linked studio profile")
        let name = app.staticTexts["watch.channelName"]
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        XCTAssertEqual(name.label, "Studio Films")
        XCTAssertTrue(app.buttons["watch.channelClose"].isHittable)
        XCTAssertFalse(row.exists)
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        let area = app.scrollViews["watch.channelPage"]
        let edge = area.coordinate(withNormalizedOffset: .init(dx: 0.01, dy: 0.39))
        edge.press(forDuration: 0.06, thenDragTo: area.coordinate(withNormalizedOffset: .init(dx: 0.67, dy: 0.39)))
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        XCTAssertEqual(row.frame.minY, position, accuracy: 5)
        app.buttons["watch.featuredSubscribe." + id].tap()
        XCTAssertTrue(app.navigationBars["Flow account"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["youtube.connect"].isEnabled)
        app.buttons["Done"].tap()
        app.buttons["watch.channelClose"].tap()
        XCTAssertTrue(app.buttons["watch.sections"].waitForExistence(timeout: 4))
        XCTAssertTrue(waitFor(mini, label: "Pause"))
    }

    func testChannelAndSearchKeepMiniPlayerAlive() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let mini = app.buttons["watch.miniPlay"]
        let channel = app.buttons["watch.channel.YE7VzlLtp-4"].firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 4))
        channel.tap()
        let back = app.buttons["watch.channelClose"]
        XCTAssertTrue(back.waitForExistence(timeout: 4))
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        capture(app, "Channel with mini player")
        mini.tap()
        XCTAssertTrue(waitFor(mini, label: "Play"))
        back.tap()
        let search = app.buttons["watch.showSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.tap()
        let input = app.textFields["watch.search"]
        XCTAssertTrue(input.waitForExistence(timeout: 3))
        input.tap()
        input.typeText("blend")
        let owner = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "watch.suggestedChannel.")).firstMatch
        XCTAssertTrue(owner.waitForExistence(timeout: 4))
        XCTAssertTrue(waitFor(mini, label: "Play"))
        mini.tap()
        XCTAssertTrue(waitFor(mini, label: "Pause"))
        capture(app, "Search with mini player")
        app.buttons["watch.miniClose"].tap()
        XCTAssertTrue(mini.waitForNonExistence(timeout: 3))
        XCTAssertTrue(input.exists)
    }

    func testChannelPullsBackFromLeftEdgeAndMovieFollowsDownwardDrag() {
        continueAfterFailure = false
        let app = open("watch")
        let avatar = app.buttons["watch.channel.YE7VzlLtp-4"].firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 5))
        avatar.tap()
        let back = app.buttons["watch.channelClose"]
        XCTAssertTrue(back.waitForExistence(timeout: 4))
        let channel = app.scrollViews["watch.channelPage"]
        XCTAssertTrue(channel.waitForExistence(timeout: 4))
        func point(_ x: CGFloat) -> XCUICoordinate {
            channel.coordinate(withNormalizedOffset: .init(dx: x, dy: 0.39))
        }
        // Start the non-edge gesture on the title, away from tappable upload cells.
        let middle = back.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5)).withOffset(.init(dx: 75, dy: 0))
        middle.press(forDuration: 0.06, thenDragTo: middle.withOffset(.init(dx: 130, dy: 0)))
        XCTAssertTrue(back.isHittable)
        point(0.01).press(forDuration: 0.06, thenDragTo: point(0.65))
        XCTAssertTrue(back.waitForNonExistence(timeout: 4))
        XCTAssertTrue(avatar.isHittable)
        startMovie(app)
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        let origin = surface.coordinate(withNormalizedOffset: .init(dx: 0.32, dy: 0.35))
        origin.press(forDuration: 0.04, thenDragTo: origin.withOffset(.init(dx: 0, dy: 32)),
                     withVelocity: .slow, thenHoldForDuration: 0.03)
        XCTAssertTrue(app.buttons["watch.description"].isHittable)
        origin.press(forDuration: 0.04, thenDragTo: origin.withOffset(.init(dx: 2, dy: 180)),
                     withVelocity: XCUIGestureVelocity(rawValue: 430), thenHoldForDuration: 0.06)
        XCTAssertTrue(app.buttons["watch.miniClose"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["watch.navigation.home"].isHittable)
        capture(app, "Home after pull")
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
    func testPreferencesOfferOptionalMemorySeparateFromHistory() {
        continueAfterFailure = false
        let app = open("watch")
        openWatchSettings(app)
        let preferences = app.buttons["watch.preferences"]
        let history = app.buttons["watch.historySettings"]
        revealSetting(history, in: app)
        XCTAssertFalse(preferences.exists)
        history.tap()
        revealSetting(preferences, in: app)
        preferences.tap()
        let memory = app.switches["watch.includeMemory"]
        XCTAssertTrue(memory.waitForExistence(timeout: 4))
        XCTAssertEqual(memory.value as? String, "1")
        XCTAssertTrue(app.buttons["watch.savePreferences"].isHittable)
        XCTAssertTrue(app.buttons["watch.importPreferences"].isHittable)
        capture(app, "Portable Flow settings")
        memory.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(memory.value as? String, "0")
    }

    func testBackupQuickActionWorksColdAndOverAnOpenSheet() throws {
        continueAfterFailure = false
        let app = open("watch")
        openWatchSettings(app)
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for cold in [false, true] {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(board.wait(for: .runningForeground, timeout: 8))
            if cold { app.terminate() }
            let icon = board.icons.matching(identifier: "Illucet").allElementsBoundByIndex
            if icon.first(where: \.isHittable) == nil {
                for _ in 0..<3 {
                    board.swipeLeft()
                    if board.icons.matching(identifier: "Illucet").allElementsBoundByIndex.contains(where: \.isHittable) { break }
                }
            }
            let target = try XCTUnwrap(board.icons.matching(identifier: "Illucet").allElementsBoundByIndex.first(where: \.isHittable))
            target.press(forDuration: 1.1)
            let action = board.descendants(matching: .any).matching(NSPredicate(
                format: "label == 'Save history and preferences'")).firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 6))
            capture(board, "Illucet quick action")
            action.tap()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            XCTAssertTrue(app.buttons["backup.files"].waitForExistence(timeout: 10))
            capture(app, cold ? "Cold backup shortcut" : "Warm backup shortcut")
            app.buttons["backup.close"].tap()
            XCTAssertTrue(app.buttons["backup.files"].waitForNonExistence(timeout: 6))
            if !cold { XCTAssertTrue(app.navigationBars["Flow settings"].exists) }
        }
    }

    func testCombinedBackupRestoresFromFlowAndIllucet() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let timeline = app.descendants(matching: .any)["watch.timeline"]
        timeline.coordinate(withNormalizedOffset: .init(dx: 88.5 / 596, dy: 0.78)).tap()
        dismissMovie(app)
        openWatchSettings(app)
        app.buttons["watch.feedSettings"].tap()
        let showUpload = app.switches["watch.showUpload"]
        XCTAssertTrue(showUpload.waitForExistence(timeout: 4))
        showUpload.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(showUpload.value as? String, "1")
        goBack(app)
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.exit"].tap()
        selectWorkspaceTab("Settings", in: app)
        let preferences = app.buttons["settings.preferences"]
        revealSetting(preferences, in: app)
        preferences.tap()
        app.buttons["preferences.saveAll"].tap()
        let saveAll = app.buttons["backup.files"]
        XCTAssertTrue(saveAll.waitForExistence(timeout: 5))
        capture(app, "Combined backup contents")
        saveAll.tap()
        let unique = "Illucet-All-\(UUID().uuidString.prefix(8))"
        let field = app.descendants(matching: .any)["DOCPicker.filenameTextField"]
        XCTAssertTrue(field.waitForExistence(timeout: 24))
        let prior = field.value as? String ?? ""
        XCTAssertTrue(prior.hasPrefix("Illucet-Backup-"))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: prior.count) + unique)
        app.buttons["DOCPicker.actionButton"].tap()
        XCTAssertTrue(waitFor(app.staticTexts["backup.result"], label: "Backup saved.", timeout: 18))
        app.buttons["backup.close"].tap()
        XCTAssertTrue(saveAll.waitForNonExistence(timeout: 5))
        func restore(_ identifier: String, cancel: Bool) {
            app.buttons[identifier].tap()
            let file = app.cells.matching(NSPredicate(format: "label CONTAINS %@", unique)).firstMatch
            XCTAssertTrue(file.waitForExistence(timeout: 12))
            file.tap()
            let confirm = app.alerts["Restore Illucet and Flow?"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 8))
            capture(app, "Review combined restore")
            confirm.buttons[cancel ? "Cancel" : "Import"].tap()
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 4))
            if !cancel {
                XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Illucet and Flow preferences restored'"))
                    .firstMatch.waitForExistence(timeout: 8))
            }
        }
        restore("preferences.import", cancel: true)
        restore("preferences.import", cancel: false)
        selectWorkspaceTab("Watch", in: app)
        openWatchSettings(app)
        app.buttons["watch.feedSettings"].tap()
        showUpload.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(showUpload.value as? String, "0")
        goBack(app)
        let history = app.buttons["watch.historySettings"]
        revealSetting(history, in: app)
        history.tap()
        let clear = app.buttons["watch.historyClear"]
        revealSetting(clear, in: app)
        clear.tap()
        app.buttons["Clear history"].tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 4))
        let flowPrefs = app.buttons["watch.preferences"]
        revealSetting(flowPrefs, in: app)
        flowPrefs.tap()
        restore("watch.importPreferences", cancel: false)
        goBack(app)
        XCTAssertTrue(app.buttons["watch.historyExport"].isEnabled)
        goBack(app)
        let feed = app.buttons["watch.feedSettings"]
        for _ in 0..<3 where !feed.isHittable { app.swipeDown() }
        feed.tap()
        XCTAssertEqual(showUpload.value as? String, "1")
    }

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
    // On an open Duo the application can report the secondary display’s
    // portrait frame. On iPad a zero-size system window may be listed first.
    private func movieWindow(_ app: XCUIApplication) -> CGRect {
        let area = app.windows.firstMatch.frame
        return area.isEmpty ? app.frame : area
    }

    private func changeMovieSize(_ app: XCUIApplication, expand: Bool) {
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        XCTAssertTrue(surface.exists || surface.waitForExistence(timeout: 4))
        // The open Duo reserves the status region above the title in portrait.
        // Land on the title itself, or on the picture when controls are hidden.
        let title = app.staticTexts["watch.movieTitle"]
        let start = !expand && title.exists
            ? title.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
            : surface.coordinate(withNormalizedOffset: .init(dx: 0.16, dy: expand ? 0.78 : 0.21))
        let end = surface.coordinate(withNormalizedOffset: .init(dx: 0.16, dy: expand ? 0.12 : 0.74))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.04)
        let description = app.buttons["watch.description"]
        if expand {
            XCTAssertTrue(description.waitForNonExistence(timeout: 3))
            let screen = movieWindow(app)
            if UIDevice.current.userInterfaceIdiom == .phone && min(screen.width, screen.height) < 600 {
                XCTAssertGreaterThan(screen.width, screen.height)
            }
            XCTAssertFalse(app.buttons["watch.navigation.home"].exists)
        } else {
            if !description.waitForExistence(timeout: 4) {
                capture(app, "Unable to return to portrait")
                XCTFail("The movie did not return to the video page.")
            }
            let screen = movieWindow(app)
            if UIDevice.current.userInterfaceIdiom == .phone && min(screen.width, screen.height) < 600 {
                XCTAssertGreaterThan(screen.height, screen.width)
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

    func testPlayerCanSwitchBetweenTwoTitlesActuallyReceived() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-flow-two-titles"])
        startMovie(app)
        let other = app.buttons["watch.otherTitle"]
        XCTAssertTrue(other.waitForExistence(timeout: 5))
        XCTAssertEqual(other.value as? String, "Big Buck Bunny — Short Film")
        other.tap()
        XCTAssertTrue(waitFor(other, label: "Show playback title"))
        XCTAssertEqual(other.value as? String, "Big Buck Bunny")
        capture(app, "Two titles for one video")
        other.tap()
        XCTAssertTrue(waitFor(other, label: "Show listing title"))
        XCTAssertTrue(app.buttons["watch.downloadVideo"].exists)
    }

    func testFlowDownloadFollowsVideoAcrossPlayerFeedAndOffline() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-transfer"])
        startMovie(app)
        let pause = app.buttons["watch.playPause"]
        pause.tap()
        XCTAssertTrue(waitFor(pause, label: "Play"))
        let transfer = app.buttons["watch.downloadVideo"]
        XCTAssertTrue(transfer.isHittable)
        transfer.tap()
        XCTAssertTrue(waitFor(transfer, label: "Cancel download"))
        XCTAssertTrue((transfer.value as? String)?.contains("36%") == true)
        capture(app, "Player download progress")
        revealMovieControls(app)
        dismissMovie(app)
        let card = app.buttons["watch.cardTransfer.YE7VzlLtp-4"]
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        capture(app, "Home download progress")
        let more = app.buttons["watch.more.YE7VzlLtp-4"]
        more.tap()
        let menu = app.buttons["watch.downloadMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        XCTAssertTrue(menu.label.contains("Cancel download"))
        menu.tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 4))
        more.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 4))
        XCTAssertEqual(menu.label, "Download")
        menu.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        app.buttons["watch.offline"].tap()
        let stop = app.buttons["watch.cancelLocal.YE7VzlLtp-4"]
        XCTAssertTrue(stop.waitForExistence(timeout: 4))
        XCTAssertTrue((stop.value as? String)?.contains("36%") == true)
        capture(app, "Offline transfer")
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 4))
        app.buttons["watch.leaveOffline"].tap()
        startMovie(app)
        XCTAssertEqual(transfer.label, "Download video")
        transfer.tap()
        XCTAssertTrue(waitFor(transfer, label: "Cancel download"))
        transfer.tap()
        XCTAssertTrue(waitFor(transfer, label: "Download video"))
    }

    func testInlineAutoplaySitsWithCaptionsAndQueueIsBelowMovie() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let toggle = app.buttons["watch.autoplayQueue"]
        let captions = app.buttons["watch.captions"]
        let queue = app.buttons["watch.playerQueue"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        XCTAssertTrue(captions.exists)
        XCTAssertEqual(toggle.frame.midY, captions.frame.midY, accuracy: 5)
        XCTAssertTrue(queue.isHittable)
        XCTAssertGreaterThan(queue.frame.minY, app.buttons["watch.playPause"].frame.maxY)
        XCTAssertEqual(toggle.value as? String, "Off")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "On")
        capture(app, "Inline autoplay and queue")
        queue.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
    }

    func testPlayerHasDirectActionsWithoutDuplicateItemsOrEstimates() {
        continueAfterFailure = false
        let app = open("watch")
        let card = app.buttons["watch.video.YE7VzlLtp-4"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        XCTAssertTrue(app.buttons["watch.downloadVideo"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["watch.share"].exists)
        XCTAssertEqual(app.buttons["watch.share"].value as? String, "From start")
        XCTAssertFalse(app.buttons["watch.otherTitle"].exists)
        XCTAssertTrue(app.buttons["watch.dislike.YE7VzlLtp-4"].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] 'Estimated dislikes'")).firstMatch.exists)
        app.buttons["watch.more.YE7VzlLtp-4"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Play next"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Download"].isHittable)
        XCTAssertFalse(app.buttons["Share"].isHittable)
    }

    func testTimestampedShareAndDownloadStayAvailableInFullScreen() {
        continueAfterFailure = false
        let app = open("watch")
        openWatchSettings(app)
        app.buttons["watch.playerSettings"].tap()
        let toggle = app.switches["watch.shareTime"]
        // A fast swipe can scroll right through the single-row Sharing section on iPad.
        for _ in 0..<6 {
            if toggle.exists && toggle.isHittable { break }
            feedDrag(app, from: 0.67, to: 0.42)
        }
        XCTAssertTrue(toggle.isHittable)
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        goBack(app)
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        startMovie(app)
        app.buttons["watch.playPause"].tap()
        doubleTapForward(app)
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "0:10"))
        let share = app.buttons["watch.share"]
        let download = app.buttons["watch.downloadVideo"]
        XCTAssertEqual(share.value as? String, "From 0:10")
        XCTAssertTrue(download.isHittable)
        changeMovieSize(app, expand: true)
        XCTAssertTrue(share.isHittable)
        XCTAssertEqual(share.value as? String, "From 0:10")
        XCTAssertTrue(download.isHittable)
        XCTAssertTrue(app.buttons["watch.moreVideos"].isHittable)
        capture(app, "Full screen sharing and download")
        app.buttons["watch.more.YE7VzlLtp-4"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Play next"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Download"].isHittable)
        XCTAssertFalse(app.buttons["Share"].isHittable)
    }

    private func pauseLocalMovie(_ app: XCUIApplication) {
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        XCTAssertTrue(waitFor(surface, label: "Video playing", timeout: 8))
        // Give the tap a full interval before auto-hide. During a slow launch
        // XCTest can otherwise hit the surface as the button fades away.
        let pause = app.buttons["watch.playPause"]
        XCTAssertTrue(pause.waitForNonExistence(timeout: 5))
        revealMovieControls(app)
        pause.tap()
        XCTAssertTrue(waitFor(pause, label: "Play"))
    }

    func testFullScreenMovieUsesTheEntireWindowAndKeepsControlsReachable() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-local-files"])
        app.buttons["watch.offline"].tap()
        let file = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.local.'")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        file.tap()
        pauseLocalMovie(app)
        let pause = app.buttons["watch.playPause"]
        let full = app.buttons["watch.fullScreen"]
        full.tap()
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        let window = app.windows.firstMatch
        let fillsWindow = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let bounds = window.frame
            let area = bounds.isEmpty ? app.frame : bounds
            return area.width > 0 && area.height > 0 && surface.frame.insetBy(dx: -1, dy: -1).contains(area)
        }, object: nil)
        let result = XCTWaiter.wait(for: [fillsWindow], timeout: 5)
        if result != .completed {
            capture(app, "Full screen extent")
            XCTFail("Expected movie surface \(surface.frame) to cover \(movieWindow(app))")
        }
        XCTAssertTrue(full.isHittable)
        XCTAssertTrue(pause.isHittable)
        XCTAssertEqual(pause.frame.midX, surface.frame.midX, accuracy: 2)
        XCTAssertEqual(pause.frame.midY, surface.frame.midY, accuracy: 2)
        capture(app, "Full screen local movie")
        full.tap()
        XCTAssertTrue(app.staticTexts["watch.localTitle"].waitForExistence(timeout: 4))
        app.buttons["watch.close"].tap()
        XCTAssertTrue(app.buttons["watch.miniClose"].waitForExistence(timeout: 4))
    }

    func testLocalMovieUsesFlowAndAutoplaysOnlyDownloads() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-local-files"])
        app.buttons["watch.offline"].tap()
        let files = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.local.'"))
        XCTAssertTrue(files.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(files.count, 3)
        XCTAssertFalse(app.buttons["watch.editDownloads"].exists)
        capture(app, "Airplane downloads")
        files.element(boundBy: 0).tap()
        pauseLocalMovie(app)
        let title = app.staticTexts["watch.localTitle"]
        XCTAssertEqual(title.label, "Morning")
        XCTAssertFalse(app.buttons["watch.backward"].isEnabled)
        XCTAssertEqual(app.buttons["watch.autoplayQueue"].value as? String, "On")
        capture(app, "Flow local player")
        let settings = app.buttons["watch.options"]
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        settings.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["watch.rate"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.switches["watch.autoplayDownloads"].exists)
        XCTAssertFalse(app.buttons["watch.quality"].exists)
        app.buttons["Done"].tap()
        revealMovieControls(app)
        app.buttons["watch.forward"].tap()
        XCTAssertTrue(waitFor(title, label: "Interlude"))
        XCTAssertTrue(waitFor(title, label: "Evening", timeout: 10))
        pauseLocalMovie(app)
        XCTAssertFalse(app.buttons["watch.forward"].isEnabled)
        let minimize = app.buttons["watch.close"]
        XCTAssertTrue(minimize.wait(for: \.isHittable, toEqual: true, timeout: 2))
        minimize.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["watch.miniClose"].waitForExistence(timeout: 4))
        app.buttons["watch.miniClose"].tap()
        XCTAssertTrue(files.firstMatch.waitForExistence(timeout: 5))
        app.buttons["watch.leaveOffline"].tap()
    }

    func testUnavailableDownloadCanBeForgottenWithoutRemovingOtherCopies() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-local-files", "--ui-watch-missing-file"])
        app.buttons["watch.navigation.you"].tap()
        let downloads = app.buttons["watch.libraryDownloads"]
        for _ in 0..<3 where !downloads.isHittable { app.swipeUp() }
        downloads.tap()
        let missing = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.unavailableLocal.'")).firstMatch
        let files = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.local.'"))
        XCTAssertTrue(missing.waitForExistence(timeout: 6))
        XCTAssertEqual(files.count, 3)
        missing.tap()
        app.sheets.buttons["Remove from Flow"].tap()
        XCTAssertTrue(missing.waitForNonExistence(timeout: 5))
        XCTAssertEqual(files.count, 3)
        app.buttons["watch.leaveOffline"].tap()
        app.buttons["watch.navigation.home"].tap()
        app.buttons["watch.offline"].tap()
        XCTAssertTrue(files.firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(missing.exists)
        XCTAssertEqual(files.count, 3)
    }

    func testLocalMovieOrderAndBatchRemoval() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-local-files"])
        let downloads = app.buttons["watch.libraryDownloads"]
        let files = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.local.'"))
        app.buttons["watch.navigation.you"].tap()
        for _ in 0..<3 where !downloads.isHittable { app.swipeUp() }
        downloads.tap()
        let edit = app.buttons["watch.editDownloads"]
        XCTAssertTrue(files.firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(files.count, 3)
        capture(app, "Manage downloads")
        let firstID = files.element(boundBy: 0).identifier
        app.buttons[firstID.replacingOccurrences(of: "watch.local.", with: "watch.removeLocal.")].tap()
        XCTAssertTrue(app.buttons["Remove download"].waitForExistence(timeout: 3))
        if app.buttons["Keep"].exists { app.buttons["Keep"].tap() }
        else { app.coordinate(withNormalizedOffset: .init(dx: 0.08, dy: 0.5)).tap() }
        edit.tap()
        let select = app.buttons["watch.selectDownloads"]
        XCTAssertTrue(select.waitForExistence(timeout: 4))
        capture(app, "Select or move downloads")
        let secondID = files.element(boundBy: 1).identifier
        let firstRow = app.buttons[firstID].frame
        let secondRow = app.buttons[secondID].frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let grab = origin.withOffset(.init(dx: app.frame.width - 29, dy: firstRow.midY))
        grab.press(forDuration: 0.6, thenDragTo: grab.withOffset(.init(dx: 0, dy: secondRow.midY - firstRow.midY + 12)),
                   withVelocity: .slow, thenHoldForDuration: 0.25)
        edit.tap()
        XCTAssertEqual(files.element(boundBy: 0).identifier, secondID)
        app.buttons["watch.leaveOffline"].tap()
        app.buttons["watch.navigation.home"].tap()
        app.buttons["watch.offline"].tap()
        XCTAssertTrue(files.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(files.firstMatch.identifier, secondID)
        app.buttons["watch.leaveOffline"].tap()
        app.buttons["watch.navigation.you"].tap()
        for _ in 0..<3 where !downloads.isHittable { app.swipeUp() }
        downloads.tap()
        XCTAssertTrue(files.firstMatch.waitForExistence(timeout: 5))
        edit.tap()
        select.tap()
        app.buttons["watch.deleteDownloads"].tap()
        app.buttons["Remove downloads"].tap()
        XCTAssertTrue(files.firstMatch.waitForNonExistence(timeout: 7))
        XCTAssertTrue(app.staticTexts["No offline downloads"].exists)
        app.buttons["watch.leaveOffline"].tap()
        app.buttons["watch.navigation.home"].tap()
        app.buttons["watch.offline"].tap()
        XCTAssertTrue(app.staticTexts["No offline downloads"].waitForExistence(timeout: 4))
    }

    func testReadOnlyGoogleSignInOffersActionsBeforeOpeningBrowser() {
        continueAfterFailure = false
        let app = open("watch")
        let profile = app.buttons["watch.navigation.you"]
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        profile.tap()
        app.buttons["watch.signIn"].tap()
        let field = app.textFields["youtube.clientID"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        let actions = app.switches["watch.allowActions"].firstMatch
        XCTAssertEqual(actions.value as? String, "0")
        field.tap()
        field.typeText("123456-test.apps.googleusercontent.com")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        let submit = app.buttons["youtube.connect"]
        if !submit.isHittable { app.swipeUp() }
        submit.tap()
        let alert = app.alerts["Allow YouTube actions?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        XCTAssertTrue(alert.buttons["Continue read-only"].exists)
        XCTAssertTrue(alert.buttons["Allow actions"].exists)
        capture(app, "Read-only sign-in prompt")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertEqual(actions.value as? String, "0")
        XCTAssertTrue(submit.isEnabled)
        XCTAssertFalse(app.webViews.firstMatch.exists)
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
        XCTAssertFalse(app.buttons["youtube.copyBundleID"].exists)
        XCTAssertFalse(app.switches["watch.incognito"].exists)
        let actions = app.switches["watch.allowActions"].firstMatch
        XCTAssertTrue(actions.exists)
        XCTAssertLessThan(actions.frame.midY, app.buttons["youtube.connect"].frame.minY)
        actions.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let choice = actions.value as? String
        XCTAssertEqual(choice, "1")
        let info = app.buttons["youtube.setup"]
        XCTAssertTrue(info.isHittable)
        capture(app, "Watch Google sign in")
        info.tap()
        XCTAssertTrue(app.buttons["youtube.copyBundleID"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["youtube.bundleID"].exists)
        capture(app, "Google sign-in setup")
        goBack(app)
        XCTAssertTrue(app.textFields["youtube.clientID"].waitForExistence(timeout: 3))
        XCTAssertEqual(actions.value as? String, choice)
        XCTAssertFalse(app.buttons["youtube.copyBundleID"].exists)
        app.buttons["Done"].tap()
        let saved = app.buttons["watch.savedVideos"]
        for _ in 0..<3 where !saved.isHittable { app.swipeUp() }
        saved.tap()
        XCTAssertTrue(app.navigationBars["Saved videos"].waitForExistence(timeout: 4))
        XCTAssertTrue(profile.isSelected)
        goBack(app)
        app.buttons["watch.libraryDownloads"].tap()
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 4))
        app.buttons["watch.leaveOffline"].tap()
        XCTAssertTrue(profile.isSelected)
        app.buttons["watch.settings"].tap()
        app.buttons["watch.offlineSettings"].tap()
        XCTAssertTrue(app.switches["watch.saveOfflineDetails"].waitForExistence(timeout: 4))
        capture(app, "Offline download settings")
        goBack(app)
        app.buttons["watch.feedSettings"].tap()
        app.buttons["watch.layout"].tap()
        let toggle = app.switches["watch.showOffline"]
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        goBack(app)
        goBack(app)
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

    func testColdShortsTabPicksUpHomeShelfAsSoonAsItArrives() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-delayed-shelf"])
        XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.descendants(matching: .any)["watch.loadingFeed"].exists)
        app.buttons["watch.navigation.shorts"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["watch.loadingShorts"].waitForExistence(timeout: 2))
        let like = app.buttons["watch.like.sampleShort"]
        XCTAssertTrue(like.waitForExistence(timeout: 12))
        let player = app.buttons["watch.playPause"]
        XCTAssertTrue(player.waitForExistence(timeout: 3))
        // The offline fixture starts paused. Exercise its actual control.
        XCTAssertEqual(player.label, "Play")
        player.tap()
        XCTAssertTrue(waitFor(player, label: "Pause"))
        XCTAssertEqual(like.value as? String, "82")
        XCTAssertEqual(app.buttons["watch.shortComments"].value as? String, "3")
    }

    func testWatchHomeScrollsPastPendingShorts() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-delayed-shelf", "--ui-watch-scroll-past-shelf"])
        let loading = app.descendants(matching: .any)["watch.loadingFeed"]
        let later = app.buttons["watch.poster.sampleFilm3"]
        XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].waitForExistence(timeout: 4))
        for _ in 0..<4 {
            if later.exists && later.isHittable { break }
            feedDrag(app, from: 0.81, to: 0.15)
        }
        XCTAssertTrue(later.isHittable)
        XCTAssertTrue(loading.exists)
        XCTAssertFalse(app.buttons["watch.video.sampleShort"].exists)
        let position = later.frame
        capture(app, "Movies below pending Shorts")
        XCTAssertTrue(loading.waitForNonExistence(timeout: 16))
        XCTAssertTrue(later.isHittable)
        XCTAssertEqual(later.frame.minX, position.minX, accuracy: 1)
        XCTAssertEqual(later.frame.minY, position.minY, accuracy: 1)
        capture(app, "Movies below ready Shorts")
    }

    func testTabletHomeReflowsAndScrollsShorts() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Tablet layout") }
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-repeated-shelves"])
        defer { XCUIDevice.shared.orientation = .portrait }
        let first = app.buttons["watch.poster.YE7VzlLtp-4"]
        let second = app.buttons["watch.poster.sampleFilm1"]
        let third = app.buttons["watch.poster.sampleFilm2"]
        let clip = app.buttons["watch.video.sampleShort"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertEqual(first.frame.minY, second.frame.minY, accuracy: 2)
        XCTAssertGreaterThan(clip.frame.minY, first.frame.maxY)
        XCTAssertGreaterThan(third.frame.minY, clip.frame.maxY)
        if app.frame.width >= 800 && app.frame.width < app.frame.height {
            let fifth = app.buttons["watch.poster.film0000004"]
            XCTAssertTrue(fifth.waitForExistence(timeout: 5))
            XCTAssertEqual(third.frame.minY, fifth.frame.minY, accuracy: 2)
            XCTAssertLessThan(third.frame.width, first.frame.width)
        }
        capture(app, "iPad Home portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        // During rotation XCUITest can report the portrait frames transformed
        // partway to landscape, even after the orientation change completes.
        let landscapeRow = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let screen = app.frame
            let left = first.frame
            let right = second.frame
            return screen.width > screen.height && screen.contains(left) && screen.contains(right)
                && right.minX > left.maxX && abs(left.minY - right.minY) <= 2
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [landscapeRow], timeout: 5), .completed)
        XCTAssertEqual(first.frame.minY, second.frame.minY, accuracy: 2)
        XCTAssertGreaterThan(clip.frame.minY, first.frame.maxY)
        XCTAssertGreaterThan(third.frame.minY, clip.frame.maxY)
        capture(app, "iPad Home landscape")
        XCTAssertTrue(clip.isHittable)
        for (name, firstID, lastID) in [("second", "shortClip04", "shortClip07"),
                                        ("third", "clip0000008", "clip0000011")] {
            let left = app.buttons["watch.video.\(firstID)"]
            let right = app.buttons["watch.video.\(lastID)"]
            for _ in 0..<10 {
                // Keep both activation points clear of the header and the
                // bottom bar. A clipped first tile can still be hittable.
                let offset = left.exists ? (left.frame.midY - app.frame.midY) / app.frame.height : 1
                if abs(offset) < 0.18 { break }
                let from: CGFloat = offset > 0 ? 0.74 : 0.23
                feedDrag(app, from: from, to: from - max(-0.48, min(0.48, offset)), velocity: .slow)
            }
            XCTAssertTrue(left.isHittable && right.isHittable)
            XCTAssertEqual(left.frame.minY, right.frame.minY, accuracy: 2)
            XCTAssertLessThan(left.frame.maxX, right.frame.minX)
            capture(app, "iPad \(name) group of four")
        }
        app.buttons["watch.video.clip0000011"].tap()
        XCTAssertTrue(app.buttons["watch.like.clip0000011"].waitForExistence(timeout: 7))
        XCTAssertTrue(app.buttons["watch.playPause"].waitForExistence(timeout: 5))
    }

    func testLandscapeOpensOnVideoPageAndKeepsManualFullScreenClean() {
        continueAfterFailure = false
        let app = open("watch")
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeRight
        XCTAssertTrue(app.buttons["watch.navigation.home"].waitForExistence(timeout: 5))
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frame = self.movieWindow(app)
            return frame.width > frame.height
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 5), .completed)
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
        if XCUIScreen.screens.count > 1 {
            // After folding or unfolding, the simulated Home button can
            // target the inactive display. Switch apps on the active one.
            XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        } else {
            XCUIDevice.shared.press(.home)
        }
        let away = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [away], timeout: 5), .completed)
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
            app.buttons["watch.playerSettings"].tap()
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
            goBack(app)
            goBack(app)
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

    func testLastShortAdvancesWhenAnotherPageArrives() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-late-shorts"])
        openWatchSettings(app)
        app.buttons["watch.playerSettings"].tap()
        let playback = app.buttons["watch.playback"]
        revealSetting(playback, in: app)
        playback.tap()
        let end = app.buttons["watch.shortEnd"]
        revealSetting(end, in: app)
        XCTAssertEqual(end.value as? String, "Replay")
        end.tap()
        app.buttons["Play next"].firstMatch.tap()
        goBack(app)
        goBack(app)
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].waitForExistence(timeout: 5))
        app.buttons["watch.showSearch"].tap()
        let input = app.textFields["watch.search"]
        input.tap()
        input.typeText("https://www.youtube.com/shorts/shortClip07\n")
        // Start on the final fixture item. The first page finishes before
        // the next batch arrives, so no other page is available at the end.
        XCTAssertTrue(waitFor(app.buttons["watch.description"], label: "Sketchbook in motion", timeout: 8))
        XCTAssertTrue(app.buttons["watch.save.sampleShort"].isHittable)
        XCTAssertFalse(app.buttons["watch.save.shortClip07"].isHittable)
    }

    private func exitShortFromEdge(_ app: XCUIApplication) {
        let edge = app.coordinate(withNormalizedOffset: .init(dx: 0, dy: 0.38)).withOffset(.init(dx: 10, dy: 0))
        let end = app.coordinate(withNormalizedOffset: .init(dx: 0.79, dy: 0.38))
        edge.press(forDuration: 0.06, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.buttons["watch.navigation.home"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["watch.navigation.home"].isSelected)
        XCTAssertTrue(app.buttons["watch.shortComments"].waitForNonExistence(timeout: 3))
    }

    func testExitShortsWhileStillWaitingForShelf() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-delayed-shelf", "--ui-watch-scroll-past-shelf"])
        XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].waitForExistence(timeout: 4))
        app.buttons["watch.navigation.shorts"].tap()
        let loading = app.descendants(matching: .any)["watch.loadingShorts"]
        XCTAssertTrue(loading.waitForExistence(timeout: 3))
        exitShortFromEdge(app)
        XCTAssertFalse(loading.exists)
        XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].isHittable)
    }

    func testExitShortWhileWaitingForFirstFrame() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-loading"])
        app.buttons["watch.navigation.shorts"].tap()
        XCTAssertTrue(app.buttons["watch.shortComments"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["watch.playPause"].exists)
        exitShortFromEdge(app)
        capture(app, "Home after exiting a loading Short")
    }

    func testLimitedShortKeepsCountsAndExitWithoutRetryingComments() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-limited-short"])
        app.buttons["watch.navigation.shorts"].tap()
        let issue = app.staticTexts["watch.liveShortIssue"]
        XCTAssertTrue(issue.waitForExistence(timeout: 4))
        XCTAssertTrue(issue.label.contains("temporarily limited"))
        XCTAssertFalse(app.buttons["watch.retryShort"].exists)
        XCTAssertEqual(app.webViews.count, 0)
        let comments = app.buttons["watch.shortComments"]
        XCTAssertEqual(comments.value as? String, "49")
        comments.tap()
        XCTAssertTrue(app.staticTexts["YouTube is limiting requests. Try again shortly."].waitForExistence(timeout: 3))
        XCTAssertFalse(app.scrollViews["watch.commentsList"].activityIndicators.firstMatch.exists)
        XCTAssertFalse(app.buttons["watch.moreComments"].exists)
        XCTAssertFalse(app.buttons["watch.sortComments.new"].isEnabled)
        capture(app, "Limited Short discussion")
        app.buttons["watch.closeComments"].tap()
        XCTAssertTrue(app.buttons["watch.closeComments"].waitForNonExistence(timeout: 3))
        exitShortFromEdge(app)
    }

    func testPublisherDisabledEmbeddingOffersOnlyTheExternalLink() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-external-movie"])
        app.buttons["watch.poster.YE7VzlLtp-4"].tap()
        let issue = app.staticTexts["watch.movieIssue"]
        XCTAssertTrue(issue.waitForExistence(timeout: 5))
        XCTAssertEqual(issue.label, "This video can’t play outside YouTube.")
        XCTAssertTrue(app.descendants(matching: .any)["watch.openExternal"].isHittable)
        XCTAssertFalse(app.buttons["watch.retryNative"].exists)
        XCTAssertFalse(app.buttons["watch.chooseEmbedded"].exists)
        XCTAssertEqual(app.webViews.count, 0)
        capture(app, "Open externally")
    }

    private func openPlaybackLog(_ app: XCUIApplication) {
        openWatchSettings(app)
        let link = app.buttons["watch.playbackLog"]
        revealSetting(link, in: app)
        link.tap()
        XCTAssertTrue(app.switches["watch.recordPlayback"].waitForExistence(timeout: 4))
    }

    func testPlaybackLogCanBeEnabledReviewedAndCleared() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-failed-movie"])
        let record = app.switches["watch.recordPlayback"]
        let copy = app.buttons["watch.copyPlaybackLog"]
        let clear = app.buttons["watch.clearPlaybackLog"]
        openPlaybackLog(app)
        XCTAssertEqual(record.value as? String, "0")
        XCTAssertFalse(copy.exists)
        record.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Play a video to start the log."].waitForExistence(timeout: 3))
        goBack(app)
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        app.buttons["watch.poster.YE7VzlLtp-4"].tap()
        let retry = app.buttons["watch.retryNative"]
        XCTAssertTrue(retry.waitForExistence(timeout: 4))
        retry.tap()
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "1:07"))
        dismissMovie(app)
        openPlaybackLog(app)
        XCTAssertTrue(copy.waitForExistence(timeout: 3))
        let report = app.staticTexts["watch.playbackReport"].label
        XCTAssertTrue(report.contains("movie gaveUp"))
        XCTAssertTrue(report.contains("movie retry"))
        XCTAssertFalse(report.contains("YE7VzlLtp-4") || report.contains("Bunny"))
        capture(app, "Playback log controls")
        // The unit test uses a private pasteboard so a UI run never changes
        // the user's shared clipboard.
        XCTAssertTrue(copy.isHittable)
        clear.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 2))
        XCTAssertEqual(record.value as? String, "1")
        record.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(record.value as? String, "0")
    }

    func testMovieFailureWaitsForManualChoiceAndRetriesInPlace() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-failed-movie"])
        app.buttons["watch.poster.YE7VzlLtp-4"].tap()
        let retry = app.buttons["watch.retryNative"]
        XCTAssertTrue(retry.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["watch.movieIssue"].exists)
        XCTAssertEqual(app.webViews.count, 0)
        capture(app, "Retry movie")
        retry.tap()
        // Offline fixtures expose the clock but start paused.
        XCTAssertTrue(waitFor(app.buttons["watch.elapsed"], label: "1:07"))
        app.buttons["watch.playPause"].tap()
        XCTAssertTrue(waitFor(app.buttons["watch.playPause"], label: "Pause"))
        XCTAssertFalse(retry.exists)
        XCTAssertEqual(app.webViews.count, 0)
    }

    func testFailedShortStaysNativeAndCanRetryOrLeave() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-failed-short"])
        let retry = app.buttons["watch.retryShort"]
        app.buttons["watch.navigation.shorts"].tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["watch.playPause"].exists)
        XCTAssertEqual(app.webViews.count, 0)
        capture(app, "Unavailable Short")
        exitShortFromEdge(app)
        app.buttons["watch.navigation.shorts"].tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 4))
        let rail = app.buttons["watch.shortComments"]
        let before = rail.frame
        retry.tap()
        XCTAssertTrue(app.buttons["watch.playPause"].waitForExistence(timeout: 4))
        XCTAssertFalse(retry.exists)
        XCTAssertEqual(app.webViews.count, 0)
        XCTAssertEqual(rail.frame.midY, before.midY, accuracy: 3)
        app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: before.midX, dy: before.midY)).tap()
        let dismiss = app.buttons["watch.closeComments"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 3))
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 3))
        exitShortFromEdge(app)
    }

    func testAuthorizedPausedMovieReturns() throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_RESUME_LIVE"] == "1" else {
            throw XCTSkip("Run the separate resume-live check.")
        }
        continueAfterFailure = false
        let manualLock = ProcessInfo.processInfo.environment["ILLUCET_RESUME_LOCK"] == "1"
        let remote = ProcessInfo.processInfo.environment["ILLUCET_RESUME_REMOTE"] == "1"
        XCTAssertFalse(remote && manualLock)
        let failure = remote ? "--ui-watch-resume-remote" : "--ui-watch-resume-loss"
        let app = open("watch", extras: ["--ui-watch-resume"] + (manualLock ? [] : [failure]))
        defer { app.terminate() }
        openPlaybackLog(app)
        app.switches["watch.recordPlayback"].coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        goBack(app)
        if remote {
            app.buttons["watch.playerSettings"].tap()
            let background = app.buttons["watch.background"]
            revealSetting(background, in: app)
            background.tap()
            for (name, desired) in [("watch.automaticPiP", "0"), ("watch.backgroundAudio", "1"), ("watch.lockScreen", "1")] {
                let option = app.switches[name]
                XCTAssertTrue(option.waitForExistence(timeout: 4))
                if option.value as? String != desired {
                    option.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
                }
                XCTAssertEqual(option.value as? String, desired)
            }
            goBack(app)
            goBack(app)
        }
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
        let card = app.buttons["watch.video.IObVISRDfvM"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        card.tap()
        let timeline = app.descendants(matching: .any)["watch.timeline"]
        let play = app.buttons["watch.playPause"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 40))
        func seconds() -> Int {
            guard timeline.exists, let value = timeline.value as? String else { return -1 }
            return value.prefix(while: { $0 != " " }).split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
        }
        func verifyProgress(from start: Int) {
            let deadline = ContinuousClock.now + .seconds(15)
            while ContinuousClock.now < deadline && seconds() < start + 2 {
                RunLoop.current.run(until: .now.addingTimeInterval(0.2))
            }
            XCTAssertGreaterThanOrEqual(seconds(), start + 2)
            XCTAssertFalse(app.webViews.firstMatch.exists)
        }
        verifyProgress(from: 0)
        if !manualLock && !remote {
            revealMovieControls(app)
            play.tap()
            XCTAssertTrue(waitFor(play, label: "Play"))
            let position = seconds()
            RunLoop.current.run(until: .now.addingTimeInterval(5))
            XCTAssertEqual(seconds(), position, accuracy: 1)
            play.tap()
            let reused = NSPredicate(format: "value BEGINSWITH 'same item,' AND label == 'Pause'")
            let resumed = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: reused, object: play)], timeout: 5)
            print("Visible resume after five seconds \(play.value as? String ?? "")")
            XCTAssertEqual(resumed, .completed)
            verifyProgress(from: position)
        }
        let cycles = remote ? 2 : 4
        for cycle in 1...cycles {
            revealMovieControls(app)
            XCTAssertEqual(play.label, "Pause")
            play.tap()
            XCTAssertTrue(waitFor(play, label: "Play"))
            if remote, cycle == 1 {
                timeline.coordinate(withNormalizedOffset: .init(dx: 82.5 / 502, dy: 0.78)).tap()
                XCTAssertEqual(seconds(), 82, accuracy: 2)
            }
            let paused = seconds()
            XCTAssertGreaterThan(paused, 0)
            if remote {
                XCUIDevice.shared.press(.home)
                XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
                RunLoop.current.run(until: .now.addingTimeInterval(9))
                app.activate()
                XCTAssertTrue(timeline.waitForExistence(timeout: 5))
                let returned = seconds()
                print("Remote Play \(cycle) from \(paused)s returned at \(returned)s")
                XCTAssertGreaterThanOrEqual(returned, paused + 3)
                XCTAssertLessThanOrEqual(returned, paused + 15)
                verifyProgress(from: returned)
                continue
            }
            if manualLock {
                print("Native resume \(cycle) waiting for simulator lock")
                XCTAssertTrue(app.wait(for: .runningBackground, timeout: 100) || app.state == .runningBackgroundSuspended)
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 100))
                // RunningForeground precedes the simulator's lock screen
                // sliding away. A tap during that animation goes to iOS.
                RunLoop.current.run(until: .now.addingTimeInterval(1.25))
            } else {
                XCUIDevice.shared.press(.home)
                XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
                RunLoop.current.run(until: .now.addingTimeInterval(cycle == 3 ? 17 : 2))
                app.activate()
                // activate() may return during the Home Screen transition.
                // Wait for the paused controls before issuing the one Play tap.
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
                XCTAssertTrue(waitFor(play, label: "Play", timeout: 3) && play.isHittable)
            }
            revealMovieControls(app)
            XCTAssertEqual(play.label, "Play")
            XCTAssertEqual(seconds(), paused, accuracy: 1)
            play.tap()
            if manualLock { XCTAssertTrue(waitFor(play, label: "Pause", timeout: 2)) }
            verifyProgress(from: paused)
            print("Native resume \(cycle) advanced from \(paused)s to \(seconds())s")
        }
        revealMovieControls(app)
        dismissMovie(app)
        openPlaybackLog(app)
        let report = app.staticTexts["watch.playbackReport"].label
        XCTAssertGreaterThanOrEqual(report.components(separatedBy: "movie background paused").count - 1, cycles)
        if !remote { XCTAssertGreaterThanOrEqual(report.components(separatedBy: "movie active paused").count - 1, 4) }
        if remote {
            for tag in ["av -11819", "movie mediaReset", "movie remotePlay", "movie rebuild", "movie active playing"] {
                XCTAssertEqual(report.components(separatedBy: tag).count - 1, cycles, "Expected \(tag)")
            }
            XCTAssertFalse(report.contains("gaveUp") || report.contains("movie alternate"))
        } else if !manualLock {
            XCTAssertEqual(report.components(separatedBy: "movie reconnect").count - 1, 4)
            XCTAssertEqual(report.components(separatedBy: "network -1005").count - 1, 4)
            XCTAssertFalse(report.contains("gaveUp"))
        }
        XCTAssertFalse(report.contains("IObVISRDfvM") || report.contains("9to5Mac") || report.contains("http"))
        capture(app, "Guest playback log after four returns")
    }

    func testAuthorizedColdHomeShortsAndComments() throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_SHELF_LIVE"] == "1" else {
            throw XCTSkip("Run the separate shelf-live check.")
        }
        continueAfterFailure = false
        let injectLoss = ProcessInfo.processInfo.environment["ILLUCET_SHELF_LOSS"] == "1"
        let app = open("watch", extras: injectLoss ? ["--ui-interrupt-short"] : [])
        let rail = app.buttons["watch.shortComments"]
        let first = app.descendants(matching: .any).matching(identifier: "watch.comment").firstMatch
        let pause = app.buttons["watch.playPause"]
        let fourth = ProcessInfo.processInfo.environment["ILLUCET_SHELF_SHORT_ID"]
        let early = fourth != nil && ProcessInfo.processInfo.environment["ILLUCET_SHELF_TAP_MS"] != nil
        let clips = fourth.map { [$0] } ?? ["zHRSYjrXkb4", "_9Jn2j6tcO0", "zHRSYjrXkb4"]
        for (index, id) in clips.enumerated() {
            let tile = app.buttons["watch.video.\(id)"]
            if !early {
                for _ in 0..<3 {
                    if tile.exists, tile.isHittable, tile.frame.midY < app.frame.height * 0.79 { break }
                    feedDrag(app, from: 0.73, to: 0.23, velocity: .slow)
                }
                XCTAssertTrue(tile.waitForExistence(timeout: 5))
            }
            let tapped = ContinuousClock.now
            if !early { tile.tap() }
            XCTAssertTrue(rail.waitForExistence(timeout: 5))
            let initial = rail.value as? String ?? ""
            print("Shelf tap \(index) first rail \(tapped.duration(to: .now)), count \(!initial.isEmpty)")
            if fourth != nil {
                // Measure the same native path without opening comments or
                // requiring that public comments exist on the selected Short.
                guard waitFor(pause, label: "Pause", timeout: 15) else {
                    let issue = app.staticTexts["watch.liveShortIssue"]
                    if issue.exists { print("Shelf tap issue \(issue.label) \(issue.value as? String ?? "")") }
                    return XCTFail("Fourth Short did not start")
                }
                let timeline = app.descendants(matching: .any).matching(identifier: "watch.timeline").firstMatch
                let moving = NSPredicate(format: "exists == true AND value MATCHES %@", ".*[2-9] of .*|.*[1-9][0-9] of .*")
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moving, object: timeline)],
                                              timeout: 8), .completed)
                XCTAssertTrue(app.buttons["watch.like.\(id)"].exists)
                XCTAssertEqual(app.webViews.count, 0)
                let sample = pause.value as? String ?? ""
                print("Shelf tap fourth app events \(sample)")
                XCTAssertFalse(sample.isEmpty || sample.contains("playing pending") || sample.contains("picture pending"))
                capture(app, "Fourth Short from cold Home")
                for _ in 0..<3 {
                    pause.tap()
                    XCTAssertTrue(waitFor(pause, label: "Play"))
                    pause.tap()
                    XCTAssertTrue(waitFor(pause, label: "Pause"))
                }
                XCTAssertFalse(app.staticTexts["watch.liveShortIssue"].exists)
                print("Shelf tap after resumes \(pause.value as? String ?? "")")
                exitShortFromEdge(app)
                for _ in 0..<3 {
                    if tile.exists, tile.isHittable, tile.frame.midY < app.frame.height * 0.79 { break }
                    feedDrag(app, from: 0.73, to: 0.23, velocity: .slow)
                }
                XCTAssertTrue(tile.waitForExistence(timeout: 5))
                tile.tap()
                XCTAssertTrue(waitFor(pause, label: "Pause", timeout: 15))
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moving, object: timeline)],
                                              timeout: 8), .completed)
                XCTAssertTrue(app.buttons["watch.like.\(id)"].exists && !app.staticTexts["watch.liveShortIssue"].exists)
                XCTAssertEqual(app.webViews.count, 0)
                print("Shelf tap reopened \(pause.value as? String ?? "")")
                if injectLoss {
                    let interrupt = app.buttons["trial.stopStream"]
                    XCTAssertTrue(interrupt.waitForExistence(timeout: 4))
                    interrupt.tap()
                    let recovered = NSPredicate(format: "exists == true AND label == 'Pause' AND value CONTAINS 'recovered '")
                    let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: recovered, object: pause)], timeout: 18)
                    let reported = pause.exists ? pause.value as? String ?? "" : "player missing"
                    print("Shelf tap interrupted \(reported)")
                    XCTAssertEqual(result, .completed, reported)
                    XCTAssertTrue(app.buttons["watch.like.\(id)"].isHittable)
                    XCTAssertFalse(app.staticTexts["watch.liveShortIssue"].exists)
                    XCTAssertEqual(app.webViews.count, 0)
                }
                // Check reopening before deliberately completing the clip.
                // Hide Finished removes it from Home after the first pass.
                if ProcessInfo.processInfo.environment["ILLUCET_SHELF_REPLAY"] == "1" {
                    let duration = (timeline.value as? String ?? "").components(separatedBy: " of ").last ?? ""
                    let length = duration.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
                    XCTAssertGreaterThan(length, 0)
                    // Measure uninterrupted playback. Scrubbing near the end can itself cause a rebuffer.
                    let wrapped = NSPredicate(format: "value CONTAINS 'advanced ' AND NOT value CONTAINS 'advanced pending'")
                    let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: wrapped, object: pause)],
                                                timeout: TimeInterval(min(length, 180) + 15))
                    let events = pause.value as? String ?? ""
                    print("Shelf tap replay \(events)")
                    XCTAssertEqual(result, .completed)
                    XCTAssertEqual(pause.label, "Pause")
                    XCTAssertFalse(events.contains("rebuffer") || events.contains("loop pending") || events.contains("running pending"), events)
                    XCTAssertFalse(app.staticTexts["watch.liveShortIssue"].exists)
                    XCTAssertEqual(app.webViews.count, 0)
                    capture(app, "Playing the next pass of the same Short")
                }
                exitShortFromEdge(app)
                return
            }
            let commentTap = ContinuousClock.now
            rail.tap()
            guard app.staticTexts["watch.commentsTitle"].waitForExistence(timeout: 3) else {
                capture(app, "Shelf missed tap")
                return XCTFail("The comment button did not open the panel")
            }
            let visible = first.waitForExistence(timeout: 12)
            print("Shelf tap \(index) visible thread \(visible) after \(commentTap.duration(to: .now))")
            capture(app, "Shelf \(index) first comments")
            if !visible {
                let limited = app.staticTexts["YouTube is limiting requests. Try again shortly."].exists
                print("Shelf tap \(index) failed to show a comment, service limited \(limited)")
            }
            XCTAssertTrue(visible)
            app.buttons["watch.closeComments"].tap()
            XCTAssertTrue(rail.waitForExistence(timeout: 3))
            let native = pause.waitForExistence(timeout: 8)
            let likes = app.buttons["watch.like.\(id)"].value as? String ?? ""
            print("Shelf tap \(index) native \(native) likes \(!likes.isEmpty) at \(tapped.duration(to: .now))")
            capture(app, "Shelf \(index) playing")
            if !native {
                let issue = app.staticTexts["watch.liveShortIssue"]
                if issue.exists { print("Shelf tap issue \(issue.label) \(issue.value as? String ?? "")") }
            }
            XCTAssertTrue(native)
            let sample = pause.value as? String ?? ""
            print("Shelf tap \(index) app events \(sample)")
            let position = app.descendants(matching: .any).matching(identifier: "watch.timeline").firstMatch
            let advanced = NSPredicate(format: "exists == true AND value MATCHES %@", ".*[2-9] of .*|.*[1-9][0-9] of .*")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: advanced, object: position)], timeout: 6), .completed)
            XCTAssertEqual(pause.label, "Pause")
            XCTAssertFalse(likes.isEmpty)
            XCTAssertFalse((rail.value as? String ?? "").isEmpty)
            XCTAssertEqual(app.webViews.count, 0)
            if index == 1 {
                // Include a Short that was never opened from Home. A return
                // to a cached clip alone cannot prove first-visit behavior.
                let unseen = "NhM-Y89s8yo"
                for (step, target) in ["zHRSYjrXkb4", unseen, "zHRSYjrXkb4", "_9Jn2j6tcO0"].enumerated() {
                    if step < 2 { feedDrag(app, from: 0.72, to: 0.18) }
                    else { feedDrag(app, from: 0.22, to: 0.78) }
                    let heart = app.buttons["watch.like.\(target)"]
                    XCTAssertTrue(heart.waitForExistence(timeout: 5))
                    XCTAssertTrue(waitFor(pause, label: "Pause", timeout: 6))
                    XCTAssertFalse((heart.value as? String ?? "").isEmpty)
                    XCTAssertFalse((rail.value as? String ?? "").isEmpty)
                    rail.tap()
                    XCTAssertTrue(first.waitForExistence(timeout: 4))
                    if target == unseen { capture(app, "First comments on a new Short after swiping") }
                    app.buttons["watch.closeComments"].tap()
                    XCTAssertTrue(rail.waitForExistence(timeout: 3))
                    XCTAssertTrue(waitFor(pause, label: "Pause", timeout: 4))
                    XCTAssertEqual(app.webViews.count, 0)
                    if target == unseen {
                        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: advanced, object: position)],
                                                     timeout: 6), .completed)
                    }
                }
                capture(app, "Return to AppleInsider after swipe")
            }
            exitShortFromEdge(app)
        }
    }

    func testAuthorizedShortSwipes() throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_SWIPE_LIVE"] == "1" else {
            throw XCTSkip("Run the separate swipe-live check.")
        }
        continueAfterFailure = false
        let app = open("watch", extras: ["-watch.short.mediaKeys", "YES"])
        let shorts = app.buttons["watch.navigation.shorts"]
        XCTAssertTrue(shorts.waitForExistence(timeout: 5))
        shorts.tap()
        let player = app.buttons["watch.playPause"]
        var titles = [String]()
        var readyOnLanding = 0
        // Reverse direction twice, the last time without a screenshot or
        // accessibility wait between gestures. No additional videos are used.
        for turn in [0, 1, 2, 3, 4, 6] {
            if turn == 3 || turn == 6 { app.swipeDown(velocity: .fast) }
            if turn != 0 && turn != 3 { app.swipeUp(velocity: .fast) }
            let playing = NSPredicate(format: "exists == true AND label == 'Pause' AND value BEGINSWITH %@", "Turn \(turn) ")
            guard XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: playing, object: player)], timeout: 30) == .completed
            else {
                capture(app, "Short not playing")
                let issue = app.staticTexts["watch.liveShortIssue"]
                let reason = issue.exists ? issue.label + " " + (issue.value as? String ?? "") :
                    (player.exists ? player.value as? String ?? "" : "Missing player")
                return XCTFail("No native playback after swipe \(turn). \(reason)")
            }
            let sample = player.value as? String ?? ""
            print("Guest swipe \(sample)")
            if sample.contains("picture true, counts true") { readyOnLanding += 1 }
            let like = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.like.'")).firstMatch
            XCTAssertFalse((like.value as? String ?? "").isEmpty)
            XCTAssertFalse((app.buttons["watch.shortComments"].value as? String ?? "").isEmpty)
            titles.append(like.identifier)
            capture(app, "Guest Short \(turn)")
        }
        XCTAssertEqual(Set(titles.prefix(3)).count, 3)
        XCTAssertEqual(titles[1], titles[3])
        XCTAssertEqual(titles[2], titles[4])
        XCTAssertEqual(titles[2], titles[5])
        XCTAssertGreaterThan(readyOnLanding, 0, "No landing had both a decoded picture and counts.")
        for (direction, index) in [("previous", 1), ("next", 2)] {
            let control = app.buttons["trial.\(direction)"]
            XCTAssertTrue(control.waitForExistence(timeout: 6))
            control.tap()
            let expected = app.buttons[titles[index]]
            XCTAssertTrue(expected.waitForExistence(timeout: 8))
            XCTAssertTrue(waitFor(player, label: "Pause", timeout: 8))
            XCTAssertTrue(expected.isHittable)
            let status = control.value as? String ?? "Unknown"
            XCTAssertEqual(status, "Active", "System media commands need an active Now Playing session")
            print("Guest media key \(direction) reached Short \(index), session \(status)")
        }
    }

    func testShortCountsAreVisibleBeforePlaybackOrDiscussionReturns() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-loading"])
        XCTAssertTrue(app.buttons["watch.video.YE7VzlLtp-4"].waitForExistence(timeout: 6))
        app.buttons["watch.navigation.shorts"].tap()
        for (index, id) in ["sampleShort", "shortClip01"].enumerated() {
            if index == 1 { feedDrag(app, from: 0.76, to: 0.12) }
            let like = app.buttons["watch.like.\(id)"]
            XCTAssertTrue(like.waitForExistence(timeout: 4))
            XCTAssertEqual(like.value as? String, String(731 + index))
            XCTAssertEqual(app.buttons["watch.shortComments"].value as? String, String(49 + index))
            XCTAssertFalse(app.buttons["watch.playPause"].exists)
        }
        capture(app, "Short counts before playback")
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

    func testPinchZoomStaysInsideTheMovieAndResetsWithoutPausing() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 4))
        let original = surface.frame
        let label = app.staticTexts["watch.zoom"]
        surface.pinch(withScale: 1.8, velocity: 2)
        XCTAssertTrue(label.exists)
        XCTAssertTrue(label.label.hasSuffix("×") && !label.label.contains("Original"))
        XCTAssertEqual(label.frame.midX, original.midX, accuracy: 3)
        XCTAssertLessThan(label.frame.midY, original.minY + 60)
        capture(app, "Zoom feedback")
        XCTAssertTrue(label.waitForNonExistence(timeout: 3))
        XCTAssertEqual(surface.frame, original)
        XCTAssertTrue((surface.value as? String)?.contains("zoom") == true)
        surface.pinch(withScale: 0.3, velocity: -2)
        capture(app, "Original feedback")
        XCTAssertTrue(label.exists, "Current state \(String(describing:surface.value))")
        XCTAssertEqual(label.label, "Original · 1×")
        XCTAssertTrue(label.waitForNonExistence(timeout: 3))
        XCTAssertEqual(surface.frame, original)
        XCTAssertEqual(surface.label, "Video playing")
        let position = app.descendants(matching: .any)["watch.timeline"].value as? String
        XCTAssertTrue(position?.hasPrefix("0:") == true, "Pinch changed time to \(String(describing: position))")
        XCTAssertFalse(app.buttons["watch.miniClose"].exists)
    }

    func testPinchZoomInFullScreenKeepsFeedbackClearOfPlayerButtons() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        app.buttons["watch.playPause"].tap()
        changeMovieSize(app, expand: true)
        let surface = app.descendants(matching: .any)["watch.videoSurface"]
        let label = app.staticTexts["watch.zoom"]
        surface.pinch(withScale: 1.6, velocity: 2)
        XCTAssertTrue(label.exists)
        XCTAssertEqual(label.frame.midX, surface.frame.midX, accuracy: 4)
        XCTAssertFalse(app.buttons["watch.autoplayQueue"].exists)
        capture(app, "Full screen zoom")
        XCTAssertTrue(label.waitForNonExistence(timeout: 3))
        surface.pinch(withScale: 0.4, velocity: -2)
        XCTAssertEqual(label.label, "Original · 1×")
        XCTAssertTrue(label.waitForNonExistence(timeout: 3))
        XCTAssertEqual(surface.label, "Video paused")
        XCTAssertFalse(app.buttons["watch.description"].exists, "Finishing a pinch must not exit full screen")
        changeMovieSize(app, expand: false)
        XCTAssertEqual(app.buttons["watch.playPause"].label, "Play")
    }

    func testTwoFingerTapIsOffByDefault() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let play = app.buttons["watch.playPause"]
        play.tap()
        app.descendants(matching: .any)["watch.videoSurface"].twoFingerTap()
        revealMovieControls(app)
        XCTAssertEqual(play.label, "Play")
    }

    func testMovieSwipesEnterLandscapeAndExitToNormalPage() {
        continueAfterFailure = false
        let app = open("watch")
        startMovie(app)
        let play = app.buttons["watch.playPause"]
        play.tap()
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
        XCTAssertEqual(app.buttons["watch.elapsed"].label, "0:10")
        dismissMovie(app)
    }

    func testMoreVideosCanHideIndependently() {
        continueAfterFailure = false
        let app = open("watch")
        openWatchSettings(app)
        app.buttons["watch.playerSettings"].tap()
        let link = app.buttons["watch.gestures"]
        revealSetting(link, in: app)
        link.tap()
        let toggle = app.switches["watch.fullScreenMoreVideos"]
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        capture(app, "Hide More videos only")
        goBack(app)
        goBack(app)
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
        app.buttons["watch.playerSettings"].tap()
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
        goBack(app)
        goBack(app)
        app.buttons["Done"].tap()
        app.buttons["watch.navigation.home"].tap()
    }

    func testMovieOnlyPlaybackButtonsAndTwoFingerTap() {
        continueAfterFailure = false
        let app = open("watch")
        configurePlayer(app, minimal: true)
        startMovie(app)
        let play = app.buttons["watch.playPause"]
        app.descendants(matching: .any)["watch.videoSurface"].twoFingerTap()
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
        app.descendants(matching: .any)["watch.videoSurface"].twoFingerTap()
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
    func testPortraitShortDescriptionRestoresPictureOnTapAndDrag() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = open("watch")
        app.buttons["watch.navigation.shorts"].tap()
        let picture = app.descendants(matching: .any)["watch.shortPicture"]
        let title = app.staticTexts["watch.shortDescriptionTitle"]
        let close = app.buttons["watch.dismissDescription"]
        let options = app.buttons["watch.shortOptions"]
        XCTAssertTrue(picture.waitForExistence(timeout: 5))
        let full = picture.frame
        for tap in [true, false] {
            app.buttons["watch.description"].tap()
            XCTAssertTrue(title.waitForExistence(timeout: 4))
            XCTAssertTrue(close.waitForExistence(timeout: 3))
            XCTAssertEqual(close.frame.height, full.height * 0.36, accuracy: 2)
            XCTAssertGreaterThanOrEqual(title.frame.minY, close.frame.maxY - 1)
            XCTAssertEqual(close.frame.minY, full.minY, accuracy: 2)
            if tap {
                capture(app, "Portrait Short with description")
                // Exercise a real hit in the video area rather than the X,
                // which also closes this panel.
                close.coordinate(withNormalizedOffset: .init(dx: 0.55, dy: 0.35)).tap()
            } else {
                let point = title.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
                point.press(forDuration: 0.05, thenDragTo: point.withOffset(.init(dx: 0, dy: 158)))
            }
            XCTAssertTrue(title.waitForNonExistence(timeout: 2))
            XCTAssertTrue(options.waitForExistence(timeout: 2))
            XCTAssertEqual(picture.frame.height, full.height, accuracy: 2)
            XCTAssertEqual(picture.frame.midY, full.midY, accuracy: 2)
            XCTAssertTrue(app.descendants(matching: .any)["watch.short.sampleShort"].exists)
        }
    }

    func testShortDownloadCanMoveToSideAndCancel() {
        continueAfterFailure = false
        let app = open("watch", extras: ["--ui-watch-transfer"])
        app.buttons["watch.navigation.shorts"].tap()
        let options = app.buttons["watch.shortOptions"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        XCTAssertTrue(app.buttons["watch.downloadMenu"].waitForExistence(timeout: 4))
        app.buttons["watch.shortCustomize"].tap()
        let download = app.switches["watch.shortControl.download"]
        XCTAssertTrue(download.waitForExistence(timeout: 4))
        XCTAssertEqual(download.value as? String, "0")
        download.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
        goBack(app)
        XCTAssertTrue(app.buttons["watch.shortDescription"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["watch.downloadMenu"].exists)
        app.buttons["watch.shortDescription"].tap()
        XCTAssertTrue(app.staticTexts["watch.shortDescriptionTitle"].waitForExistence(timeout: 4))
        app.buttons["watch.closeDescription"].tap()
        XCTAssertTrue(options.waitForExistence(timeout: 4))
        let shortcut = app.buttons["watch.downloadVideo"].firstMatch
        XCTAssertTrue(shortcut.waitForExistence(timeout: 4))
        shortcut.tap()
        XCTAssertTrue(waitFor(shortcut, label: "Cancel download"))
        capture(app, "Short download")
        shortcut.tap()
        XCTAssertTrue(waitFor(shortcut, label: "Download video"))
    }

    func testAirPodsSettingIsOptInAndSearchable() {
        continueAfterFailure = false
        let app = open("watch")
        openWatchSettings(app)
        let field = app.textFields["watch.findSetting"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.tap()
        field.typeText("airpods\n")
        let match = app.buttons["watch.match.Shorts controls.AirPods and media controls"]
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        match.tap()
        let toggle = app.switches["watch.shortControl.mediaKeys"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        for _ in 0..<3 where !toggle.isHittable { app.swipeUp() }
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        capture(app, "AirPods in Shorts controls")
        toggle.coordinate(withNormalizedOffset: .init(dx: 0.91, dy: 0.5)).tap()
    }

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
        surface.coordinate(withNormalizedOffset: .init(dx: 0.32, dy: 0.76)).press(forDuration: 0.56)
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
        XCTAssertFalse(scroll.exists)
        for removed in ["watch.close", "watch.playerQueue", "Save in Illucet", "Dislike on YouTube",
                        "Play next", "Add to queue", "Add to playlist"] {
            XCTAssertFalse(app.buttons[removed].exists, removed)
        }
        capture(app, "Short options")
        XCTAssertEqual(app.buttons["watch.rate"].value as? String, "1×")
        app.buttons["watch.shortCustomize"].tap()
        let hidden = app.switches["watch.shortControl.comments"]
        XCTAssertTrue(hidden.waitForExistence(timeout: 4))
        hidden.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        capture(app, "Customize Shorts buttons")
        goBack(app)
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
        let home = app.buttons["watch.navigation.home"]
        home.tap()
        XCTAssertTrue(home.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertFalse(options.exists)
        openWatchSettings(app)
        let layout = app.buttons["watch.shortControls"]
        revealSetting(layout, in: app)
        layout.tap()
        XCTAssertEqual(hidden.value as? String, "0")
        let captionsDefault = app.switches["watch.shortCaptionsDefault"]
        revealSetting(captionsDefault, in: app)
        XCTAssertEqual(captionsDefault.value as? String, "0")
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
            app.buttons["watch.playerSettings"].tap()
            let link = app.buttons["watch.playback"]
            revealSetting(link, in: app)
            link.tap()
            XCTAssertTrue(app.switches["watch.speedLock"].waitForExistence(timeout: 4))
        }
        func home() {
            goBack(app)
            goBack(app)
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
        let options = app.buttons["watch.shortDescription"]
        let grabber = options.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0))
            .withOffset(.init(dx: 0, dy: -10))
        grabber.press(forDuration: 0.06, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.98)),
                      withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.buttons["watch.shortDescription"].waitForNonExistence(timeout: 4))
        app.buttons["watch.navigation.home"].tap()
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
