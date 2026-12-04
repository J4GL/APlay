// impl: CTRL-001 rules 17-18 — whether the HUD title scrolls, how far one loop
// travels and how long it takes.
//
// Pure on purpose, and in its own file: HUDTitleView needs AppKit and a real
// text measurement, while everything decided here is arithmetic over three
// numbers. That is what makes the boundary cases — a name that exactly fits, a
// window too narrow to leave any room, a measurement that has not happened yet —
// assertable without a window on screen.

import CoreGraphics
import Foundation

struct MarqueePlan: Equatable, Sendable {
    /// The name is wider than the space it has. True whether or not the HUD is
    /// visible: it is a fact about the text, not about the animation.
    let isOverflowing: Bool
    /// impl: CTRL-001 rule 18 — overflowing *and* on screen. The HUD hides by
    /// fading itself to `alpha 0` rather than by leaving the hierarchy, so a
    /// running animation would keep redrawing something nobody can see.
    let isScrolling: Bool
    /// impl: CTRL-001 rule 17 — one loop is the name plus the gap, so the second
    /// copy arrives exactly where the first one started. The viewport's width
    /// deliberately plays no part: using it makes the loop jump once per cycle.
    let period: CGFloat
    /// Seconds for one loop at the constant speed. Zero when nothing scrolls.
    let duration: CFTimeInterval

    /// - Parameters:
    ///   - textWidth: the rendered width of the name.
    ///   - availableWidth: the clipping view's width — between the `✕` and the
    ///     right margin (CTRL-001 rules 1, 10). Zero or negative at the narrowest
    ///     window sizes, which must produce stillness rather than a division.
    ///   - gap: the blank between the name and its repeat.
    ///   - speed: points per second, constant by rule 17 — so a long name takes
    ///     proportionally longer rather than moving proportionally faster.
    ///   - isVisible: whether the HUD is on screen (rule 18).
    init(textWidth: CGFloat,
         availableWidth: CGFloat,
         gap: CGFloat,
         speed: CGFloat,
         isVisible: Bool = true) {
        // A layout pass can hand over `.nan` before the first real measurement,
        // and the narrowest window sizes leave no room at all; Core Animation
        // accepts a `.nan` duration without complaint and then never fires again.
        let measurable = textWidth.isFinite && availableWidth.isFinite && gap.isFinite
            && speed.isFinite && speed > 0 && availableWidth > 0
        let overflowing = measurable && textWidth > availableWidth
        let loop = overflowing ? textWidth + max(0, gap) : 0

        isOverflowing = overflowing
        isScrolling = overflowing && isVisible
        period = loop
        duration = overflowing ? CFTimeInterval(loop / speed) : 0
    }
}
