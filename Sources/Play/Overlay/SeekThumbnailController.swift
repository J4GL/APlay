// impl: PLAY-THUMB-004…010 — the seek thumbnail's coordinator.
//
// Between the seek bar's hover and the decoder: decides whether a thumbnail
// applies (PLAY-THUMB-005), which bucket to ask for (001), whether the cache
// already has it (003/007), which request wins (004), when a decode has taken
// too long, and when the preview player is let go (009). `HUDView` is the only
// caller; `AppDelegate` builds it and reports media changes, miniaturise and
// app-hide.

import AppKit

@MainActor
final class SeekThumbnailController {
    /// impl: PLAY-THUMB shared rules — why the preview player was let go.
    enum ReleaseReason: String {
        case hoverEnded, hudHidden, mediaChanged, miniaturized, appHidden, decodeTimeout
    }

    /// impl: PLAY-THUMB-004 — a decode slower than this is a failure.
    static let decodeTimeout: TimeInterval = 1.5
    /// impl: PLAY-THUMB-009 — grace before the preview player is released.
    static let releaseDelay: TimeInterval = 3
    /// impl: PLAY-THUMB-003
    static let cacheCapacity = 60

    /// The image to show (or `nil` to show none). Set by HUDView.
    var onDisplay: ((CGImage?) -> Void)?

    private let extractor: ThumbnailExtractor
    private let state: PlaybackState
    private let currentURL: () -> URL?
    private let displayAspectRatio: () -> CGFloat?
    private let backingScale: () -> CGFloat

    private var cache = ThumbnailCache<CGImage>(capacity: cacheCapacity)
    private var requests = ThumbnailRequests()
    private var startedAt: [Int: Date] = [:]
    private var timeout: DispatchWorkItem?
    private var pendingRelease: DispatchWorkItem?

    /// The bucket under the pointer right now; `nil` when not hovering.
    private var hoveredBucketMs: Int?
    /// The image on screen, kept while the next one decodes (no blank flash).
    private var shownImage: CGImage?
    private var isDragging = false
    /// impl: PLAY-THUMB-010 — the no-video refusal is logged once per media.
    private var loggedNoVideo = false

    init(extractor: ThumbnailExtractor,
         state: PlaybackState,
         currentURL: @escaping () -> URL?,
         displayAspectRatio: @escaping () -> CGFloat?,
         backingScale: @escaping () -> CGFloat) {
        self.extractor = extractor
        self.state = state
        self.currentURL = currentURL
        self.displayAspectRatio = displayAspectRatio
        self.backingScale = backingScale
        extractor.onFrame = { [weak self] image, generation in
            self?.frameArrived(image, generation: generation)
        }
        extractor.onPlayerUnavailable = { [weak self] generation in
            self?.playerUnavailable(generation: generation)
        }
    }

    /// impl: PLAY-THUMB-002 — the size in points the view is laid out at.
    var thumbnailSize: NSSize {
        ThumbnailPlan.size(displayAspectRatio: displayAspectRatio() ?? 0)
    }

    private var isMediaLoaded: Bool {
        switch state.status {
        case .playing, .paused: true
        default: false
        }
    }

    // MARK: - Hover

    /// impl: PLAY-THUMB-001, 005, 006, 007 — the pointer is over `ms`.
    func hover(atMs ms: Int) {
        guard ThumbnailPlan.shouldShow(isSeekable: state.isSeekable, hasVideo: state.hasVout,
                                       isDragging: isDragging) else {
            hoveredBucketMs = nil
            onDisplay?(nil)
            // impl: PLAY-THUMB-010 — only while media is loaded: once it has
            // ended or stopped, the vout is gone for every file, and "no video"
            // would be a false report.
            if !state.hasVout, state.isSeekable, !loggedNoVideo, isMediaLoaded {
                loggedNoVideo = true
                log(.playbackSeekThumbnailFailed, .info, ["reason": "noVideo"])
            }
            return
        }
        pendingRelease?.cancel()
        pendingRelease = nil

        let bucket = ThumbnailPlan.bucketMs(forMs: ms, lengthMs: state.lengthMs)
        guard bucket != hoveredBucketMs else {
            onDisplay?(shownImage)
            return
        }
        hoveredBucketMs = bucket

        // impl: PLAY-THUMB-007 — a bucket seen before is shown at once.
        if let image = cache.value(for: bucket) {
            show(image, bucketMs: bucket, cached: true, latencyMs: 0)
            return
        }
        // impl: PLAY-THUMB-004 — the previous image stays until the frame arrives.
        onDisplay?(shownImage)
        perform(requests.request(bucketMs: bucket).start)
    }

    /// impl: PLAY-THUMB-009 — the pointer left the bar.
    func hoverEnded() {
        hoveredBucketMs = nil
        onDisplay?(nil)
        guard extractor.isActive else { return }
        pendingRelease?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.release(reason: .hoverEnded) }
        pendingRelease = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.releaseDelay, execute: work)
    }

    /// impl: PLAY-THUMB-008 — while scrubbing, the real picture already moves.
    func dragChanged(_ dragging: Bool) {
        isDragging = dragging
        if dragging {
            hoveredBucketMs = nil
            onDisplay?(nil)
        }
    }

    // MARK: - Lifecycle

    /// impl: PLAY-THUMB shared rules (idle) — let the preview player go.
    func release(reason: ReleaseReason) {
        pendingRelease?.cancel()
        pendingRelease = nil
        timeout?.cancel()
        timeout = nil
        requests.reset()
        startedAt.removeAll()
        // A bucket whose decode was dropped here must be asked for again, not
        // taken for one already on screen.
        hoveredBucketMs = nil
        if extractor.release() {
            log(.playbackSeekThumbnailReleased, .info, ["reason": reason.rawValue])
        }
    }

    /// impl: PLAY-THUMB shared rules — a new media invalidates every image.
    /// Called by AppDelegate from `PlaybackState.onMediaChanged`.
    func mediaChanged() {
        release(reason: .mediaChanged)
        cache.removeAll()
        shownImage = nil
        hoveredBucketMs = nil
        loggedNoVideo = false
        onDisplay?(nil)
    }

    /// impl: PLAY-THUMB shared rules — miniaturised: nothing is visible, so the
    /// images are dropped too, not only the player.
    func windowMiniaturized() {
        release(reason: .miniaturized)
        cache.removeAll()
        shownImage = nil
    }

    // MARK: - Requests

    private func perform(_ start: ThumbnailRequests.Start?) {
        guard let start else { return }
        guard let url = currentURL() else {
            requests.reset()
            return
        }
        let points = thumbnailSize
        let scale = max(1, backingScale())
        startedAt[start.generation] = Date()
        extractor.request(url: url,
                          atMs: ThumbnailPlan.decodeMs(forBucketMs: start.bucketMs,
                                                       lengthMs: state.lengthMs),
                          width: Int((points.width * scale).rounded()),
                          height: Int((points.height * scale).rounded()),
                          generation: start.generation)
        timeout?.cancel()
        let generation = start.generation
        let work = DispatchWorkItem { [weak self] in self?.timedOut(generation: generation) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.decodeTimeout, execute: work)
    }

    private func frameArrived(_ image: CGImage, generation: Int) {
        guard requests.inFlightGeneration == generation,
              let bucket = requests.inFlightBucketMs else { return }
        timeout?.cancel()
        timeout = nil
        let latency = startedAt.removeValue(forKey: generation)
            .map { Int(Date().timeIntervalSince($0) * 1000) } ?? 0
        cache.insert(image, for: bucket)
        // A frame for a bucket the pointer has already left is cached, not shown.
        if bucket == hoveredBucketMs {
            show(image, bucketMs: bucket, cached: false, latencyMs: latency)
        }
        perform(requests.delivered(generation: generation).start)
    }

    /// impl: PLAY-THUMB-004 — a stuck decoder is replaced, never reused: the
    /// next request gets a fresh player rather than `set_media` on one whose
    /// input may be wedged (a stop that blocks would hold the engine queue).
    private func timedOut(generation: Int) {
        startedAt[generation] = nil
        let action = requests.timedOut(generation: generation)
        guard let failed = action.failedBucketMs else { return }
        log(.playbackSeekThumbnailFailed, .info, ["reason": "timeout", "bucketMs": failed])
        // impl: PLAY-THUMB-004 — another time's picture is not shown as this one's.
        if failed == hoveredBucketMs {
            shownImage = nil
            onDisplay?(nil)
        }
        if extractor.release() {
            log(.playbackSeekThumbnailReleased, .info,
                ["reason": ReleaseReason.decodeTimeout.rawValue])
        }
        perform(action.start)
    }

    private func playerUnavailable(generation: Int) {
        guard let bucket = requests.inFlightBucketMs,
              requests.inFlightGeneration == generation else { return }
        timeout?.cancel()
        timeout = nil
        requests.reset()
        startedAt.removeAll()
        log(.playbackSeekThumbnailFailed, .error, ["reason": "playerNew", "bucketMs": bucket])
    }

    private func show(_ image: CGImage, bucketMs: Int, cached: Bool, latencyMs: Int) {
        shownImage = image
        onDisplay?(image)
        log(.playbackSeekThumbnailShown, .info, [
            "atMs": ThumbnailPlan.decodeMs(forBucketMs: bucketMs, lengthMs: state.lengthMs),
            "bucketMs": bucketMs, "cached": cached, "latencyMs": latencyMs,
        ])
    }
}
