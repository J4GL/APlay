// impl: PLAY-THUMB-006 — the seek thumbnail's decoder: a second, silent
// libvlc_media_player_t that renders into memory.
//
// Sole owner of *that* player (docs/call-graph.md). It shares the process's one
// `libvlc_instance_t` and its plugins, so every container and codec the main
// player opens, this opens too: there is no per-format path to fall out of.
//
// Threading (VLC-002 deadlock rule):
//   - vmem's lock/unlock/display callbacks run on libvlc's video-output thread.
//     They touch only `FrameSink`'s own buffer and lock, and hand a finished
//     image to the main queue. They never call libvlc.
//   - Every libvlc call on the preview player runs on `engine`, one private
//     serial queue — never on the main thread, because stop/release wait for
//     libvlc's own threads and would stall the UI.

import AppKit
import Foundation

/// The memory a frame is decoded into, and the one question the video thread
/// asks: "is anyone waiting for this frame?". Shared between the vout thread
/// and the engine queue, so every mutable field is behind `lock`.
private final class FrameSink: @unchecked Sendable {
    let width: Int
    let height: Int
    let pitch: Int
    let buffer: UnsafeMutableRawPointer
    private let lock = NSLock()
    private var awaitingGeneration: Int?
    /// Set once by the owner before the first frame; called on the vout thread.
    nonisolated(unsafe) var onFrame: (@Sendable (CGImage, Int) -> Void)?
    /// Called on the vout thread right after a frame was taken, so the owner can
    /// pause the player (from its own queue, never from here).
    nonisolated(unsafe) var onTaken: (@Sendable () -> Void)?

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        self.pitch = width * 4
        buffer = .allocate(byteCount: pitch * height, alignment: 64)
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: pitch * height)
    }

    deinit { buffer.deallocate() }

    /// Armed after `set_media` has stopped the previous input, so nothing that
    /// input decoded can be displayed after it: the first frame is this one's.
    func await(generation: Int) {
        lock.lock(); defer { lock.unlock() }
        awaitingGeneration = generation
    }

    func stopAwaiting() {
        lock.lock(); defer { lock.unlock() }
        awaitingGeneration = nil
    }

    /// The vout thread's half. Copies only when a frame is wanted: playback that
    /// runs on between a frame and its pause costs no allocation.
    func displayed() {
        lock.lock()
        guard let generation = awaitingGeneration else { lock.unlock(); return }
        awaitingGeneration = nil
        let data = Data(bytes: buffer, count: pitch * height)
        lock.unlock()

        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: pitch, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                // RV32 is B, G, R, X in memory: little-endian, alpha byte ignored.
                bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                                         | CGImageAlphaInfo.noneSkipFirst.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true,
                intent: .defaultIntent) else { return }
        onTaken?()
        onFrame?(image, generation)
    }
}

// impl: PLAY-THUMB-006 — vmem's C callbacks. No captures, no libvlc calls.
private let vmemLock: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> UnsafeMutableRawPointer? = { opaque, planes in
    guard let opaque else { return nil }
    let sink = Unmanaged<FrameSink>.fromOpaque(opaque).takeUnretainedValue()
    planes?[0] = sink.buffer
    return nil
}
private let vmemUnlock: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafePointer<UnsafeMutableRawPointer?>?) -> Void = { _, _, _ in }
private let vmemDisplay: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { opaque, _ in
    guard let opaque else { return }
    Unmanaged<FrameSink>.fromOpaque(opaque).takeUnretainedValue().displayed()
}

/// The preview player and everything libvlc needs alive beside it. Touched only
/// on `ThumbnailExtractor.engine`.
private final class PreviewPlayer: @unchecked Sendable {
    let player: OpaquePointer
    let sink: FrameSink
    let url: URL

    init(player: OpaquePointer, sink: FrameSink, url: URL) {
        self.player = player
        self.sink = sink
        self.url = url
    }
}

@MainActor
final class ThumbnailExtractor {
    /// impl: PLAY-THUMB-006 — a frame for `generation`, on the main thread.
    var onFrame: ((CGImage, Int) -> Void)?
    /// impl: PLAY-THUMB-006 — `libvlc_media_player_new` failed for `generation`.
    var onPlayerUnavailable: ((Int) -> Void)?

    private nonisolated(unsafe) let instance: OpaquePointer?
    private let engine = DispatchQueue(label: "gl.j4.Play.thumbnail-engine", qos: .userInitiated)
    /// Main-thread view of what exists on `engine`: the URL and pixel size the
    /// current preview player was built for. `nil` when there is none.
    private var current: (url: URL, width: Int, height: Int)?
    /// Engine-side handle. Written and read only on `engine`.
    private nonisolated(unsafe) var preview: PreviewPlayer?

    init(runtime: VLCRuntime) {
        instance = runtime.instance
    }

    var isActive: Bool { current != nil }

    /// impl: PLAY-THUMB-006 — decode the frame at `atMs` of `url`, at
    /// `width` × `height` pixels. The first request for a media and size builds
    /// the preview player; every request is a cold start at `atMs` on it.
    func request(url: URL, atMs: Int, width: Int, height: Int, generation: Int) {
        if let current, current.url != url || current.width != width || current.height != height {
            release()
        }
        if current == nil {
            current = (url, width, height)
            open(url: url, width: width, height: height, generation: generation)
        }
        engine.async { [self] in
            guard let preview else { return }
            start(preview, atMs: atMs, generation: generation)
        }
    }

    /// impl: PLAY-THUMB-009 — stop and free the preview player. Returns whether
    /// there was one, so the caller logs a release only when one happened.
    @discardableResult
    func release() -> Bool {
        guard current != nil else { return false }
        current = nil
        engine.async { [self] in
            guard let preview else { return }
            self.preview = nil
            preview.sink.stopAwaiting()
            libvlc_media_player_stop(preview.player)
            libvlc_media_player_release(preview.player)
            // `preview` (and its sink, which the callbacks point at) dies here,
            // after `stop` has joined the vout thread.
        }
        return true
    }

    // MARK: - Engine side

    /// The player and its memory output, built once per media and size; the
    /// request that triggered it is queued right behind on `engine`.
    private func open(url: URL, width: Int, height: Int, generation: Int) {
        let sink = FrameSink(width: width, height: height)
        sink.onFrame = deliveryHandler()
        sink.onTaken = { [weak self, weak sink] in
            guard let sink else { return }
            self?.pauseAfterFrame(of: sink)
        }
        engine.async { [self] in
            guard let instance, let player = libvlc_media_player_new(instance) else {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.playerUnavailable(generation) }
                }
                return
            }
            let context = Unmanaged.passUnretained(sink).toOpaque()
            libvlc_video_set_callbacks(player, vmemLock, vmemUnlock, vmemDisplay, context)
            libvlc_video_set_format(player, "RV32", UInt32(width), UInt32(height), UInt32(sink.pitch))
            preview = PreviewPlayer(player: player, sink: sink, url: url)
        }
    }

    /// impl: PLAY-THUMB shared rules ("a cold start per request") — replace
    /// the media with one that starts at `atMs`; the first frame it displays is
    /// the one at that time. `set_media` stops the previous input before it
    /// returns, so nothing it decoded can be taken for this request, and there
    /// is no paused player to seek: measured, a seek timed out on nearly every
    /// hover of a 5-minute MPEG-TS and could deliver a stale picture anywhere,
    /// while this costs ≈ 10 ms more. Software decoding: Video Toolbox's
    /// surfaces stalled the vmem path on MPEG-TS, and for a 320-px picture
    /// avcodec was faster anyway. Runs on `engine` only.
    private nonisolated func start(_ preview: PreviewPlayer, atMs: Int, generation: Int) {
        guard let instance, let media = preview.url.isFileURL
                ? libvlc_media_new_path(instance, preview.url.path)
                : libvlc_media_new_location(instance, preview.url.absoluteString) else { return }
        // impl: PLAY-THUMB shared rules — silent, no subtitles, starts where
        // it is asked, and never shown anywhere but in memory.
        for option in [":no-audio", ":no-spu", ":codec=avcodec,any", ":avcodec-hw=none",
                       ":start-time=\(Double(atMs) / 1000)"] {
            libvlc_media_add_option(media, option)
        }
        libvlc_media_player_set_media(preview.player, media)
        libvlc_media_release(media)
        preview.sink.await(generation: generation)
        libvlc_media_player_play(preview.player)
    }

    /// Called from the vout thread through `FrameSink.onTaken`; the pause itself
    /// is queued on `engine`, never made from the callback. Only the player
    /// that took the frame is paused: by the time this runs, `preview` may be
    /// one opened since for another media or size, still waiting for its first.
    private nonisolated func pauseAfterFrame(of sink: FrameSink) {
        engine.async { [self] in
            guard let preview, preview.sink === sink else { return }
            libvlc_media_player_set_pause(preview.player, 1)
        }
    }

    private nonisolated func deliveryHandler() -> @Sendable (CGImage, Int) -> Void {
        { [weak self] image, generation in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.onFrame?(image, generation) }
            }
        }
    }

    /// `libvlc_media_player_new` failed: there is no player, so the request
    /// queued behind `open` found none and was dropped.
    private func playerUnavailable(_ generation: Int) {
        current = nil
        onPlayerUnavailable?(generation)
    }
}
