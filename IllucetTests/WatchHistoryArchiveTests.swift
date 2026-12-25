import Foundation
import Testing
@testable import Illucet

struct WatchHistoryArchiveTests {
    private let one = "YE7VzlLtp-4"
    private let owner = "UC0123456789012345678901"
    private let day = 86_400.0

    @MainActor @Test func fullArchiveRoundTripIncludesEarlierPagesAndOnlyTheChosenProfile() async throws {
        let name = "WatchBackup." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let directory = URL.temporaryDirectory.appending(path: name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        let old = Date.now.addingTimeInterval(-day * 800)
        var records = (0..<450).map { i in
            let film = WatchVideo(id: String(format: "sample%05d", i), title: "Film \(i)", duration: 600)
            return WatchRecord(video: film, seconds: 42, watchedAt: old.addingTimeInterval(Double(i)))
        }
        let movie = WatchVideo(id: one, title: "A long film", creator: "Coast", duration: 1732, views: 9921123,
                               handle: "@coast", channelID: owner, topic: "Nature", avatarID: "privatePicture",
                               channelPicture: URL(string: "https://yt3.ggpht.com/privatePicture=s88"))
        records.append(WatchRecord(video: movie, seconds: 88, watchedAt: old.addingTimeInterval(-10)))
        defaults.set(try JSONEncoder().encode(records), forKey: "watch.history")
        let library = WatchLibrary(preferences: defaults, fixture: false, historyDirectory: directory)
        let short = WatchVideo(id: "olderclip01", title: "City", duration: 30, isShort: true, genre: .music)
        library.remember(short, seconds: 30)
        library.remember(short, seconds: 9)
        library.enqueue(movie)
        library.selectProfile(channel: owner)
        library.remember(.init(id: "accountclip", title: "Personal recording", duration: 110), seconds: 17)
        let channelKey = library.profile
        library.selectProfile(channel: nil)
        #expect(library.history.count == WatchHistoryStore.pageSize)
        let data = try await library.exportHistory()
        let json = String(decoding: data, as: UTF8.self)
        for excluded in ["privatePicture", "https:", "accountclip", "Personal recording", "9921123", channelKey,
                         "accountMetadata", "channelPicture", "avatarID", "profile", "queue"] {
            #expect(!json.contains(excluded))
        }
        let url = directory.appending(path: "History.json")
        try data.write(to: url)
        let archive = try await WatchHistoryArchive.read(from: url)
        #expect(archive.entries.count == 452)
        #expect(archive.entries.last?.videoID == one)
        #expect(archive.entries.last?.seconds == 88)
        #expect(archive.entries.first?.genre == .music && archive.entries.first?.short == true)
        #expect(archive.entries.first?.completed == true && archive.entries.first?.seconds == 9)
        let guest = library.profile
        library.clearHistory()
        library.selectProfile(channel: owner)
        #expect(throws: WatchHistoryArchive.Failure.self) { try library.importHistory(archive, into: guest) }
        #expect(library.watchedIDs == ["accountclip"])
        library.selectProfile(channel: nil)
        #expect(try library.importHistory(archive, into: guest) == 452)
        #expect(try library.importHistory(archive, into: guest) == 0)
        #expect(library.watchedIDs.count == 452)
        #expect(library.finishedIDs == [short.id])
        #expect(library.record(one)?.resumeAt == 88)
        #expect(library.record(one)?.video.handle == "@coast")
        #expect(library.record(one)?.video.topic == "Nature")
        #expect(library.record(short.id)?.resumeAt == 9)
        #expect(library.queue.count == 1)
        let restored = WatchLibrary(preferences: defaults, fixture: false, historyDirectory: directory)
        #expect(restored.record(one)?.resumeAt == 88 && restored.finishedIDs.contains(short.id))
        restored.selectProfile(channel: owner)
        #expect(restored.watchedIDs == ["accountclip"])
    }

    @MainActor @Test func newerPositionWinsRegardlessOfPlaybackDirectionAndCompletionSurvives() async throws {
        let store = try WatchHistoryStore()
        let profile = WatchHistoryStore.guest
        let movie = WatchVideo(id: one, title: "Film", duration: 596)
        let now = Date.now
        func entry(_ seconds: Double, age: Double) -> WatchHistoryArchive.Entry {
            .init(.init(video: movie, seconds: seconds, watchedAt: now.addingTimeInterval(-age)), completed: false)
        }
        try store.write(entry(88, age: 30).record, profile: profile)
        #expect(try store.merge(.init(entries: [entry(596, age: 60)]), profile: profile) == 1)
        #expect(try store.record(one, profile: profile)?.resumeAt == 88)
        #expect(try store.index(profile: profile).finished.contains(one))
        #expect(try store.merge(.init(entries: [entry(24, age: 10)]), profile: profile) == 1)
        #expect(try store.record(one, profile: profile)?.resumeAt == 24)
        #expect(try store.merge(.init(entries: [entry(110, age: 20)]), profile: profile) == 0)
        #expect(try store.record(one, profile: profile)?.resumeAt == 24)
        let exported = try await store.export(profile: profile)
        #expect(try WatchHistoryArchive.decode(exported).entries.first?.completed == true)
    }

    @MainActor @Test func malformedOrUnrelatedHistoryIsRejectedBeforeMerging() throws {
        let store = try WatchHistoryStore()
        let profile = WatchHistoryStore.guest
        let good = WatchHistoryArchive.Entry(.init(video: .init(id: one, title: "Movie", duration: 150),
                                                   seconds: 88, watchedAt: .now), completed: false)
        let existing = WatchRecord(video: .init(id: "sampleFilm1", title: "Keep", duration: 200), seconds: 60, watchedAt: .now)
        try store.write(existing, profile: profile)
        let bytes = try WatchHistoryArchive(entries: [good]).encoded()
        let json = String(decoding: bytes, as: UTF8.self)
        let corrupt = [
            json.replacingOccurrences(of: one, with: "bad?id"),
            json.replacingOccurrences(of: "Movie", with: "https://example.com/media?sig=secret"),
            json.replacingOccurrences(of: "Movie", with: "Authorization: Bearer private"),
            json.replacingOccurrences(of: "Movie", with: "  "),
            json.replacingOccurrences(of: "Illucet.WatchHistory", with: "OtherApp"),
            json.replacingOccurrences(of: #""version":1"#, with: #""version":2"#),
            json.replacingOccurrences(of: #""seconds":88"#, with: #""seconds":-1"#),
            json.replacingOccurrences(of: #""seconds":88"#, with: #""seconds":180"#),
            #"{"settings":{},"presets":[]}"#, "[]", "{}"
        ]
        for text in corrupt {
            #expect(throws: WatchHistoryArchive.Failure.self) { try WatchHistoryArchive.decode(Data(text.utf8)) }
        }
        #expect(throws: WatchHistoryArchive.Failure.self) { try store.merge(.init(entries: [good, good]), profile: profile) }
        #expect(throws: WatchHistoryArchive.Failure.self) { try store.merge(.init(entries: []), profile: profile) }
        let future = WatchHistoryArchive.Entry(.init(video: existing.video, seconds: 35,
                                                     watchedAt: .now.addingTimeInterval(day * 10)), completed: false)
        #expect(throws: WatchHistoryArchive.Failure.self) { try store.merge(.init(entries: [good, future]), profile: profile) }
        #expect(try store.index(profile: profile).watched == [existing.id])
        #expect(try store.record(existing.id, profile: profile)?.seconds == 60)
    }
}
