// impl: CTRL-001 rules 1, 16-18 — the name of what is playing, top-left, and
// the marquee it falls back to when that name does not fit.
//
// Two copies of the same label, a fixed gap apart, moved together by one
// infinitely repeating animation: when the first copy has travelled exactly one
// period the second one stands where it started, so the loop has no seam and
// nothing has to be re-laid-out per frame. The arithmetic behind it is
// `MarqueePlan`, which is pure and unit-tested; this file is the AppKit around it.

import AppKit
import PlayA11y

@MainActor
final class HUDTitleView: NSView {
    /// impl: CTRL-001 rule 17 — the blank between the name and its repeat, and
    /// the constant speed. 30 pt/s reads at a glance without chasing the eye.
    private static let gap: CGFloat = 48
    private static let speed: CGFloat = 30
    private static let animationKey = "hud.title.marquee"

    private let track = NSView()
    private let primary = NSTextField(labelWithString: "")
    private let repeated = NSTextField(labelWithString: "")

    private var title = ""
    private var mrlHash: String?
    private var isHUDVisible = true
    private var plan = MarqueePlan(textWidth: 0, availableWidth: 0, gap: 0, speed: 0)
    /// What the last `hud.title.changed` said, so a resize that changes nothing
    /// does not write a line per layout pass (rule 12).
    private var reported: (hash: String?, overflowing: Bool, scrolling: Bool)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        // rule 17 — the overflow is clipped here rather than truncated with an
        // ellipsis, which is what lets the tail of a name still be reachable.
        layer?.masksToBounds = true

        for label in [primary, repeated] {
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.textColor = NSColor(white: 1, alpha: 0.95)
            label.lineBreakMode = .byClipping
            label.maximumNumberOfLines = 1
            track.addSubview(label)
        }
        track.wantsLayer = true
        addSubview(track)

        setAccessibilityIdentifier(A11yID.hudTitleLabel.rawValue)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Play builds no nibs") }

    // MARK: - State

    /// impl: CTRL-001 rule 1 — called from `HUDView.refresh()`, which `Queue`
    /// already drives on every media change.
    func setTitle(_ name: String, mrlHash hash: String?) {
        guard name != title || hash != mrlHash else { return }
        title = name
        mrlHash = hash
        primary.stringValue = name
        repeated.stringValue = name
        // The *value*, not the drawn text: a test must be able to assert the
        // whole name at any point of a scroll (CTRL-003 rule 2).
        setAccessibilityValue(name)
        setAccessibilityLabel(name)
        needsLayout = true
        layoutSubtree()
    }

    /// impl: CTRL-001 rule 18 — the HUD fades itself to `alpha 0` instead of
    /// leaving the hierarchy, so visibility has to be told, not inferred.
    func setHUDVisible(_ visible: Bool) {
        guard visible != isHUDVisible else { return }
        isHUDVisible = visible
        layoutSubtree()
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        layoutSubtree()
    }

    private func layoutSubtree() {
        primary.sizeToFit()
        let textWidth = primary.frame.width
        let textHeight = primary.frame.height
        let y = ((bounds.height - textHeight) / 2).rounded()

        let next = MarqueePlan(textWidth: textWidth, availableWidth: bounds.width,
                               gap: Self.gap, speed: Self.speed, isVisible: isHUDVisible)

        primary.frame = NSRect(x: 0, y: y, width: textWidth, height: textHeight)
        repeated.frame = NSRect(x: next.period, y: y, width: textWidth, height: textHeight)
        // rule 17 — the repeat exists only to close the loop; a name that fits
        // must not leave a second copy sitting off to the right.
        repeated.isHidden = !next.isOverflowing
        track.frame = NSRect(x: 0, y: 0,
                             width: next.isOverflowing ? next.period + textWidth : textWidth,
                             height: bounds.height)

        apply(next)
    }

    private func apply(_ next: MarqueePlan) {
        let wasScrolling = plan.isScrolling
        let restart = next.isScrolling && (!wasScrolling || next.period != plan.period)
        plan = next

        if !next.isScrolling {
            track.layer?.removeAnimation(forKey: Self.animationKey)
            track.setFrameOrigin(.zero)
        } else if restart, let layer = track.layer {
            layer.removeAnimation(forKey: Self.animationKey)
            let slide = CABasicAnimation(keyPath: "position.x")
            slide.fromValue = layer.position.x
            slide.toValue = layer.position.x - next.period
            slide.duration = next.duration
            slide.repeatCount = .greatestFiniteMagnitude
            slide.timingFunction = CAMediaTimingFunction(name: .linear)
            layer.add(slide, forKey: Self.animationKey)
        }

        report(next)
    }

    /// impl: CTRL-001 rule 12 — the hash, never the name: LOG-001 rules 7-8 make
    /// filenames personal data and `EventLog.sanitize` only redacts values that
    /// look like paths, so a bare stem would go out in the clear.
    ///
    /// At `.info`, because CTRL-001-H4 and -S4 assert on it and the XCUITest
    /// harness does not raise the level. The cost is bounded by what counts as a
    /// change: a new item, or overflow appearing or disappearing, always; the
    /// scroll starting and stopping only for a name that actually overflows —
    /// otherwise every HUD fade would write a line saying nothing moved.
    private func report(_ next: MarqueePlan) {
        // Before the first layout pass the view has no width, so every name
        // "fits". Reporting that is reporting the absence of a measurement.
        guard bounds.width > 0 else { return }
        let now = (mrlHash, next.isOverflowing, next.isScrolling)
        guard let last = reported else {
            reported = now
            emit(next)
            return
        }
        let scrollingChanged = last.scrolling != next.isScrolling && next.isOverflowing
        guard last.hash != mrlHash || last.overflowing != next.isOverflowing
                || scrollingChanged else { return }
        reported = now
        emit(next)
    }

    private func emit(_ next: MarqueePlan) {
        log(.hudTitleChanged, .info, [
            "mrlHash": mrlHash ?? "none",
            "charCount": title.count,
            "overflowing": next.isOverflowing,
            "scrolling": next.isScrolling,
        ])
    }

    /// impl: CTRL-001 rule 16 — something to read, not something to use: the
    /// press falls through to the video, which toggles playback and drags the
    /// window (rules 13-14).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
