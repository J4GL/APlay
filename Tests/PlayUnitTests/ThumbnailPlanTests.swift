// impl: PLAY-THUMB-001…005 — the thumbnail preview's arithmetic and request
// bookkeeping, decided without a window, a decoder or a clock.
//
// The decoder and the view need a running app; *which* bucket a hover asks for,
// where the thumbnail lands, what the cache drops and which request wins are
// pure functions — and they are where the off-by-ones live.

#if !THUMBNAIL_HARNESS
import XCTest
@testable import Play
#else
import AppKit
#endif

final class ThumbnailPlanTests: XCTestCase {

    /// impl: PLAY-THUMB-001
    func testPLAY_THUMB_001HoveredTimeMapsToBucket() {
        executionTimeAllowance = 10
        let rows: [(name: String, lengthMs: Int, ms: Int, expected: Int)] = [
            ("short media, 1 s floor", 10_000, 2_500, 2_000),
            ("short media, start", 10_000, 0, 0),
            ("last bucket stays inside the media", 10_000, 10_000, 9_000),
            ("long media, length / 200", 7_200_000, 1_000_000, 972_000),
            ("negative clamps to 0", 10_000, -50, 0),
            ("unknown length", 0, 4_000, 0),
        ]
        for row in rows {
            XCTAssertEqual(ThumbnailPlan.bucketMs(forMs: row.ms, lengthMs: row.lengthMs),
                           row.expected, "PLAY-THUMB-001 \(row.name)")
        }
        let midpoints: [(name: String, lengthMs: Int, bucketMs: Int, expected: Int)] = [
            ("midpoint, short media", 10_000, 2_000, 2_500),
            ("midpoint, long media", 7_200_000, 972_000, 990_000),
            ("last bucket cut short, start + 100 ms wins", 10_400, 10_000, 10_100),
            ("last second of 10 s, start + 100 ms wins", 10_000, 9_000, 9_100),
            ("last bucket of 5 min, start + 100 ms wins", 300_000, 298_500, 298_600),
            ("last bucket of 10 min, 2 s before the end", 600_000, 597_000, 598_000),
            ("last bucket under 100 ms, never past the end", 10_050, 10_000, 10_049),
            ("midpoint, unknown length", 0, 0, 0),
        ]
        for row in midpoints {
            XCTAssertEqual(ThumbnailPlan.decodeMs(forBucketMs: row.bucketMs, lengthMs: row.lengthMs),
                           row.expected, "PLAY-THUMB-001 \(row.name)")
        }
    }

    /// impl: PLAY-THUMB-002
    func testPLAY_THUMB_002SizeAndPlacement() {
        executionTimeAllowance = 10
        let sizes: [(name: String, dar: CGFloat, w: CGFloat, h: CGFloat)] = [
            ("16:9", 1.7778, 160, 90),
            ("4:3", 1.3333, 160, 120),
            ("2.35:1", 2.35, 160, 68),
            ("portrait 9:16", 0.5625, 68, 120),
            ("unknown 0", 0, 160, 90),
            ("unknown NaN", .nan, 160, 90),
        ]
        for row in sizes {
            let size = ThumbnailPlan.size(displayAspectRatio: row.dar)
            XCTAssertEqual(size.width, row.w, "PLAY-THUMB-002 width, \(row.name)")
            XCTAssertEqual(size.height, row.h, "PLAY-THUMB-002 height, \(row.name)")
        }

        let thumb = NSSize(width: 160, height: 90)
        let hud = NSRect(x: 0, y: 0, width: 800, height: 450)
        let origins: [(name: String, pointerX: CGFloat, x: CGFloat)] = [
            ("centred", 400, 320), ("clamped left", 10, 8), ("clamped right", 795, 632),
        ]
        for row in origins {
            let frame = ThumbnailPlan.frame(size: thumb, pointerX: row.pointerX, above: 70, in: hud)
            XCTAssertEqual(frame.origin.x, row.x, "PLAY-THUMB-002 origin x, \(row.name)")
            XCTAssertEqual(frame.origin.y, 74, "PLAY-THUMB-002 origin y, \(row.name)")
            XCTAssertEqual(frame.size, thumb, "PLAY-THUMB-002 frame size, \(row.name)")
        }
        let narrow = ThumbnailPlan.frame(size: thumb, pointerX: 50, above: 70,
                                         in: NSRect(x: 0, y: 0, width: 100, height: 450))
        XCTAssertEqual(narrow.origin.x, 8, "PLAY-THUMB-002 narrow HUD, left margin wins")
    }

    /// impl: PLAY-THUMB-003
    func testPLAY_THUMB_003LeastRecentlyUsedEviction() {
        executionTimeAllowance = 10
        var cache = ThumbnailCache<String>(capacity: 3)
        cache.insert("a", for: 0)
        cache.insert("b", for: 1000)
        cache.insert("c", for: 2000)
        XCTAssertEqual(cache.value(for: 0), "a", "PLAY-THUMB-003 read bucket 0")
        cache.insert("d", for: 3000)
        XCTAssertEqual(cache.contains(1000), false, "PLAY-THUMB-003 1000 evicted")
        XCTAssertEqual(cache.contains(0), true, "PLAY-THUMB-003 0 kept (recently read)")
        XCTAssertEqual(cache.contains(2000), true, "PLAY-THUMB-003 2000 kept")
        XCTAssertEqual(cache.contains(3000), true, "PLAY-THUMB-003 3000 inserted")
        XCTAssertEqual(cache.count, 3, "PLAY-THUMB-003 count after eviction")
        cache.removeAll()
        XCTAssertEqual(cache.count, 0, "PLAY-THUMB-003 count after removeAll")
        XCTAssertEqual(cache.contains(0), false, "PLAY-THUMB-003 0 gone after removeAll")
    }

    /// impl: PLAY-THUMB-004
    func testPLAY_THUMB_004LatestWinsAndTimeout() {
        executionTimeAllowance = 10
        typealias Action = ThumbnailRequests.Action
        func start(_ bucket: Int, _ generation: Int) -> Action {
            Action(start: .init(bucketMs: bucket, generation: generation))
        }
        var requests = ThumbnailRequests()
        XCTAssertEqual(requests.request(bucketMs: 1000), start(1000, 1),
                       "PLAY-THUMB-004 idle request starts")
        XCTAssertEqual(requests.request(bucketMs: 2000), .none, "PLAY-THUMB-004 2000 waits")
        XCTAssertEqual(requests.request(bucketMs: 3000), .none, "PLAY-THUMB-004 3000 waits")
        XCTAssertEqual(requests.pendingBucketMs, 3000, "PLAY-THUMB-004 latest replaces pending")
        XCTAssertEqual(requests.delivered(generation: 1), start(3000, 2),
                       "PLAY-THUMB-004 delivery starts the pending one")
        XCTAssertEqual(requests.timedOut(generation: 1), .none,
                       "PLAY-THUMB-004 stale timeout ignored")
        XCTAssertEqual(requests.timedOut(generation: 2), Action(failedBucketMs: 3000),
                       "PLAY-THUMB-004 timeout fails 3000")
        XCTAssertEqual(requests.inFlightGeneration, nil, "PLAY-THUMB-004 nothing in flight")
        XCTAssertEqual(requests.request(bucketMs: 3000), start(3000, 3),
                       "PLAY-THUMB-004 retry starts a new generation")
        requests.reset()
        XCTAssertEqual(requests.delivered(generation: 3), .none,
                       "PLAY-THUMB-004 delivery after reset is stale")
    }

    /// impl: PLAY-THUMB-005
    func testPLAY_THUMB_005ShownOnlyWhenMeaningful() {
        executionTimeAllowance = 10
        let rows: [(name: String, seekable: Bool, video: Bool, dragging: Bool, expected: Bool)] = [
            ("normal hover", true, true, false, true),
            ("not seekable", false, true, false, false),
            ("audio only", true, false, false, false),
            ("scrubbing", true, true, true, false),
        ]
        for row in rows {
            XCTAssertEqual(ThumbnailPlan.shouldShow(isSeekable: row.seekable, hasVideo: row.video,
                                                    isDragging: row.dragging),
                           row.expected, "PLAY-THUMB-005 \(row.name)")
        }
    }
}
