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
        var activationStarted = false
        var watchesMenu = false
        defer {
            if activationStarted, !watchesMenu { model.reveal.endActivation() }
        }
        var isReachable = true
        if target.section != .visible || model.isZenActive {
            model.reveal.revealForActivation(of: target.section)
            activationStarted = true
            // A hidden status item can report success without showing its
            // menu, so wait until macOS has laid it out on screen.
            isReachable = await reachableFrame(of: element) != nil
        }
        guard !Task.isCancelled else { return }
        let action = click == .secondary ? AX.Action.showMenu : AX.Action.press
        var result = await press(action, on: element)
        if result == .invalidUIElement, !Task.isCancelled {
            await model.inventory.refresh()
            guard let current = model.inventory.item(for: item.key), let currentElement = current.element else {
                model.toasts.show(String(localized: "The item is no longer in the menu bar."), symbol: "exclamationmark.triangle.fill")
                return
            }
            target = current
            element = currentElement
            if activationStarted { isReachable = await reachableFrame(of: element) != nil }
            guard !Task.isCancelled else { return }
            result = await press(action, on: element)
        }
        var opened = result == .success || result == .cannotComplete
        if opened, !isReachable {
            opened = WindowCapture.hasOpenPopup(ownedBy: target.pid, menuBarStrips: ScreenGeometry.menuBarStrips)
                || NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
        }
        if !opened, !Task.isCancelled {
            if !activationStarted {
                model.reveal.revealForActivation(of: target.section)
                activationStarted = true
            }
            if let frame = await reachableFrame(of: element), !Task.isCancelled {
                lastClick = Date()
                opened = EventSynthesizer.click(at: CGPoint(x: frame.midX, y: frame.midY), secondary: click == .secondary)
            }
        }
        if opened {
            model.recordItemUse(target, source: source)
            model.changes.markSeen([target.key])
            if activationStarted {
                model.reveal.endActivation(watching: target.pid)
            } else {
                model.reveal.holdUntilMenuCloses(ownedBy: target.pid)
            }
            watchesMenu = true
        } else if !Task.isCancelled {
            model.toasts.show(String(localized: "\(item.displayName) could not be opened."), symbol: "exclamationmark.triangle.fill")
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
