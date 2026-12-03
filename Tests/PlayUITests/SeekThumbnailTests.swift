// impl: PLAY-THUMB-006…010 — the seek thumbnail, end to end.
//
// What proves *which* frame a thumbnail shows is the colour-bars fixture: one
// flat background colour per second. The reference is not a palette table but
// the player's own picture of the MP4 at that second during normal playback — libvlc's
// two render paths (OpenGL for the video, swscale for the thumbnail) agree to
// about 25 per channel, while ffmpeg's or AVFoundation's conversion of the same
// file differs from both by more than that.
//
// The extra containers come from `scripts/make_container_fixtures.sh`; a missing
// one fails the test with that instruction rather than skipping it.

import AppKit
import PlayA11y
import XCTest

/// A container fixture that `scripts/make_container_fixtures.sh` has not made:
/// a failure that says what to run, never a skip.
private struct MissingFixture: Error, CustomStringConvertible {
    let name: String
    var description: String { "\(name) is missing — run scripts/make_container_fixtures.sh first" }
}

final class SeekThumbnailTests: XCTestCase {
    private var app: XCUIApplication!
    private var session: SessionLog!

    /// PLAY-THUMB-006 — "within 12 % per channel".
    private let tolerance = 0.12 * 255

    override func tearDown() {
        app?.terminate()
        super.tearDown()
    }

    // MARK: - Harness

    private func fixture(_ name: String) throws -> URL {
        if name == "colorbars-10s-v1.mp4" { return try FixtureBuilder.colorBars10s() }
        let url = FixtureBuilder.generatedDirectory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MissingFixture(name: name)
        }
        return url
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
        session.waitForEntry("playback.state.changed",
                             where: { $0["to"] as? String == "playing" }, timeout: 10)
    }

    private func element(_ id: A11yID) -> XCUIElement {
        app.descendants(matching: .any)[id.rawValue]
    }

    private var window: XCUIElement { app.windows.firstMatch }

    /// Hover a fraction of the seek bar *element*. Its track is inset 16 pt,
    /// which is why 25 % of the element lands in the 2 s bucket and 75 % in the
    /// 7 s one, comfortably inside each.
    private func hoverBar(at fraction: CGFloat) {
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).hover()
        let bar = element(.hudSeekBar)
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5)).hover()
    }

    private func shown(bucketMs: Int, timeout: TimeInterval = 10) -> LogEntry? {
        session.waitForEntry("playback.seek.thumbnail.shown",
                             where: { $0["bucketMs"] as? Int == bucketMs }, timeout: timeout)
    }

    /// The background, away from the numeral, its circle and the border: 10-25 %
    /// in from the left, at mid-height, where every frame of the fixture is one
    /// flat colour — and clear of the HUD's top and bottom gradients, which
    /// darken the video view whenever the HUD is up.
    private func backgroundColour(of element: XCUIElement) -> (r: Double, g: Double, b: Double) {
        let image = element.screenshot().image
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
            XCTFail("no bitmap for \(element.identifier)")
            return (0, 0, 0)
        }
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for y in Int(Double(rep.pixelsHigh) * 0.45)..<Int(Double(rep.pixelsHigh) * 0.55) {
            for x in Int(Double(rep.pixelsWide) * 0.10)..<Int(Double(rep.pixelsWide) * 0.25) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                r += c.redComponent; g += c.greenComponent; b += c.blueComponent; n += 1
            }
        }
        return n > 0 ? (r / n * 255, g / n * 255, b / n * 255) : (0, 0, 0)
    }

    private func assertClose(_ a: (r: Double, g: Double, b: Double),
                             _ b: (r: Double, g: Double, b: Double), _ label: String) {
        XCTAssertLessThanOrEqual(abs(a.r - b.r), tolerance, "\(label): red")
        XCTAssertLessThanOrEqual(abs(a.g - b.g), tolerance, "\(label): green")
        XCTAssertLessThanOrEqual(abs(a.b - b.b), tolerance, "\(label): blue")
    }

    /// The player's own picture half-way through `second`, during normal
    /// playback — the elapsed label says which second, 400 ms puts it past the
    /// frame boundary.
    private func referenceColour(atSecond second: Int) -> (r: Double, g: Double, b: Double) {
        let elapsed = element(.hudElapsedTime)
        let expected = String(format: "0:%02d", second)
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline, (elapsed.value as? String) != expected { usleep(50_000) }
        XCTAssertEqual(elapsed.value as? String, expected, "never reached \(expected)")
        usleep(400_000)
        return backgroundColour(of: element(.windowVideoView))
    }

    // MARK: - PLAY-THUMB-006

    /// impl: PLAY-THUMB-006
    func testPLAY_THUMB_006HoverShowsFrameInEveryContainer() throws {
        let rows = [
            ("MP4 / H.264", "colorbars-10s-v1.mp4"),
            ("QuickTime", "colorbars-10s.mov"),
            ("Matroska", "colorbars-10s.mkv"),
            ("AVI / MPEG-4 Part 2", "colorbars-10s.avi"),
            ("WebM / VP9", "colorbars-10s.webm"),
            ("MPEG-TS", "colorbars-10s.ts"),
        ]
        // The reference comes from the MP4 alone: every row carries the same
        // frames, and the TS player's picture lags its own timer (spec).
        launch(with: try fixture("colorbars-10s-v1.mp4"))
        let reference2 = referenceColour(atSecond: 2)
        let reference7 = referenceColour(atSecond: 7)
        app.terminate()
        for (name, file) in rows {
            try XCTContext.runActivity(named: "PLAY-THUMB-006 \(name)") { _ in
                launch(with: try fixture(file))
                app.typeKey(" ", modifierFlags: [])   // pause before the end removes the vout

                hoverBar(at: 0.25)
                XCTAssertNotNil(shown(bucketMs: 2000), "\(name): 25 %")
                let thumbnail = element(.hudSeekThumbnail)
                XCTAssertTrue(thumbnail.waitForExistence(timeout: 5), "\(name): visible")
                XCTAssertLessThanOrEqual(thumbnail.frame.maxY, element(.hudSeekBar).frame.minY + 1,
                                         "\(name): above the bar")
                let at25 = backgroundColour(of: thumbnail)
                assertClose(at25, reference2, "\(name) 25 % vs second 2")

                hoverBar(at: 0.75)
                XCTAssertNotNil(shown(bucketMs: 7000), "\(name): 75 %")
                let at75 = backgroundColour(of: thumbnail)
                assertClose(at75, reference7, "\(name) 75 % vs second 7")
                app.terminate()
            }
        }
    }

    // MARK: - PLAY-THUMB-007

    /// impl: PLAY-THUMB-007
    func testPLAY_THUMB_007ReturningUsesCache() throws {
        launch(with: try fixture("colorbars-10s-v1.mp4"))
        hoverBar(at: 0.25)
        XCTAssertNotNil(shown(bucketMs: 2000))
        hoverBar(at: 0.75)
        XCTAssertNotNil(shown(bucketMs: 7000))
        hoverBar(at: 0.25)
        let cachedHit = session.waitForEntry(
            "playback.seek.thumbnail.shown",
            where: { $0["bucketMs"] as? Int == 2000 && $0["cached"] as? Bool == true },
            timeout: 10)
        XCTAssertEqual(cachedHit?.payload["latencyMs"] as? Int, 0)
        let decodes = session.entries(named: "playback.seek.thumbnail.shown").filter {
            $0.payload["bucketMs"] as? Int == 2000 && $0.payload["cached"] as? Bool == false
        }
        XCTAssertEqual(decodes.count, 1, "the return visit decoded nothing")
    }

    // MARK: - PLAY-THUMB-008

    /// impl: PLAY-THUMB-008
    func testPLAY_THUMB_008DragHidesThumbnail() throws {
        launch(with: try fixture("colorbars-10s-v1.mp4"))
        hoverBar(at: 0.25)
        XCTAssertNotNil(shown(bucketMs: 2000))
        XCTAssertTrue(element(.hudSeekThumbnail).waitForExistence(timeout: 5))

        let bar = element(.hudSeekBar)
        let shownBefore = session.entries(named: "playback.seek.thumbnail.shown").count
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
            .press(forDuration: 0.2,
                   thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
        session.waitForEntry("playback.seek.scrub", where: { $0["final"] as? Bool == true },
                             timeout: 10)
        XCTAssertEqual(session.entries(named: "playback.seek.thumbnail.shown").count, shownBefore,
                       "nothing shown while scrubbing")
        XCTAssertFalse(element(.hudSeekThumbnail).exists, "hidden after the drag, before a move")

        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).hover()
        XCTAssertNotNil(shown(bucketMs: 8000))
        XCTAssertTrue(element(.hudSeekThumbnail).waitForExistence(timeout: 5))
    }

    // MARK: - PLAY-THUMB-009

    /// impl: PLAY-THUMB-009
    func testPLAY_THUMB_009LeavingReleasesPlayer() throws {
        launch(with: try fixture("colorbars-10s-v1.mp4"))
        app.typeKey(" ", modifierFlags: [])
        hoverBar(at: 0.25)
        XCTAssertNotNil(shown(bucketMs: 2000))

        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        XCTAssertFalse(element(.hudSeekThumbnail).exists, "hidden at once")
        session.waitForEntry("playback.seek.thumbnail.released", timeout: 5)
        let releases = session.entries(named: "playback.seek.thumbnail.released")
        XCTAssertEqual(releases.count, 1)
        // Paused, the HUD never fades (CTRL-001's notPlaying suppression), so
        // the 3 s grace is the only thing that can release it.
        XCTAssertEqual(releases.first?.payload["reason"] as? String, "hoverEnded")

        hoverBar(at: 0.5)
        XCTAssertNotNil(shown(bucketMs: 5000), "a new preview player, on demand")
    }

    // MARK: - PLAY-THUMB-010

    /// impl: PLAY-THUMB-010
    func testPLAY_THUMB_010AudioOnlyShowsTimestampOnly() throws {
        launch(with: try fixture("tone-10s.mkv"))
        app.typeKey(" ", modifierFlags: [])
        let preview = element(.hudSeekPreview)

        hoverBar(at: 0.25)
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.value as? String, "0:02")
        hoverBar(at: 0.75)
        XCTAssertEqual(preview.value as? String, "0:07")

        XCTAssertFalse(element(.hudSeekThumbnail).exists)
        session.waitForEntry("playback.seek.thumbnail.failed",
                             where: { $0["reason"] as? String == "noVideo" }, timeout: 5)
        XCTAssertEqual(session.entries(named: "playback.seek.thumbnail.failed").count, 1)
        XCTAssertTrue(session.entries(named: "playback.seek.thumbnail.shown").isEmpty)
    }
}
