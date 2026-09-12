// impl: CTRL-001 rules 17-18 — the marquee's arithmetic, decided without a
// window, a layer or a clock.
//
// The view around it cannot be unit-tested here (it needs a running app and a
// real text measurement), but *whether* a name scrolls, how far one loop runs
// and how long it takes are pure functions of three numbers — and they are the
// part that has an off-by-one, a division by zero and a "scrolls although it
// fits" in it.

import XCTest
@testable import Play

final class HUDTitleMarqueeTests: XCTestCase {
    private let gap: CGFloat = 48
    private let speed: CGFloat = 30

    private func plan(text: CGFloat, available: CGFloat) -> MarqueePlan {
        MarqueePlan(textWidth: text, availableWidth: available, gap: gap, speed: speed)
    }

    /// impl: CTRL-001 rule 17 — a name that fits does not move. The default has
    /// to be stillness: a label that drifts for no reason is worse than one that
    /// never drifts at all.
    func testANameThatFitsDoesNotScroll() {
        let fits = plan(text: 200, available: 400)
        XCTAssertFalse(fits.isOverflowing)
        XCTAssertFalse(fits.isScrolling)
        XCTAssertEqual(fits.period, 0)
        XCTAssertEqual(fits.duration, 0)
    }

    /// The boundary itself: exactly as wide as the space is not too wide.
    func testAnExactFitDoesNotScroll() {
        XCTAssertFalse(plan(text: 400, available: 400).isOverflowing)
        XCTAssertTrue(plan(text: 400.5, available: 400).isOverflowing)
    }

    /// impl: CTRL-001 rule 17 — one loop is the name plus the gap, not the name
    /// plus the viewport: the second copy has to arrive exactly where the first
    /// one started, or the loop visibly jumps once per cycle.
    func testOneLoopIsTheNamePlusTheGap() {
        let long = plan(text: 900, available: 300)
        XCTAssertTrue(long.isOverflowing)
        XCTAssertTrue(long.isScrolling)
        XCTAssertEqual(long.period, 900 + 48)
        XCTAssertEqual(long.duration, Double(948 / 30), accuracy: 0.0001,
                       "at 30 pt/s a 948 pt loop takes 31.6 s")
    }

    /// Twice the text, twice the time: the speed is constant, not the duration.
    func testSpeedIsConstantSoDurationFollowsLength() {
        let short = plan(text: 600, available: 300)
        let long = plan(text: 1_200 + 48, available: 300)
        XCTAssertEqual(long.duration / short.duration, 2, accuracy: 0.01)
    }

    /// impl: CTRL-001 rule 10 — at 320 pt the space left of the `✕` can collapse
    /// to nothing. Scrolling inside a viewport nobody can see is work with no
    /// output, and a zero or negative width must not produce one.
    func testNoRoomMeansNoAnimationRatherThanADivisionByZero() {
        for available in [CGFloat(0), -1, -320] {
            let none = plan(text: 900, available: available)
            XCTAssertFalse(none.isScrolling, "available \(available) must not scroll")
            XCTAssertEqual(none.duration, 0)
        }
    }

    /// A layout pass can hand over a `.nan` or `.infinity` width before the
    /// first real one; `CABasicAnimation` takes those without complaint and
    /// never fires again.
    func testNonFiniteMeasurementsProduceNoAnimation() {
        XCTAssertFalse(plan(text: .nan, available: 300).isScrolling)
        XCTAssertFalse(plan(text: .infinity, available: 300).isScrolling)
        XCTAssertFalse(plan(text: 900, available: .nan).isScrolling)
    }

    /// A zero or negative speed would mean an infinite duration — a loop that
    /// never completes reads as a frozen label, not as a slow one.
    func testAnUnusableSpeedDoesNotScroll() {
        XCTAssertFalse(MarqueePlan(textWidth: 900, availableWidth: 300, gap: 48, speed: 0)
            .isScrolling)
        XCTAssertFalse(MarqueePlan(textWidth: 900, availableWidth: 300, gap: 48, speed: -30)
            .isScrolling)
    }

    /// impl: CTRL-001 rule 18 — the HUD hides by fading itself to alpha 0, not
    /// by leaving the hierarchy, so "overflowing" and "scrolling" are two
    /// different questions and only the second one depends on visibility.
    func testVisibilityDecidesScrollingSeparatelyFromOverflow() {
        let hidden = MarqueePlan(textWidth: 900, availableWidth: 300, gap: gap, speed: speed,
                                 isVisible: false)
        XCTAssertTrue(hidden.isOverflowing, "the name is still too long while the HUD is hidden")
        XCTAssertFalse(hidden.isScrolling, "but nothing animates behind a hidden HUD")
        XCTAssertEqual(hidden.period, 900 + 48, "and the geometry is unchanged, so showing the "
                       + "HUD again needs no re-measurement")
    }
}
