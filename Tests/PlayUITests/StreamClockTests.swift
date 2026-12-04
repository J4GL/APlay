// impl: PLAY-CLOCK-004 — on an MPEG-TS, the elapsed label and the picture agree.
//
// The colour-bars fixture gives every second one flat colour, so a paused
// picture says which second it is. The moment `play.hud.elapsedTime` first
// reads 0:03 the picture must already be second 3's. Before the fix it was
// still second 2's: libvlc's TS time ran 767 ms ahead of the picture, so the
// label turned while the picture was 2.23-2.53 s in.

import AppKit
import PlayA11y
import XCTest

final class StreamClockTests: XCTestCase {
    private var app: XCUIApplication!
    private var session: SessionLog!

    /// PLAY-CLOCK-004 — "within 12 % per channel".
    private let tolerance = 0.12 * 255

    override func tearDown() {
        app?.terminate()
        super.tearDown()
    }

    private func launch(with fixture: URL) {
        continueAfterFailure = false
        executionTimeAllowance = 60
        let launchedAt = Date()
        app = XCUIApplication()
        app.launchArguments = [fixture.path, "-audio.volume", "60", "-audio.muted", "YES"]
        app.launch()
        session = try? SessionLog.newest(after: launchedAt)
        XCTAssertNotNil(session)
    }

    private func element(_ id: A11yID) -> XCUIElement {
        app.descendants(matching: .any)[id.rawValue]
    }

    /// Polls the elapsed label as fast as accessibility answers, bounded.
    private func waitForElapsed(_ text: String, timeout: TimeInterval = 12) -> Bool {
        let elapsed = element(.hudElapsedTime)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if elapsed.value as? String == text { return true }
            usleep(20_000)
        }
        return false
    }

    /// impl: PLAY-CLOCK-004
    func testPLAY_CLOCK_004ElapsedTimeMatchesThePictureOnTransportStream() throws {
        // References: the MP4's own picture half-way through seconds 2 and 3.
        launch(with: try FixtureBuilder.colorBars10s())
        session.waitForEntry("playback.state.changed",
                             where: { $0["to"] as? String == "playing" }, timeout: 10)
        var references: [Int: PictureColour] = [:]
        for second in [2, 3] {
            XCTAssertTrue(waitForElapsed(String(format: "0:%02d", second)),
                          "the MP4 never reached \(second) s")
            usleep(400_000)
            references[second] = backgroundColour(of: element(.windowVideoView))
        }
        app.terminate()

        let ts = FixtureBuilder.generatedDirectory.appendingPathComponent("colorbars-10s.ts")
        guard FileManager.default.fileExists(atPath: ts.path) else {
            XCTFail("colorbars-10s.ts is missing — run scripts/make_container_fixtures.sh first")
            return
        }
        launch(with: ts)
        let lead = session.waitForEntry("engine.clock.lead",
                                        where: { $0["container"] as? String == "mpegts" }, timeout: 5)
        let leadMs = lead?.payload["leadMs"] as? Int ?? 0
        XCTAssertTrue((760...775).contains(leadMs), "leadMs \(leadMs), expected 767")
        XCTAssertEqual(lead?.payload["correctsLength"] as? Bool, true, "a TS length is corrected")

        XCTAssertTrue(waitForElapsed("0:03"), "the TS never reached 0:03")
        app.typeKey(" ", modifierFlags: [])
        let paused = session.waitForEntry("playback.state.changed",
                                          where: { $0["to"] as? String == "paused" }, timeout: 5)
        let positionMs = paused?.payload["positionMs"] as? Int ?? -1
        XCTAssertTrue((3_000...3_700).contains(positionMs), "paused at \(positionMs) ms")

        let picture = backgroundColour(of: element(.windowVideoView))
        guard let three = references[3], let two = references[2] else { return }
        XCTAssertLessThanOrEqual(channelDistance(picture, three), tolerance,
                                 "the paused picture is second 3's")
        XCTAssertLessThan(channelDistance(picture, three), channelDistance(picture, two),
                          "the paused picture is closer to second 3 than to second 2")
    }
}
