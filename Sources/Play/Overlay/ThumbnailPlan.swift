// impl: PLAY-THUMB-001…005 — the seek thumbnail's pure half.
//
// Which bucket a hover asks for, how big the thumbnail is and where it lands,
// what the cache keeps, and which of several hovers actually gets decoded. No
// window, no decoder, no clock: `SeekThumbnailController` and `HUDView` are the
// callers, and every number they act on is decided here.

import AppKit

enum ThumbnailPlan {
    /// impl: PLAY-THUMB-002 — the thumbnail's width, and the cap on its height.
    static let width: CGFloat = 160
    static let maxHeight: CGFloat = 120
    /// impl: PLAY-THUMB-002 — gap above the seek bar, margin inside the HUD.
    static let gapAboveBar: CGFloat = 4
    static let horizontalMargin: CGFloat = 8
    /// impl: PLAY-THUMB-001 — never finer than a second, never more than 200
    /// buckets per media.
    static let minimumBucketMs = 1000
    static let bucketsPerMedia = 200

    /// impl: PLAY-THUMB-001 — the start of the bucket `ms` falls in, clamped to
    /// the media: hovering the very end asks for the last bucket, not one past it.
    static func bucketMs(forMs ms: Int, lengthMs: Int) -> Int {
        guard lengthMs > 0 else { return 0 }
        let bucket = bucketSizeMs(lengthMs: lengthMs)
        let lastStart = ((lengthMs - 1) / bucket) * bucket
        let clamped = min(max(0, ms), lengthMs)
        return min((clamped / bucket) * bucket, lastStart)
    }

    /// impl: PLAY-THUMB-001 — the time a bucket is decoded at: its midpoint,
    /// or the midpoint of what is left of it before the end. Never the start:
    /// libvlc asked for a frame boundary displays the frame *before* it.
    ///
    /// Never later than `endMarginMs` before the end (an MPEG-TS cold start
    /// there never delivers), and never earlier than `boundaryOffsetMs` into
    /// the bucket — where the two cross, on a short media's last second, the
    /// bucket wins.
    static func decodeMs(forBucketMs bucketMs: Int, lengthMs: Int) -> Int {
        guard lengthMs > 0 else { return 0 }
        let end = min(bucketMs + bucketSizeMs(lengthMs: lengthMs), lengthMs)
        let midpoint = (bucketMs + end) / 2
        let inBucket = max(min(midpoint, lengthMs - endMarginMs), bucketMs + boundaryOffsetMs)
        // A last bucket shorter than the offset would put it past the end.
        return min(inBucket, lengthMs - 1)
    }

    /// impl: PLAY-THUMB-001 — see `decodeMs`.
    static let endMarginMs = 2000
    static let boundaryOffsetMs = 100

    private static func bucketSizeMs(lengthMs: Int) -> Int {
        max(minimumBucketMs, lengthMs / bucketsPerMedia)
    }

    /// impl: PLAY-THUMB-002 — 160 pt wide at the picture's ratio, capped at
    /// 120 pt high; a ratio nobody has measured yet is treated as 16:9.
    static func size(displayAspectRatio dar: CGFloat) -> NSSize {
        let ratio = dar.isFinite && dar > 0 ? dar : 16.0 / 9.0
        let height = width / ratio
        if height <= maxHeight {
            return NSSize(width: width, height: height.rounded())
        }
        return NSSize(width: (maxHeight * ratio).rounded(), height: maxHeight)
    }

    /// impl: PLAY-THUMB-002 — centred on the pointer, its bottom `gapAboveBar`
    /// above the bar, clamped inside the HUD. When the HUD is too narrow for
    /// both margins the left one wins, so nothing lands at a negative x.
    static func frame(size: NSSize, pointerX: CGFloat, above barTop: CGFloat,
                      in bounds: NSRect) -> NSRect {
        let maxX = bounds.maxX - horizontalMargin - size.width
        let x = max(bounds.minX + horizontalMargin, min(pointerX - size.width / 2, maxX))
        return NSRect(x: x, y: barTop + gapAboveBar, width: size.width, height: size.height)
    }

    /// impl: PLAY-THUMB-005 — a thumbnail is a promise that clicking here shows
    /// this picture; it is only made where that is true and not already visible.
    static func shouldShow(isSeekable: Bool, hasVideo: Bool, isDragging: Bool) -> Bool {
        isSeekable && hasVideo && !isDragging
    }
}

/// impl: PLAY-THUMB-003 — least-recently-used, keyed by bucket start. Small by
/// construction (60 × a 320-px-wide image), cleared on media change.
struct ThumbnailCache<Value> {
    private let capacity: Int
    private var values: [Int: Value] = [:]
    /// Oldest first. At 60 entries a linear scan is cheaper than a linked list.
    private var order: [Int] = []

    init(capacity: Int) { self.capacity = max(1, capacity) }

    var count: Int { values.count }

    func contains(_ bucketMs: Int) -> Bool { values[bucketMs] != nil }

    /// Reading counts as use: a thumbnail hovered again is kept longest.
    mutating func value(for bucketMs: Int) -> Value? {
        guard let value = values[bucketMs] else { return nil }
        touch(bucketMs)
        return value
    }

    mutating func insert(_ value: Value, for bucketMs: Int) {
        values[bucketMs] = value
        touch(bucketMs)
        while order.count > capacity {
            values[order.removeFirst()] = nil
        }
    }

    mutating func removeAll() {
        values.removeAll()
        order.removeAll()
    }

    private mutating func touch(_ bucketMs: Int) {
        order.removeAll { $0 == bucketMs }
        order.append(bucketMs)
    }
}

/// impl: PLAY-THUMB-004 — one decode in flight, the latest hover pending, every
/// other hover dropped. Generations only grow, so a delivery or a timeout that
/// belongs to a request already superseded (or reset) is recognisably stale.
struct ThumbnailRequests {
    struct Start: Equatable {
        let bucketMs: Int
        let generation: Int
    }

    struct Action: Equatable {
        var failedBucketMs: Int?
        var start: Start?
        static let none = Action()
    }

    private(set) var pendingBucketMs: Int?
    private var inFlight: Start?
    private var lastGeneration = 0

    var inFlightGeneration: Int? { inFlight?.generation }
    var inFlightBucketMs: Int? { inFlight?.bucketMs }

    mutating func request(bucketMs: Int) -> Action {
        guard let inFlight else { return Action(start: begin(bucketMs)) }
        // Hovering back onto the bucket being decoded cancels any detour.
        pendingBucketMs = inFlight.bucketMs == bucketMs ? nil : bucketMs
        return .none
    }

    mutating func delivered(generation: Int) -> Action {
        guard inFlight?.generation == generation else { return .none }
        inFlight = nil
        return Action(start: startPending())
    }

    mutating func timedOut(generation: Int) -> Action {
        guard let current = inFlight, current.generation == generation else { return .none }
        inFlight = nil
        return Action(failedBucketMs: current.bucketMs, start: startPending())
    }

    mutating func reset() {
        inFlight = nil
        pendingBucketMs = nil
    }

    private mutating func startPending() -> Start? {
        guard let pending = pendingBucketMs else { return nil }
        pendingBucketMs = nil
        return begin(pending)
    }

    private mutating func begin(_ bucketMs: Int) -> Start {
        lastGeneration += 1
        let start = Start(bucketMs: bucketMs, generation: lastGeneration)
        inFlight = start
        return start
    }
}
