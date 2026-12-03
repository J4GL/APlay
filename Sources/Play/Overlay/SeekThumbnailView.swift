// impl: PLAY-THUMB-002, 006 — the frame above the seek bar.
//
// Purely a picture: it never takes a click (the HUD's hit-test classifies it
// as picture, so a press on it drags the window like the video under it), and
// it is placed by HUDView from ThumbnailPlan's arithmetic.

import AppKit
import PlayA11y

@MainActor
final class SeekThumbnailView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.35).cgColor
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspectFill
        isHidden = true
        setAccessibilityIdentifier(A11yID.hudSeekThumbnail.rawValue)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Seek preview")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Play builds no nibs") }

    /// `nil` hides the view; an image shows it.
    func display(_ image: CGImage?) {
        layer?.contents = image
        isHidden = image == nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
