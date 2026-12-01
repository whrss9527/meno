import XCTest
@testable import MenoCore

final class RevealStateTests: XCTestCase {
    func testNestedLayoutsRestoreEachInitialVisibility() {
        for initial in [SectionVisibility.collapsed, .revealed, .revealedAll] {
            var state = RevealState(visibility: initial)
            XCTAssertTrue(state.beginLayoutSession())
            state.reveal(all: true)
            XCTAssertFalse(state.beginLayoutSession())
            XCTAssertEqual(state.holds, 1)
            XCTAssertEqual(state.zenLifts, 1)
            XCTAssertNil(state.endLayoutSession())
            XCTAssertEqual(state.endLayoutSession(), .restore(initial))
            XCTAssertEqual(state.holds, 0)
            XCTAssertEqual(state.zenLifts, 0)
            XCTAssertNil(state.endLayoutSession())
        }
    }

    func testDeferredCollapseOverridesLayoutSnapshot() {
        var state = RevealState(visibility: .revealed)
        XCTAssertTrue(state.beginLayoutSession())
        state.reveal(all: true)
        XCTAssertFalse(state.collapse())
        XCTAssertEqual(state.visibility, .revealedAll)
        XCTAssertEqual(state.endLayoutSession(), .restore(.collapsed))
        XCTAssertTrue(state.collapse())
        XCTAssertEqual(state.visibility, .collapsed)
    }

    func testActivationFinishingAfterLayoutRestoresCollapsed() {
        var state = RevealState()
        XCTAssertTrue(state.beginLayoutSession())
        state.reveal(all: true)
        state.beginActivation()
        XCTAssertEqual(state.endLayoutSession(), .held)
        XCTAssertEqual(state.endActivation(), .collapsed)
        XCTAssertEqual(state.holds, 0)
        XCTAssertEqual(state.zenLifts, 0)
    }

    func testOverlappingActivationsKeepFirstSnapshotAndRuleHold() {
        var state = RevealState()
        state.beginActivation()
        state.reveal(all: false)
        state.beginActivation()
        XCTAssertNil(state.endActivation())
        XCTAssertEqual(state.endActivation(), .collapsed)
        state.hold()
        XCTAssertNil(state.endActivation())
        XCTAssertEqual(state.holds, 1)
        state.beginActivation()
        XCTAssertNil(state.endActivation())
        XCTAssertEqual(state.holds, 1)
        state.release()
        state.release()
        XCTAssertEqual(state.holds, 0)
    }

    func testZenVisibilityAndTemporaryLift() {
        var state = RevealState(visibility: .revealedAll)
        XCTAssertEqual(state.barState(zenActive: true), BarState(hiddenCollapsed: true, stashCollapsed: true, zen: true))
        state.beginActivation()
        XCTAssertEqual(state.barState(zenActive: true), BarState())
        _ = state.endActivation()
        XCTAssertTrue(state.barState(zenActive: true).zen)
        state.reveal(all: false)
        XCTAssertEqual(state.visibility, .revealedAll)
    }

    func testUserRevealWhileRestoringIsNotUndoneWhenTheMoveFinishes() {
        for all in [false, true] {
            var state = RevealState()
            _ = state.beginLayoutSession()
            state.reveal(all: true)
            state.reveal(all: all, userInitiated: true)
            let expected: SectionVisibility = all ? .revealedAll : .revealed
            XCTAssertEqual(state.endLayoutSession(), .restore(expected))
            XCTAssertEqual(state.visibility, expected)
            XCTAssertFalse(state.barState(zenActive: false).hiddenCollapsed)
        }
    }

    func testAnActivationThatEndsDuringAHoldRestoresWhenTheHoldEnds() {
        // A visible item's menu holds the menu bar while a hidden item opens.
        var state = RevealState()
        state.hold()
        state.beginActivation()
        state.reveal(all: false)
        XCTAssertNil(state.endActivation())
        XCTAssertEqual(state.release(), .collapsed)
        XCTAssertNil(state.release())

        // A new activation meanwhile keeps the first target.
        state = RevealState()
        state.hold()
        state.beginActivation()
        state.reveal(all: false)
        _ = state.endActivation()
        state.beginActivation()
        state.reveal(all: true)
        XCTAssertNil(state.release())
        XCTAssertEqual(state.endActivation(), .collapsed)

        // The person showing items, or folding them, decides instead.
        state = RevealState()
        state.hold()
        state.beginActivation()
        state.reveal(all: false)
        _ = state.endActivation()
        state.reveal(all: false, userInitiated: true)
        XCTAssertEqual(state.release(), .revealed)
        state = RevealState()
        state.hold()
        state.beginActivation()
        state.reveal(all: false)
        _ = state.endActivation()
        state.collapse()
        XCTAssertNil(state.release())
    }

    func testShowingHiddenDuringAMoveKeepsShowAll() {
        var state = RevealState(visibility: .revealedAll)
        _ = state.beginLayoutSession()
        state.reveal(all: false, userInitiated: true)
        XCTAssertEqual(state.endLayoutSession(), .restore(.revealedAll))
        XCTAssertEqual(state.visibility, .revealedAll)
        state.beginActivation()
        state.reveal(all: false, userInitiated: true)
        XCTAssertEqual(state.endActivation(), .revealedAll)
    }

    func testUserRevealOverridesTheActivationSnapshotToo() {
        var state = RevealState()
        state.beginActivation()
        state.reveal(all: false)
        state.reveal(all: true, userInitiated: true)
        XCTAssertEqual(state.endActivation(), .revealedAll)
    }
}
