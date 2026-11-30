import AppKit
import Combine
import MenoCore
import SwiftUI

/// The Shelf: a glass bar below the menu bar that shows hidden items.
/// Useful when items do not fit next to the camera housing, or when the
/// menu bar should never expand.
@MainActor
final class ShelfController: ObservableObject {
    unowned let model: AppModel

    @Published private(set) var isVisible = false
    @Published private(set) var includesStash = false
    /// The group whose items the Shelf shows, or `nil` for hidden items.
    @Published private(set) var groupID: UUID?
    @Published var hoveredKey: MenuItemKey?
    /// The item picked with the arrow keys, when the Shelf was opened with
    /// a hotkey.
    @Published private(set) var keyboardSelection: MenuItemKey?
    /// What was typed to pick an item by name, and when last.
    private var typed = ""
    private var lastTyped = Date.distantPast
    /// How wide a row of items may be before the Shelf wraps it, so the
    /// Shelf always fits on its screen.
    @Published private(set) var maxContentWidth: CGFloat = 1200

    private var panel: FloatingPanel?
    private var presentedTrigger: RevealTrigger?
    private var hideTask: Task<Void, Never>?
    /// Set by ``hide(after:)``, as for changed items; cleared when the Shelf
    /// opens again.
    private var requestedHideDelay: TimeInterval?
    private var pointerExitTask: Task<Void, Never>?
    private var layoutTask: Task<Void, Never>?
    private var pointerVisited = false
    private var openMenus = 0
    private var hostingView: NSHostingView<ShelfView>?
    /// Where the pointer was when the Shelf opened.
    private var pointerAnchor: CGFloat?
    private var subscriptions: Set<AnyCancellable> = []
    private let pointerLocation: () -> NSPoint
    private let menuIsOpen: () -> Bool
    private lazy var outsideClickMonitor = GlobalEventMonitor(mask: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
        self?.clickedOutside(event)
    }
    private lazy var localMouseMonitor = LocalEventMonitor(mask: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved]) { [weak self] event in
        guard let self else { return false }
        if event.type == .mouseMoved { self.pointerMoved() }
        else if event.window !== self.panel {
            self.clickedOutside(event)
        }
        return false
    }
    private lazy var pointerMonitor = GlobalEventMonitor(mask: [.mouseMoved]) { [weak self] _ in
        self?.pointerMoved()
    }
    private lazy var externalKeyMonitor = GlobalEventMonitor(mask: [.keyDown]) { [weak self] event in
        self?.handleExternalKey(event)
    }
    private lazy var keyMonitor = LocalEventMonitor(mask: [.keyDown]) { [weak self] event in
        guard let self else { return false }
        if event.window !== self.panel {
            self.handleExternalKey(event)
            return false
        }
        return self.handleKey(event)
    }

    init(model: AppModel, pointerLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation },
         menuIsOpen: @escaping () -> Bool = { WindowCapture.anyMenuOpen() }) {
        self.model = model
        self.pointerLocation = pointerLocation
        self.menuIsOpen = menuIsOpen
    }

    /// The items in the order the Shelf shows them.
    var shownItems: [MenuBarItem] {
        if let groupID {
            let group = model.settings.groups.first { $0.id == groupID }
            return (group?.items ?? []).compactMap { model.inventory.item(for: $0) }.filter { $0.kind != .marker }
        }
        let hidden = crowdedItems + openableItems(in: .hidden)
        guard includesStash, model.settings.general.stashEnabled else { return hidden }
        return hidden + openableItems(in: .stash)
    }

    /// The items of a section that can be opened, which leaves out markers.
    func openableItems(in section: ItemSection) -> [MenuBarItem] {
        model.inventory.items(in: section).filter { $0.kind != .marker }
    }

    /// Visible items that macOS could not fit into the menu bar. They sit
    /// behind the camera housing or off the screen, where they cannot be
    /// clicked, so the Shelf offers them first.
    var crowdedItems: [MenuBarItem] {
        guard model.inventory.framesAreReliable, !model.isZenActive else { return [] }
        return model.inventory.items(in: .visible).filter { item in
            guard item.kind != .marker, item.frame.width > 0 else { return false }
            return !ScreenGeometry.isReachable(CGPoint(x: item.frame.midX, y: item.frame.midY))
        }
    }

    func toggle(trigger: RevealTrigger) {
        if isVisible {
            hide()
        } else {
            show(includeStash: false, trigger: trigger)
        }
    }

    func show(includeStash: Bool, trigger: RevealTrigger) {
        groupID = nil
        present(includeStash: includeStash || model.settings.shelf.includesStash, trigger: trigger, takesKeyboard: trigger == .hotkey)
    }

    /// Shows a group's items below its icon, or hides them again. Opened
    /// from the keyboard, the Shelf takes the arrow keys.
    func toggle(group id: UUID, trigger: RevealTrigger = .click, takesKeyboard: Bool = false) {
        if isVisible, groupID == id {
            hide()
        } else {
            groupID = id
            present(includeStash: false, trigger: trigger, takesKeyboard: takesKeyboard)
        }
    }

    private func present(includeStash: Bool, trigger: RevealTrigger, takesKeyboard: Bool) {
        hideTask?.cancel()
        hideTask = nil
        requestedHideDelay = nil
        model.quickOpen.hide()
        includesStash = includeStash
        presentedTrigger = trigger
        typed = ""
        lastTyped = .distantPast
        // Opened at the pointer, the Shelf stays where it opened while the
        // pointer moves to an item.
        pointerAnchor = pointerLocation().x
        if let screen = model.statusBar.screen ?? NSScreen.main {
            // The panel keeps 8 pt from the screen edges; the view adds
            // 24 pt of padding on each side.
            let width = max(screen.visibleFrame.width - 64, 200)
            if width != maxContentWidth { maxContentWidth = width }
        }
        let panel = self.panel ?? makePanel()
        // Opened from the keyboard, the Shelf takes the arrow keys.
        let usesKeyboard = takesKeyboard
        panel.allowsKey = usesKeyboard
        keyboardSelection = usesKeyboard ? shownItems.first?.key : nil
        isVisible = true
        layout()
        pointerVisited = pointerIsInside
        layoutTask?.cancel()
        layoutTask = Task { [weak self] in
            // SwiftUI measures the new content after this turn of the run
            // loop, and the panel no longer fades in over the first size.
            try? await Task.sleep(nanoseconds: 30_000_000)
            guard !Task.isCancelled else { return }
            self?.layout()
        }
        panel.alphaValue = 1
        if usesKeyboard {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        outsideClickMonitor.start()
        localMouseMonitor.start()
        pointerMonitor.start()
        externalKeyMonitor.start()
        keyMonitor.start()
        settingsChanged()
        model.recordReveal(trigger: trigger)
        Task { [weak self] in
            await self?.model.inventory.refresh()
            self?.model.images.refresh(for: self?.model.inventory.items ?? [], captureAllowed: self?.model.permissions.canCapture ?? false, renew: true)
        }
    }

    func settingsChanged() {
        pointerExitTask?.cancel()
        pointerExitTask = nil
        restartHideTimer()
    }

    /// Starts the hide timer over, keeping a time the opener asked for.
    private func restartHideTimer() {
        hideTask?.cancel()
        hideTask = nil
        guard isVisible else { return }
        if let requestedHideDelay {
            scheduleHide(after: requestedHideDelay)
        } else if model.settings.reveal.autoRehide || presentedTrigger == .hover {
            scheduleHide(after: max(model.settings.reveal.rehideDelay, 0.2))
        }
    }

    /// Hides the Shelf after a while, unless the pointer is on it then.
    /// The time holds for this presentation.
    func hide(after seconds: TimeInterval) {
        requestedHideDelay = seconds
        scheduleHide(after: seconds)
    }

    private func scheduleHide(after seconds: TimeInterval) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            while let self, self.isVisible, !Task.isCancelled {
                if self.pointerIsInside || self.openMenus > 0 || self.model.reveal.isHolding || self.menuIsOpen() {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    continue
                }
                self.hide()
                return
            }
        }
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        pointerExitTask?.cancel()
        pointerExitTask = nil
        layoutTask?.cancel()
        layoutTask = nil
        guard isVisible else { return }
        // Items the person had in front of them count as seen, unless the
        // Shelf only opened because they changed.
        if presentedTrigger != .change {
            model.changes.markSeen(shownItems.map(\.key))
        }
        isVisible = false
        hoveredKey = nil
        keyboardSelection = nil
        outsideClickMonitor.stop()
        localMouseMonitor.stop()
        pointerMonitor.stop()
        externalKeyMonitor.stop()
        keyMonitor.stop()
        panel?.orderOut(nil)
    }

    func open(_ item: MenuBarItem, secondary: Bool) {
        if model.settings.shelf.closesAfterAction {
            hide()
        }
        Task {
            await model.activator.open(item, click: secondary ? .secondary : .primary, source: .shelf)
        }
    }

    /// Escape closes the Shelf; while it has the keyboard, the arrow keys
    /// and Tab pick an item, typing the start of its name picks it too, and
    /// Return opens it (⌘Return for its secondary menu).
    private func handleKey(_ event: NSEvent) -> Bool {
        // Keys typed into Settings or Quick Open do not pick items here;
        // Escape there goes to handleExternalKey.
        guard isVisible, let panel, event.window === panel else { return false }
        guard openMenus == 0 else { return false }
        restartHideTimer()
        switch event.keyCode {
        case 0x35: // escape
            hide()
        case 0x7B, 0x7C: // left, right
            guard keyboardSelection != nil else { return false }
            moveSelection(by: event.keyCode == 0x7B ? -1 : 1)
        case 0x30: // tab
            guard keyboardSelection != nil else { return false }
            moveSelection(by: event.modifierFlags.contains(.shift) ? -1 : 1)
        case 0x24, 0x4C: // return, enter
            guard let key = keyboardSelection, let item = model.inventory.item(for: key) else { return false }
            open(item, secondary: event.modifierFlags.contains(.command))
        default:
            guard keyboardSelection != nil,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let characters = event.characters, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains)
            else { return false }
            let now = Date()
            typed = now.timeIntervalSince(lastTyped) > 1 ? characters : typed + characters
            lastTyped = now
            selectItem(startingWith: typed)
        }
        return true
    }

    /// Picks the first item whose name, app or pinyin starts with `text`,
    /// or else the one that matches it best.
    private func selectItem(startingWith text: String) {
        let items = shownItems
        let prefix = text.lowercased()
        let match = items.first { item in
            item.searchFields.contains { $0.lowercased().hasPrefix(prefix) }
        } ?? items
            .compactMap { item in FuzzyMatcher.bestScore(text, fields: item.searchFields).map { (item, $0) } }
            .max { $0.1 < $1.1 }?
            .0
        if let match {
            keyboardSelection = match.key
        } else {
            NSSound.beep()
        }
    }

    private func moveSelection(by delta: Int) {
        let items = shownItems
        guard !items.isEmpty else { return }
        let index = keyboardSelection.flatMap { key in items.firstIndex { $0.key == key } } ?? 0
        keyboardSelection = items[(index + delta + items.count) % items.count].key
    }

    func clickedOutside(_ event: NSEvent? = nil) {
        guard let panel, isVisible, openMenus == 0 else { return }
        let location = pointerLocation()
        let point = ScreenGeometry.quartzPoint(fromCocoa: location)
        let primary = event?.type != .rightMouseDown && event?.type != .otherMouseDown
            && event?.modifierFlags.contains(.control) != true
        // Menu bar buttons act on mouse up. Closing the Shelf on mouse down
        // would let the same click open it again.
        if primary {
            if model.statusBar.toggleFrame?.contains(point) == true { return }
            if model.settings.groups.contains(where: { model.statusBar.groupIconFrame($0.id)?.contains(location) == true }) { return }
            if model.settings.reveal.onEmptyAreaClick, model.statusBar.ownFrames.contains(where: { $0.contains(point) }) { return }
        }
        if !panel.frame.contains(location) {
            hide()
        }
    }

    func handleExternalKey(_ event: NSEvent) {
        guard isVisible, event.keyCode == 0x35, openMenus == 0, !menuIsOpen() else { return }
        hide()
    }

    private var pointerIsInside: Bool {
        let location = pointerLocation()
        return panel?.frame.contains(location) == true || ScreenGeometry.isInMenuBar(cocoa: location)
    }

    private func pointerMoved() {
        guard isVisible, model.settings.reveal.rehideOnMouseExit || presentedTrigger == .hover else { return }
        if pointerIsInside {
            pointerVisited = true
            pointerExitTask?.cancel()
            pointerExitTask = nil
            return
        }
        guard pointerVisited, pointerExitTask == nil else { return }
        pointerExitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, !Task.isCancelled else { return }
            self.pointerExitTask = nil
            if !self.pointerIsInside, self.openMenus == 0, !self.model.reveal.isHolding, !self.menuIsOpen() { self.hide() }
        }
    }

    private func makePanel() -> FloatingPanel {
        let panel = FloatingPanel(level: .statusBar)
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        let view = FirstMouseHostingView(rootView: ShelfView(model: model, shelf: self, inventory: model.inventory, images: model.images, changes: model.changes))
        panel.contentView = view
        self.panel = panel
        hostingView = view

        model.inventory.$items
            .combineLatest(model.images.$revision)
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self, self.panel?.allowsKey == true,
                       !self.shownItems.contains(where: { $0.key == self.keyboardSelection }) {
                        self.keyboardSelection = self.shownItems.first?.key
                    }
                    self?.layout()
                }
            }
            .store(in: &subscriptions)
        model.$settings
            .map(\.shelf)
            .removeDuplicates()
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.layout()
                }
            }
            .store(in: &subscriptions)
        for (name, began) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.openMenus = began ? self.openMenus + 1 : max(self.openMenus - 1, 0)
                    }
                }
                .store(in: &subscriptions)
        }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, self.isVisible, self.model.settings.reveal.rehideOnFocusChange,
                          let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          app.processIdentifier != AppInfo.ownPID else { return }
                    self.hide()
                }
            }
            .store(in: &subscriptions)
        return panel
    }

    /// Sizes the panel to its content and places it below the menu bar.
    func layout() {
        guard isVisible, let panel, let hostingView else { return }
        let size = hostingView.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        guard let screen = model.statusBar.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let menuBarBottom = screen.frame.maxY - ScreenGeometry.menuBarHeight(on: screen)
        var x: CGFloat
        if let groupID, let icon = model.statusBar.groupIconFrame(groupID) {
            x = icon.midX - size.width / 2
            x = min(max(x, screen.frame.minX + 8), screen.frame.maxX - size.width - 8)
            panel.setFrame(NSRect(x: x, y: menuBarBottom - size.height - 6, width: size.width, height: size.height), display: true)
            return
        }
        switch model.settings.shelf.placement {
        case .underIcon:
            if let iconFrame = model.statusBar.toggle?.button?.window?.frame, iconFrame.width < 200 {
                x = iconFrame.maxX - size.width + 10
            } else {
                x = screen.frame.maxX - size.width - 12
            }
        case .center:
            x = screen.frame.midX - size.width / 2
        case .pointer:
            x = (pointerAnchor ?? pointerLocation().x) - size.width / 2
        }
        x = min(max(x, screen.frame.minX + 8), screen.frame.maxX - size.width - 8)
        let frame = NSRect(x: x, y: menuBarBottom - size.height - 6, width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
    }
}
