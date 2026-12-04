// impl: PLAY-CLOCK-001…003 — CLT runner for the exact same unit tests.
// The production StreamClockLead.swift is compiled intact; only XCTest is shimmed.
import Foundation

// impl: PLAY-CLOCK-001 — lightweight assertion adapter, called by StreamClockLeadTests.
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
let tests = StreamClockLeadTests()
tests.testPLAY_CLOCK_001TransportStreamLead()
tests.testPLAY_CLOCK_002ProgramStreamLead()
tests.testPLAY_CLOCK_003TimeMovesOntoThePicturesClock()
print("PLAY-CLOCK-001…003: \(assertions) assertions, \(failures) failures")
exit(failures == 0 ? 0 : 1)
