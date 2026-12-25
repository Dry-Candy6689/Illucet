import Network
import Synchronization
import XCTest

#if targetEnvironment(simulator)
/// The receiver runs in the UI test process and does not read the upload until
/// the app is behind the Home Screen. No account or real user file is involved.
private final class DelayedUploadReceiver: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "Illucet.test.background.receiver")
    private let connection = Mutex<NWConnection?>(nil)
    private let completed = Mutex(0)
    var connected: Bool { connection.withLock { $0 != nil } }
    var bytes: Int { completed.withLock { $0 } }

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: params)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let listener = self?.listener else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port!.rawValue)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] client in
                guard let self else { client.cancel(); return }
                client.start(queue: self.queue)
                self.connection.withLock { $0 = client }
            }
            listener.start(queue: queue)
        }
    }

    func allowBody() {
        if let client = connection.withLock({ $0 }) { read(client, header: Data(), expected: nil, received: 0) }
    }

    private func read(_ client: NWConnection, header: Data, expected: Int?, received: Int) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 128_000) { [weak self] data, _, done, error in
            guard let self, let data, error == nil else { client.cancel(); return }
            var length = expected
            var count = received + data.count
            if length == nil {
                let initial = header + data
                guard let split = initial.range(of: Data("\r\n\r\n".utf8)) else {
                    guard initial.count < 16384, !done else { client.cancel(); return }
                    return self.read(client, header: initial, expected: nil, received: 0)
                }
                let headers = String(decoding: initial[..<split.lowerBound], as: UTF8.self).lowercased()
                let field = headers.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }
                guard headers.hasPrefix("put /fixture "), !headers.contains("authorization:"),
                      let field, let bytes = Int(field.dropFirst(15).trimmingCharacters(in: .whitespaces)),
                      (16_777_216...25_000_000).contains(bytes) else { client.cancel(); return }
                length = bytes
                count = initial.count - split.upperBound
                if headers.contains("expect: 100-continue") {
                    client.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                }
            }
            if count == length {
                let body = #"{"id":"YE7VzlLtp-4","snippet":{"channelId":"UC0123456789012345678901"},"status":{"privacyStatus":"unlisted","uploadStatus":"processed"}}"#
                let response = "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
                let accepted = count
                client.send(content: Data(response.utf8), completion: .contentProcessed { error in
                    if error == nil { self.completed.withLock { $0 = accepted } }
                    client.cancel()
                })
            } else if done { client.cancel() }
            else { self.read(client, header: Data(), expected: length, received: count) }
        }
    }

    func stop() {
        connection.withLock { $0?.cancel(); $0 = nil }
        listener.cancel()
    }
}

@MainActor
final class BackgroundUploadUITests: XCTestCase {
    func testOffscreenUploadDeliversCompletionAndTapsThroughToLink() async throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_PICKER_FIXTURE"] == "1" else {
            throw XCTSkip("Requires the isolated simulator and test notification permission.")
        }
        continueAfterFailure = false
        let server = try DelayedUploadReceiver()
        defer { server.stop() }
        let port = try await server.start()
        checkTransfer(server: server, port: port)
    }

    private func checkTransfer(server: DelayedUploadReceiver, port: UInt16) {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-empty-state", "--ui-polish-reset", "--ui-tab=upload"]
        app.launchEnvironment["ILLUCET_LOOPBACK_UPLOAD"] = String(port)
        app.launch()
        let send = app.buttons["fixture.backgroundUpload"]
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        send.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let request = springboard.alerts.containing(NSPredicate(format: "label CONTAINS[c] 'Notifications' OR label CONTAINS[c] 'Illucet'")).firstMatch
        if request.waitForExistence(timeout: 3) { request.buttons["Allow"].tap() }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in server.connected }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
        selectWorkspaceTab("Settings", in: app)
        XCUIDevice.shared.press(.home)
        let away = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [away], timeout: 5), .completed)
        XCTAssertEqual(server.bytes, 0)
        server.allowBody()
        let uploaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in server.bytes >= 16_777_216 }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [uploaded], timeout: 25), .completed)
        print("Loopback received \(server.bytes) bytes after Home.")
        XCTAssertNotEqual(app.state, .runningForeground)
        let alert = springboard.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS[c] 'Upload complete' OR label CONTAINS[c] 'Open Illucet to copy'")).firstMatch
        let appeared = alert.waitForExistence(timeout: 18)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Offscreen transfer to local receiver"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(appeared)
        alert.tap()
        XCTAssertTrue(app.navigationBars["Upload"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["https://youtu.be/YE7VzlLtp-4"].waitForExistence(timeout: 5))
    }
}
#endif
