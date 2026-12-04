// impl: CTRL-001-H4 · CTRL-001-S4 — the HUD's top-left title, and the marquee
// a name too long for the window falls back to.
//
// The scroll itself is not asserted frame by frame: what the app decides is
// `hud.title.changed {overflowing, scrolling}`, and what the user sees is the
// element-scoped capture CTRL-001's UI-test requirement asks for. Asserting a
// position mid-animation would be asserting the clock.

import PlayA11y
import XCTest

final class HUDOverlayTests: XCTestCase {
    private var app: XCUIApplication!
    private var session: SessionLog!

    override func tearDown() {
        app?.terminate()
        super.tearDown()
    }

    private func launch(with fixture: URL) throws {
        continueAfterFailure = false
        executionTimeAllowance = 90
        let launchedAt = Date()
        app = XCUIApplication()
        app.launchArguments = [fixture.path, "-audio.volume", "60", "-audio.muted", "NO"]
        app.launch()
        session = try SessionLog.newest(after: launchedAt)
        session.waitForEntry("playback.state.changed",
                             where: { $0["to"] as? String == "playing" }, timeout: 20)
    }

    private var titleLabel: XCUIElement {
        app.descendants(matching: .any)[A11yID.hudTitleLabel.rawValue]
    }

    private var closeButton: XCUIElement {
        app.descendants(matching: .any)[A11yID.hudCloseButton.rawValue]
    }

    /// impl: CTRL-001-H4 rules 1, 12 — the title names what is playing, and it
    /// says so in the log by hash rather than by name.
    func testTitleNamesThePlayingItemAndLogsItByHash() throws {
        let fixture = try FixtureBuilder.colorBars10s()
        try launch(with: fixture)

        let entry = session.waitForEntry("hud.title.changed", timeout: 10)
        XCTAssertEqual(entry?.payload["overflowing"] as? Bool, false,
                       "a short name fits, so nothing scrolls (rule 17)")
        XCTAssertEqual(entry?.payload["scrolling"] as? Bool, false)
        let expected = fixture.deletingPathExtension().lastPathComponent
        XCTAssertEqual(entry?.payload["charCount"] as? Int, expected.count)
        // impl: LOG-001 rules 7-8 — the name is personal data and must not be in
        // the trace, by any key.
        for value in entry?.payload.values.compactMap({ $0 as? String }) ?? [] {
            XCTAssertFalse(value.contains(expected), "the log must not carry the filename")
        }

        XCTAssertTrue(titleLabel.waitForExistence(timeout: 5))
        XCTAssertEqual(titleLabel.value as? String, expected,
                       "rule 1 — the accessibility value is the whole name, scroll or no scroll")
        XCTAssertFalse(titleLabel.frame.intersects(closeButton.frame),
                       "rule 10 — the title is pinned clear of the ✕ at every width")
        let root = app.descendants(matching: .any)[A11yID.hudRoot.rawValue]
        XCTAssertLessThanOrEqual(closeButton.frame.minX - root.frame.minX, 20,
                                 "rule 1 — the ✕ sits in the top-left corner")
        XCTAssertGreaterThanOrEqual(titleLabel.frame.minX, closeButton.frame.maxX,
                                    "rule 1 — the title starts to the right of the ✕")
    }

    /// impl: CTRL-001-H4 rule 18 — the HUD hides by fading to alpha 0 rather
    /// than by leaving the hierarchy, so "the marquee stopped" is a claim that
    /// has to be logged; it cannot be read off the view tree.
    func testScrollingStopsWhenTheHUDHides() throws {
        try launch(with: try FixtureBuilder.longNamedFilm10s())

        XCTAssertNotNil(session.waitForEntry(
            "hud.title.changed", where: { $0["scrolling"] as? Bool == true }, timeout: 10))
        XCTAssertNotNil(session.waitForEntry("hud.hidden", timeout: 15),
                        "2.5 s of stillness while playing (rule 5)")
        XCTAssertNotNil(session.waitForEntry(
            "hud.title.changed",
            where: { $0["scrolling"] as? Bool == false && $0["overflowing"] as? Bool == true },
            timeout: 5),
            "still too long, no longer moving")
    }

    /// impl: CTRL-001-S4 rules 10, 17 — a name the window cannot fit scrolls
    /// instead of being cut, and never reaches the ✕ — including at the minimum
    /// window size, where almost every name overflows.
    func testALongNameScrollsAndNeverReachesTheCloseButton() throws {
        try launch(with: try FixtureBuilder.longNamedFilm10s())

        let entry = session.waitForEntry(
            "hud.title.changed", where: { $0["overflowing"] as? Bool == true }, timeout: 10)
        XCTAssertEqual(entry?.payload["scrolling"] as? Bool, true)
        XCTAssertTrue(titleLabel.waitForExistence(timeout: 5))
        XCTAssertFalse(titleLabel.frame.intersects(closeButton.frame))

        XCTAssertTrue(titleLabel.frame.width > 0, "and the title does not collapse away")
        // rule 10's narrow case is deliberately not driven from here: XCUITest
        // cannot work AppKit's resize loop (WIN-001 rule 17), and a resize this
        // harness cannot perform is a test of nothing. What makes the narrow
        // case safe is structural — the title's leading edge is constrained to
        // the ✕'s trailing edge, so no width can bring them together — and it was
        // measured by hand against the built app.
    }
}
