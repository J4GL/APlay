// impl: PREF-FILTER-001 — CLT runner for the exact same parameterized unit test.
// Only the unused libvlc/log/XCTest dependencies are substituted; matcher sources are compiled intact.
import Foundation

// impl: PREF-FILTER-001 — the catalog's unrelated live-engine dependencies.
final class MediaPlayer {
    struct RawTrack {
        let id: Int32
        let listName: String
        let title: String?
        let language: String?
        let channels: Int
    }
    func subtitleTracks() -> [RawTrack] { [] }
    func audioTracks() -> [RawTrack] { [] }
}
enum FilterHarnessEvent { case tracksSubtitleListChanged, tracksAudioListChanged }
enum FilterHarnessLevel { case info }
func log(_ event: FilterHarnessEvent, _ level: FilterHarnessLevel, _ payload: [String: Any]) {}

// impl: PREF-FILTER-001 — lightweight assertion adapter, called by TrackNameFilterTests.
class XCTestCase { var executionTimeAllowance: TimeInterval = 10 }
nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var assertions = 0
func XCTAssertEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    assertions += 1
    if actual != expected {
        failures += 1
        print("FAIL: \(message): got \(actual), expected \(expected)")
    } else {
        print("PASS: \(message)")
    }
}
TrackNameFilterTests().testPREF_FILTER_001AnyTermMatchesWithinWinningLanguage()
TrackNameFilterTests().testPREF_FILTER_003BestMatchWinsForcedLastMinusExcludes()
print("PREF-FILTER-001/003: \(assertions) assertions, \(failures) failures")
exit(failures == 0 ? 0 : 1)
