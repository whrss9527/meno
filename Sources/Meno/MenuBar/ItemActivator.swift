import AppKit
import MenoCore

/// Opens menu bar items on behalf of the Shelf, Quick Open and hotkeys.
@MainActor
final class ItemActivator {
    unowned let model: AppModel
    /// When Meno last clicked an item itself, which is not a click of the
    /// person's to count.
    private var lastClick: Date?
    private var opening: Set<MenuItemKey> = []

    /// Whether Meno clicked an item a moment ago.
    var clickedRecently: Bool {
        lastClick.map { Date().timeIntervalSince($0) < 1 } ?? false
    }

    init(model: AppModel) {
        self.model = model
    }

    /// Opens an item's menu, revealing its section first if necessary.
    func open(_ item: MenuBarItem, click: ClickKind = .primary, source: UsageSource) async {
        guard model.permissions.accessibility else {
            model.toasts.show(String(localized: "Meno needs Accessibility access to open items."), symbol: "hand.raised.fill")
            return
        }
        guard opening.insert(item.key).inserted else { return }
        defer { opening.remove(item.key) }
        var target = model.inventory.item(for: item.key)
        if target?.element == nil {
            await model.inventory.refresh()
            target = model.inventory.item(for: item.key)
        }
        guard var target, var element = target.element else {
            model.toasts.show(String(localized: "The item is no longer in the menu bar."), symbol: "exclamationmark.triangle.fill")
            return
        }
        guard !Task.isCancelled else { return }
        // The section the activation reveal shows, once one started.
        var revealed: ItemSection?
        var watchesMenu = false
        defer {
            if revealed != nil, !watchesMenu { model.reveal.endActivation() }
        }
        var isReachable = true
        if needsReveal(target.section) {
            revealed = reveal(target.section, beyond: revealed)
            // A hidden status item can report success without showing its
            // menu, so wait until macOS has laid it out on screen.
            isReachable = await reachableFrame(of: element) != nil
        }
        guard !Task.isCancelled else { return }
        let action = click == .secondary ? AX.Action.showMenu : AX.Action.press
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var result = await press(action, on: element)
        if result == .invalidUIElement, !Task.isCancelled {
            await model.inventory.refresh()
            guard let current = model.inventory.item(for: item.key), let currentElement = current.element else {
                model.toasts.show(String(localized: "The item is no longer in the menu bar."), symbol: "exclamationmark.triangle.fill")
                return
            }
            target = current
            element = currentElement
            // The new element may sit in another section.
            if needsReveal(target.section) { revealed = reveal(target.section, beyond: revealed) }
            if revealed != nil { isReachable = await reachableFrame(of: element) != nil }
            guard !Task.isCancelled else { return }
            result = await press(action, on: element)
        }
        var opened = result == .success || result == .cannotComplete
        if opened, !isReachable {
            opened = await showsInterface(of: target.pid, frontmostBefore: frontmost)
        }
        if !opened, !Task.isCancelled {
            revealed = reveal(target.section, beyond: revealed)
            if let frame = await reachableFrame(of: element), !Task.isCancelled {
                lastClick = Date()
                opened = EventSynthesizer.click(at: CGPoint(x: frame.midX, y: frame.midY), secondary: click == .secondary)
            }
        }
        if opened {
            model.recordItemUse(target, source: source)
            model.changes.markSeen([target.key])
            if revealed != nil {
                model.reveal.endActivation(watching: target.pid)
            } else {
                model.reveal.holdUntilMenuCloses(ownedBy: target.pid)
            }
            watchesMenu = true
        } else if !Task.isCancelled {
            model.toasts.show(String(localized: "\(item.displayName) could not be opened."), symbol: "exclamationmark.triangle.fill")
        }
    }

    private func needsReveal(_ section: ItemSection) -> Bool {
        section != .visible || model.isZenActive
    }

    /// Starts the activation reveal for `section`, or widens one that shows
    /// less, and returns the section the reveal shows now.
    private func reveal(_ section: ItemSection, beyond revealed: ItemSection?) -> ItemSection {
        guard let revealed else {
            model.reveal.revealForActivation(of: section)
            return section
        }
        let order = ItemSection.allCases
        guard let wanted = order.firstIndex(of: section), let shown = order.firstIndex(of: revealed),
              wanted > shown else { return revealed }
        model.reveal.extendActivation(to: section)
        return section
    }

    /// Whether the item's app showed a menu, popover or window after a press
    /// that reported success. The popup can appear a moment after the press
    /// returns, and an app that was already in front proves nothing.
    private func showsInterface(of pid: pid_t, frontmostBefore: pid_t?) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(500))
        while true {
            if WindowCapture.hasOpenPopup(ownedBy: pid, menuBarStrips: ScreenGeometry.menuBarStrips) { return true }
            if frontmostBefore != pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return true }
            guard !Task.isCancelled, clock.now < deadline else { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func press(_ action: String, on element: AXUIElement) async -> AXError {
        model.reveal.hold()
        defer { model.reveal.release() }
        return await AX.perform(action, on: element)
    }

    private func reachableFrame(of element: AXUIElement) async -> CGRect? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(900))
        while !Task.isCancelled, clock.now < deadline {
            // No cached frame when the read fails: after expanding, another
            // item may sit at the old position.
            if let frame = await MenuBarScanner.frame(of: element), frame.width > 0, frame.height > 0 {
                let point = CGPoint(x: frame.midX, y: frame.midY)
                if !Task.isCancelled, ScreenGeometry.isReachable(point),
                   model.statusBar.screen.map({ ScreenGeometry.showsMenuBar(on: $0) }) ?? true {
                    return frame
                }
            }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        return nil
    }
}
