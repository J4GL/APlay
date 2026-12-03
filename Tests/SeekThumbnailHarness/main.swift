// impl: PLAY-THUMB-001…005 — CLT runner for the exact same unit tests.
// The production ThumbnailPlan.swift is compiled intact; only XCTest is shimmed.
import Foundation

// impl: PLAY-THUMB-001 — lightweight assertion adapter, called by ThumbnailPlanTests.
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
let tests = ThumbnailPlanTests()
tests.testPLAY_THUMB_001HoveredTimeMapsToBucket()
tests.testPLAY_THUMB_002SizeAndPlacement()
tests.testPLAY_THUMB_003LeastRecentlyUsedEviction()
tests.testPLAY_THUMB_004LatestWinsAndTimeout()
tests.testPLAY_THUMB_005ShownOnlyWhenMeaningful()
print("PLAY-THUMB-001…005: \(assertions) assertions, \(failures) failures")
exit(failures == 0 ? 0 : 1)
