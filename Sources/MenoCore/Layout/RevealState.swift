import Foundation

public enum SectionVisibility: Equatable, Sendable {
    case collapsed
    case revealed
    case revealedAll
}

/// State shared by rules, item activation and nested layout sessions.
/// The coordinator performs system effects after these pure transitions.
public struct RevealState: Equatable, Sendable {
    public private(set) var visibility: SectionVisibility
    public private(set) var holds = 0
    public private(set) var zenLifts = 0
    public private(set) var layoutSessions = 0
    public private(set) var activations = 0
    private var visibilityBeforeLayout: SectionVisibility = .collapsed
    private var visibilityBeforeActivation: SectionVisibility?
    /// What the last activation had to restore when another hold was still
    /// active; ``release()`` hands it over once the holds end.
    private var restoreAfterHolds: SectionVisibility?

    public init(visibility: SectionVisibility = .collapsed) { self.visibility = visibility }

    public mutating func reveal(all: Bool, userInitiated: Bool = false) {
        visibility = Self.revealing(visibility, all: all)
        if userInitiated {
            // The saved visibility follows the same rule, so showing Hidden
            // during a move or an activation keeps Show All.
            if layoutSessions > 0 { visibilityBeforeLayout = Self.revealing(visibilityBeforeLayout, all: all) }
            if activations > 0 { visibilityBeforeActivation = Self.revealing(visibilityBeforeActivation ?? .collapsed, all: all) }
            if let restore = restoreAfterHolds { restoreAfterHolds = Self.revealing(restore, all: all) }
        }
    }

    private static func revealing(_ visibility: SectionVisibility, all: Bool) -> SectionVisibility {
        all || visibility == .revealedAll ? .revealedAll : .revealed
    }

    /// A collapse requested during a move is applied once the last session ends.
    @discardableResult
    public mutating func collapse() -> Bool {
        if layoutSessions > 0 {
            visibilityBeforeLayout = .collapsed
            return false
        }
        visibility = .collapsed
        restoreAfterHolds = nil
        return true
    }

    public mutating func hold() { holds += 1 }

    /// Ends a hold. The last one returns what an activation that ended
    /// during the hold had to restore.
    @discardableResult
    public mutating func release() -> SectionVisibility? {
        holds = max(holds - 1, 0)
        guard holds == 0, activations == 0, layoutSessions == 0, let restore = restoreAfterHolds else { return nil }
        restoreAfterHolds = nil
        return restore
    }

    public mutating func beginActivation() {
        if activations == 0 {
            // A restore still waiting for holds to end stays the target.
            visibilityBeforeActivation = restoreAfterHolds ?? visibility
            restoreAfterHolds = nil
        }
        activations += 1
        hold()
        zenLifts += 1
    }

    /// The final activation's previous visibility, when no other hold
    /// remains; otherwise ``release()`` returns it later.
    public mutating func endActivation() -> SectionVisibility? {
        guard activations > 0 else { return nil }
        activations -= 1
        zenLifts = max(zenLifts - 1, 0)
        holds = max(holds - 1, 0)
        guard activations == 0 else { return nil }
        let restore = visibilityBeforeActivation
        visibilityBeforeActivation = nil
        guard holds > 0 else { return restore }
        restoreAfterHolds = restore
        return nil
    }

    /// Only the outermost session owns a hold and a Zen lift.
    public mutating func beginLayoutSession() -> Bool {
        layoutSessions += 1
        guard layoutSessions == 1 else { return false }
        visibilityBeforeLayout = visibility
        hold()
        zenLifts += 1
        return true
    }

    public enum LayoutEnd: Equatable, Sendable {
        case held
        case restore(SectionVisibility)
    }

    /// Nil means a nested or unmatched end, with no system effects to perform.
    public mutating func endLayoutSession() -> LayoutEnd? {
        guard layoutSessions > 0 else { return nil }
        layoutSessions -= 1
        guard layoutSessions == 0 else { return nil }
        zenLifts = max(zenLifts - 1, 0)
        holds = max(holds - 1, 0)
        if holds > 0 {
            if activations > 0, visibilityBeforeLayout == .collapsed { visibilityBeforeActivation = .collapsed }
            if activations == 0, visibilityBeforeLayout == .revealed { visibility = .revealed }
            return .held
        }
        // The session's own restore replaces one an activation left.
        restoreAfterHolds = nil
        if visibilityBeforeLayout == .revealed { visibility = .revealed }
        return .restore(visibilityBeforeLayout)
    }

    public func barState(zenActive: Bool) -> BarState {
        let zen = zenActive && zenLifts == 0
        return BarState(hiddenCollapsed: zen || visibility == .collapsed,
                        stashCollapsed: zen || visibility != .revealedAll, zen: zen)
    }
}
