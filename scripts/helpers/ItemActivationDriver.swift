import AppKit
import MenoCore

// Stands in for Accessibility and frame reads so the production activation
// flow runs without sending events to other apps.
@MainActor
enum AX {
    enum Action {
        static let press = "AXPress"
        static let showMenu = "AXShowMenu"
    }
    static var results: [AXError] = []
    static var elements: [AXUIElement] = []
    static var actions: [String] = []
    static var frameReads: [Int] = []
    static var pauses = false
    static var pending: CheckedContinuation<Void, Never>?

    static func perform(_ action: String, on element: AXUIElement) async -> AXError {
        elements.append(element)
        actions.append(action)
        frameReads.append(MenuBarScanner.calls)
        if pauses {
            pauses = false
            await withCheckedContinuation { pending = $0 }
        }
        return results.isEmpty ? .actionUnsupported : results.removeFirst()
    }
}

@MainActor
enum MenuBarScanner {
    static var frames: [CGRect?] = []
    static var calls = 0
    static func frame(of element: AXUIElement) async -> CGRect? {
        calls += 1
        return frames.isEmpty ? nil : frames.removeFirst()
    }
}

@MainActor
enum ScreenGeometry {
    static let menuBarStrips: [CGRect] = []
    static func isReachable(_ point: CGPoint) -> Bool { point.x >= 0 && point.x < 1920 }
    static func showsMenuBar(on screen: NSScreen) -> Bool { true }
}

@MainActor
enum WindowCapture {
    static var popupIsOpen = false
    /// The popup appears from this many checks on, like a popover that
    /// shows a moment after the press returns.
    static var popupAfterChecks: Int?
    static var popupChecks = 0
    static func hasOpenPopup(ownedBy pid: pid_t, menuBarStrips: [CGRect]) -> Bool {
        popupChecks += 1
        if let popupAfterChecks, popupChecks >= popupAfterChecks { return true }
        return popupIsOpen
    }
}

@MainActor
enum EventSynthesizer {
    static var clicks: [(CGPoint, Bool)] = []
    static func click(at point: CGPoint, secondary: Bool) -> Bool {
        clicks.append((point, secondary))
        return true
    }
}

struct MenuBarItem {
    var key = MenuItemKey(owner: "activation.test", token: "solo")
    var element: AXUIElement?
    var section: ItemSection = .hidden
    var displayName = "Test"
    var pid: pid_t = 42
}

@MainActor
final class AppModel {
    final class Permissions { var accessibility = true }
    final class Inventory {
        var current: MenuBarItem?
        var refreshed: MenuBarItem?
        var refreshes = 0
        func item(for key: MenuItemKey) -> MenuBarItem? { current?.key == key ? current : nil }
        func refresh() async {
            refreshes += 1
            current = refreshed
        }
    }
    final class StatusBar { var screen: NSScreen? }
    final class Toasts {
        var messages: [String] = []
        func show(_ message: String, symbol: String) { messages.append(message) }
    }
    final class Changes {
        var seen: [MenuItemKey] = []
        func markSeen(_ keys: [MenuItemKey]) { seen += keys }
    }
    final class Reveal {
        var state = RevealState()
        var expansions = 0
        var watches = 0
        var failures = 0
        func hold() { state.hold() }
        func release() { state.release() }
        func revealForActivation(of section: ItemSection) {
            expansions += 1
            state.beginActivation()
            state.reveal(all: section == .stash)
        }
        var extensions: [ItemSection] = []
        func extendActivation(to section: ItemSection) {
            extensions.append(section)
            state.reveal(all: section == .stash)
        }
        func holdUntilMenuCloses(ownedBy pid: pid_t) {
            hold()
            watches += 1
        }
        func endActivation(watching pid: pid_t) { watches += 1 }
        func endActivation() {
            failures += 1
            if state.endActivation() == .collapsed { state.collapse() }
        }
    }
    let permissions = Permissions()
    let inventory = Inventory()
    let reveal = Reveal()
    let statusBar = StatusBar()
    let toasts = Toasts()
    let changes = Changes()
    var uses = 0
    var isZenActive = false
    func recordItemUse(_ item: MenuBarItem, source: UsageSource) { uses += 1 }
}

@main
enum ItemActivationDriver {
    @MainActor
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    @MainActor
    static func fixture() -> (AppModel, ItemActivator, MenuBarItem) {
        AX.results = []
        AX.elements = []
        AX.actions = []
        AX.frameReads = []
        AX.pauses = false
        AX.pending = nil
        MenuBarScanner.frames = []
        MenuBarScanner.calls = 0
        EventSynthesizer.clicks = []
        WindowCapture.popupIsOpen = false
        WindowCapture.popupAfterChecks = nil
        WindowCapture.popupChecks = 0
        let model = AppModel()
        let item = MenuBarItem(element: AXUIElementCreateApplication(42), section: .visible)
        model.inventory.current = item
        return (model, ItemActivator(model: model), item)
    }

    @MainActor
    static func main() async {
        for result in [AXError.success, .cannotComplete] {
            let (model, activator, item) = fixture()
            AX.results = [result]
            await activator.open(item, source: .shelf)
            check(model.reveal.expansions == 0, "An AX-opened item expanded the menu bar")
            check(model.uses == 1 && model.changes.seen == [item.key], "Successful use was not recorded")
            check(MenuBarScanner.calls == 0 && EventSynthesizer.clicks.isEmpty, "Direct open waited for or clicked coordinates")
            check(model.reveal.state.holds == 1 && model.reveal.watches == 1, "Open menu lost its hold")
            model.reveal.release()
        }
        do {
            let (model, activator, original) = fixture()
            var item = original
            item.section = .hidden
            model.inventory.current = item
            AX.results = [.success]
            MenuBarScanner.frames = [CGRect(x: -200, y: 0, width: 24, height: 24),
                                     CGRect(x: 400, y: 0, width: 24, height: 24)]
            await activator.open(item, source: .shelf)
            check(AX.frameReads == [2] && model.reveal.expansions == 1,
                  "Hidden native item was pressed before it returned on screen")
            check(model.uses == 1 && model.reveal.watches == 1, "Hidden item did not finish its activation")
        }
        for popupIsOpen in [false, true] {
            let (model, activator, original) = fixture()
            var item = original
            item.section = .stash
            model.inventory.current = item
            AX.results = [.success]
            WindowCapture.popupIsOpen = popupIsOpen
            await activator.open(item, source: .shelf)
            check(model.uses == (popupIsOpen ? 1 : 0), "Off-screen success was trusted without visible UI")
            check(EventSynthesizer.clicks.isEmpty, "Off-screen item clicked another location")
            if !popupIsOpen { check(model.reveal.state.holds == 0, "Unconfirmed open retained its hold") }
        }
        do {
            let (model, activator, item) = fixture()
            MenuBarScanner.frames = [CGRect(x: -200, y: 0, width: 24, height: 24),
                                     CGRect(x: 400, y: 0, width: 24, height: 24)]
            await activator.open(item, click: .secondary, source: .shelf)
            check(AX.actions == [AX.Action.showMenu], "Secondary open used the primary AX action")
            check(EventSynthesizer.clicks.count == 1 && EventSynthesizer.clicks[0].0.x == 412
                  && EventSynthesizer.clicks[0].1, "Fallback did not use the fresh reachable position")
            check(model.reveal.expansions == 1 && model.reveal.watches == 1 && model.uses == 1, "Fallback lifecycle failed")
        }
        do {
            let (model, activator, item) = fixture()
            await activator.open(item, source: .shelf)
            check(EventSynthesizer.clicks.isEmpty, "An unreadable element clicked an old position")
            check(model.reveal.failures == 1 && model.reveal.watches == 0
                  && model.reveal.state.holds == 0 && model.reveal.state.visibility == .collapsed,
                  "Failed open retained its activation")
            check(model.uses == 0 && model.changes.seen.isEmpty, "Failed open counted as use or seen")
        }
        do {
            let (model, activator, item) = fixture()
            MenuBarScanner.frames = [CGRect(x: 200, y: 0, width: 0, height: 24),
                                     CGRect(x: 500, y: 0, width: 24, height: 24)]
            await activator.open(item, source: .shelf)
            check(EventSynthesizer.clicks.count == 1 && EventSynthesizer.clicks[0].0.x == 512,
                  "A zero-width placeholder was clicked")
            check(model.uses == 1, "Reachable item was not opened")
        }
        do {
            let (model, activator, item) = fixture()
            var current = item
            current.element = AXUIElementCreateApplication(43)
            model.inventory.current = current
            AX.results = [.success]
            await activator.open(item, source: .shelf)
            check(CFEqual(AX.elements[0], current.element!), "Stale view's element was used")
        }
        do {
            let (model, activator, item) = fixture()
            var replacement = item
            replacement.element = AXUIElementCreateApplication(44)
            model.inventory.refreshed = replacement
            AX.results = [.invalidUIElement, .success]
            await activator.open(item, source: .shelf)
            check(model.inventory.refreshes == 1 && AX.elements.count == 2
                  && CFEqual(AX.elements[1], replacement.element!), "Invalid element was not refreshed and retried")
            check(model.reveal.expansions == 0 && model.uses == 1, "Replacement opened through a coordinate fallback")
        }
        do {
            let (model, activator, item) = fixture()
            AX.results = [.invalidUIElement]
            MenuBarScanner.frames = [CGRect(x: 700, y: 0, width: 24, height: 24)]
            await activator.open(item, source: .shelf)
            check(EventSynthesizer.clicks.isEmpty && model.reveal.expansions == 0,
                  "Removed element clicked its former location")
            check(model.uses == 0 && model.toasts.messages.count == 1, "Missing element did not report failure")
        }
        do {
            let (model, activator, item) = fixture()
            model.inventory.current = nil
            await activator.open(item, source: .shelf)
            check(AX.elements.isEmpty && model.inventory.refreshes == 1 && model.toasts.messages.count == 1,
                  "Missing inventory item was not refreshed or reported")
        }
        do {
            let (model, activator, original) = fixture()
            var item = original
            item.section = .stash
            model.inventory.current = item
            AX.results = [.success]
            WindowCapture.popupAfterChecks = 3
            await activator.open(item, source: .shelf)
            check(model.uses == 1 && model.toasts.messages.isEmpty && EventSynthesizer.clicks.isEmpty,
                  "A popover that appeared just after the press was reported as a failure")
            check(model.reveal.watches == 1 && model.reveal.failures == 0, "Late popup did not keep its activation")
        }
        do {
            let (model, activator, original) = fixture()
            var item = original
            item.section = .stash
            item.pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 42
            model.inventory.current = item
            AX.results = [.success]
            await activator.open(item, source: .shelf)
            check(model.uses == 0 && model.toasts.messages.count == 1 && model.reveal.state.holds == 0,
                  "An app that was already in front counted as an opened item")
        }
        do {
            let (model, activator, item) = fixture()
            var moved = item
            moved.section = .stash
            moved.element = AXUIElementCreateApplication(45)
            model.inventory.refreshed = moved
            AX.results = [.invalidUIElement, .success]
            MenuBarScanner.frames = [CGRect(x: 600, y: 0, width: 24, height: 24)]
            await activator.open(item, source: .shelf)
            check(model.reveal.expansions == 1 && model.reveal.state.visibility == .revealedAll
                  && CFEqual(AX.elements[1], moved.element!), "A replacement in the Stash was pressed without showing it")
            check(model.uses == 1 && model.reveal.watches == 1, "Moved replacement did not finish its activation")
        }
        do {
            let (model, activator, original) = fixture()
            var item = original
            item.section = .hidden
            model.inventory.current = item
            var moved = item
            moved.section = .stash
            moved.element = AXUIElementCreateApplication(46)
            model.inventory.refreshed = moved
            AX.results = [.invalidUIElement, .success]
            MenuBarScanner.frames = [CGRect(x: 600, y: 0, width: 24, height: 24),
                                     CGRect(x: 640, y: 0, width: 24, height: 24)]
            await activator.open(item, source: .shelf)
            check(model.reveal.expansions == 1 && model.reveal.extensions == [.stash]
                  && model.reveal.state.visibility == .revealedAll && model.reveal.state.activations == 1,
                  "The Hidden reveal was not widened once for a replacement in the Stash")
            check(model.uses == 1, "Widened replacement was not opened")
        }
        for cancel in [false, true] {
            let (model, activator, item) = fixture()
            AX.pauses = true
            AX.results = [cancel ? .actionUnsupported : .success]
            let task = Task { await activator.open(item, source: .shelf) }
            while AX.pending == nil { await Task.yield() }
            await activator.open(item, source: .shelf)
            check(AX.elements.count == 1, "Rapid repeated opens ran concurrently")
            if cancel { task.cancel() }
            AX.pending?.resume()
            AX.pending = nil
            await task.value
            check(model.reveal.expansions == 0, "Cancelled or duplicate action expanded the menu bar")
            if cancel { check(model.reveal.state.holds == 0 && model.uses == 0, "Cancelled action leaked a hold") }
        }
        print("Item activation: 18 production-flow checks passed without external mouse or AX events")
    }
}
