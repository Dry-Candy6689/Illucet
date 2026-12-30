import Foundation
import Testing
import YouTubeKit
@testable import Illucet

@MainActor @Suite("YouTube playback history") struct YouTubeHistoryTests {
    private let sample = "ABCDE123456"

    @Test func openingSeekingAndEarlySwipeAreNotPlays() {
        var clock = YouTubeViewingClock()
        #expect(clock.stop() == nil)
        for point in 0..<5 {
            #expect(clock.sample(position:Double(point), speed:1, at:Double(point)) == nil)
        }
        #expect(clock.stop() == nil)
        #expect(clock.sample(position:10, speed:1, at:6) == nil)
        #expect(clock.sample(position:410, speed:1, at:7) == nil)
        #expect(clock.sample(position:410, speed:1, at:9) == nil)
        #expect(clock.sample(position:420, speed:1, at:40) == nil)
        #expect(clock.stop() == nil)
        #expect(YouTubeWatchedPortion(start:.nan, end: .infinity) == nil)
        #expect(YouTubeWatchedPortion(start:5,end:1) == nil)
    }

    @Test func onlyPlayedIntervalsAreSubmitted() {
        var clock = YouTubeViewingClock()
        var portions = [YouTubeWatchedPortion]()
        for point in 0...36 {
            if let range = clock.sample(position: 42 + Double(point), speed:1, at:Double(point)) { portions.append(range) }
        }
        #expect(portions.map(\.start) == [42,47])
        #expect(portions.map(\.end) == [47,77])
        // Seeking forward doesn't count the gap. Restarting skips nothing.
        let onJump = clock.sample(position: 211, speed:1, at:37)
        #expect(onJump == YouTubeWatchedPortion(start:77,end:78,finished:true))
        #expect(clock.sample(position:212, speed:1, at:38) == nil)
        #expect(clock.stop() == YouTubeWatchedPortion(start:211,end:212,finished:true))
        #expect(clock.stop() == nil)
    }

    @Test func fasterPlaybackStillNeedsRealTime() {
        var clock = YouTubeViewingClock()
        for point in 0...9 {
            #expect(clock.sample(position:Double(point), speed:2, at:Double(point)/2) == nil)
        }
        let tracked = clock.sample(position:10, speed:2, at:5)
        #expect(tracked == YouTubeWatchedPortion(start:0,end:10))
    }

    private func page(id: String = "ABCDE123456", state: String = "OK",
                      playback: String = "https://s.youtube.com/api/stats/playback?docid=ABCDE123456",
                      time: String = "https://www.youtube.com/api/stats/watchtime?docid=ABCDE123456") -> JSON {
        JSON(["playabilityStatus":["status":state],
              "videoDetails":["lengthSeconds":"500","videoId":id],
              "playbackTracking":["videostatsPlaybackUrl":["baseUrl":playback],
                                  "videostatsWatchtimeUrl":["baseUrl":time]]] as [String:Any])
    }

    @Test func refusesWrongMediaAndDestinations() {
        for root in [page(id:"ABCDE123457"),page(state:"LOGIN_REQUIRED"),
                     page(time:"https://www.youtube.com.example/api/stats/watchtime?x=y"),
                     page(time:"https://www.youtube.com/api/stats/watchtime?docid=ABCDE123457"),
                     page(time:"https://www.youtube.com/api/stats/watchtime?docid=ABCDE123456&docid=ABCDE123457"),
                     page(time:"https://www.youtube.com/api/stats/playback?x=y"),
                     page(time:"http://s.youtube.com/api/stats/watchtime?x=y"),
                     page(time:"https://www.youtube.com:777/api/stats/watchtime?x=y")] {
            #expect(throws: YouTubeWatchTime.Failure.self) {
                try YouTubeWatchTime(response:root,video:sample,version:"1",length:500)
            }
        }
        #expect(throws: YouTubeWatchTime.Failure.self) {
            try YouTubeWatchTime(response:page(),video:sample,version:"1",length:20)
        }
    }

    @Test func observationsKeepOneSessionAndNeverFabricateTheEnd() throws {
        let request = "https://s.youtube.com/api/stats/playback?docid=\(sample)&st=0&et=500&final=1"
        let timing = try YouTubeWatchTime(response:page(playback: request), video:sample, version:"1", length:500)
        let portion = try #require(YouTubeWatchedPortion(start:264.5,end:270.25,finished:true))
        let start = try timing.request(portion,first:true)
        let progress = try timing.request(portion,first:false)
        func item(_ request: URLRequest, _ name: String) -> String? {
            URLComponents(url:request.url!,resolvingAgainstBaseURL:false)?.queryItems?.first { $0.name == name }?.value
        }
        #expect(start.url?.host == "www.youtube.com" && start.url?.path == "/api/stats/playback")
        #expect(item(start,"cpn")?.count == 16)
        #expect(item(start,"st") == nil && item(start,"et") == nil && item(start,"final") == nil)
        #expect(item(start,"cmt") == "264.500")
        #expect(item(start,"cpn") == item(progress,"cpn"))
        #expect(item(progress,"st") == "264.500")
        #expect(item(progress,"et") == "270.250")
        #expect(item(progress,"cmt") == "270.250")
        #expect(item(progress,"final") == "1")
        #expect(!String(reflecting:timing).contains("docid"))
    }
}
