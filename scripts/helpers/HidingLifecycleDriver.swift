import AppKit
import MenoCore

/// Runs the real controllers without touching Meno's settings or defaults domain.
@main
struct HidingLifecycleDriver {
    static func main() {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = LifecycleDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

@MainActor
private final class LifecycleDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var probe: NSStatusItem?
    private let keys = (0..<8).map { MenuItemKey(owner: "test.lifecycle.\($0)", token: "solo") }

    private var probeIsVisible: Bool {
        guard let frame = probe?.button?.window?.frame, !frame.isEmpty else { return false }
        return NSScreen.screens.contains { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                let args = CommandLine.arguments
                guard args.count == 3 else { throw Failure("Expected storage directory and phase") }
                let storage = Storage(directory: URL(fileURLWithPath: args[1], isDirectory: true))
                if args[2] == "restart" {
                    try checkMemory(storage)
                    print("Restart: saved Hidden, Stash and Visible sections survived a separate process")
                } else if args[2] == "shelf" {
                    try await exerciseShelf(storage)
                } else if args[2] == "toggles" {
                    try await exerciseToggles(storage)
                } else {
                    try await exercise(storage)
                }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("::error::Hiding lifecycle: \(error)\n".utf8))
                exit(1)
            }
        }
    }

    private func checkMemory(_ storage: Storage) throws {
        let memory = storage.loadSectionMemory()
        for (index, key) in keys.enumerated() {
            let section: ItemSection = index % 3 == 0 ? .stash : (index % 3 == 1 ? .hidden : .visible)
            guard memory[key.rawValue]?.section == section else { throw Failure("Lost saved section for \(key)") }
        }
    }

    private func wait(_ description: String, for condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(6)
        while !condition() {
            guard Date() < deadline else { throw Failure("Timed out: \(description)") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func exercise(_ storage: Storage) async throws {
        let memory = Dictionary(uniqueKeysWithValues: keys.enumerated().map { index, key in
            (key.rawValue, SectionKeeper.Remembered(section: index % 3 == 0 ? .stash : (index % 3 == 1 ? .hidden : .visible), seen: Date()))
        })
        storage.saveSectionMemory(memory)
        var settings = MenoSettings()
        settings.onboardingCompleted = true
        settings.general.revealStyle = .menuBar
        settings.general.appMenuHiding = .never
        settings.general.newItemPolicy = .ignore
        settings.reveal.autoRehide = false
        settings.reveal.rehideOnFocusChange = false
        settings.reveal.rehideOnMouseExit = false
        storage.flush(settings: settings, usage: UsageLog())
        let model = AppModel(storage: storage)
        self.model = model
        model.statusBar.install()
        model.reveal.start()
        let probe = NSStatusBar.system.statusItem(withLength: 24)
        self.probe = probe
        probe.button?.title = "T"
        model.reveal.requestReveal(all: true, trigger: .link)
        try await wait("initial real probe is visible") { probeIsVisible }

        for engine in [HidingEngine.wide, .stepped] {
            model.settings.general.hidingEngine = engine
            model.reveal.requestReveal(all: true, trigger: .link)
            try await wait("\(engine) begins with a physically visible probe") { probeIsVisible }
            model.setZen(true, announce: false)
            try await wait("Zen physically hides the probe") { model.statusBar.state.zen && !probeIsVisible }
            model.statusBar.toggle?.button?.performClick(nil)
            guard !model.isZenActive, model.reveal.visibility == .revealed else {
                throw Failure("One click must exit Zen and reveal Hidden with \(engine)")
            }
            model.reveal.requestReveal(all: true, trigger: .link)
            try await wait("all divider lengths shrink") {
                (model.statusBar.hiddenDivider?.length ?? 999) < 100
                    && (model.statusBar.stashDivider?.length ?? 999) < 100
            }
            try await wait("real probe is visible") { probeIsVisible }

            // Simulate a physical divider being rebuilt while logical state remains revealed.
            model.statusBar.hiddenDivider?.length = 3000
            try await wait("physical divider actually grows") {
                (model.statusBar.hiddenDivider?.button?.window?.frame.width ?? 0) >= 1000
            }
            model.reveal.requestReveal(all: true, trigger: .menu)
            try await wait("repeated reveal repairs physical divider") {
                (model.statusBar.hiddenDivider?.length ?? 999) < 100
            }

            model.reveal.collapse(trigger: .menu)
            model.reveal.beginLayoutSession()
            model.reveal.requestReveal(all: true, trigger: .menu)
            model.reveal.endLayoutSession()
            guard model.reveal.visibility == .revealedAll, !model.statusBar.state.hiddenCollapsed else {
                throw Failure("Finishing a restore undid the user's reveal with \(engine)")
            }
            try await wait("layout restore physically leaves the probe visible") { probeIsVisible }
            print("\(engine): one-click Zen exit, real expansion, repeated reveal and layout overlap passed")
        }
        model.settings.appearance.showsDividers = false
        model.reveal.requestReveal(all: true, trigger: .link)
        try await wait("invisible dividers shrink") {
            model.statusBar.hiddenDivider?.length == 0 && model.statusBar.stashDivider?.length == 0
        }
        model.prepareForTermination()
        try checkMemory(storage)
        NSStatusBar.system.removeStatusItem(probe)
        print("Hiding lifecycle passed without changing Meno's user files")
    }

    private func exerciseShelf(_ storage: Storage) async throws {
        var settings = MenoSettings()
        settings.onboardingCompleted = true
        settings.reveal.rehideDelay = 0.2
        settings.reveal.rehideOnFocusChange = false
        storage.flush(settings: settings, usage: UsageLog())
        let model = AppModel(storage: storage)
        self.model = model
        for visibility in [SectionVisibility.collapsed, .revealed, .revealedAll] {
            model.reveal.collapse(trigger: .menu)
            if visibility != .collapsed { model.reveal.reveal(all: visibility == .revealedAll, trigger: .menu) }
            model.reveal.revealForActivation(of: .stash)
            model.reveal.endActivation()
            guard model.reveal.visibility == visibility, !model.reveal.isHolding else {
                throw Failure("Failed activation did not restore \(visibility)")
            }
        }
        model.reveal.collapse(trigger: .menu)
        guard let screen = NSScreen.screens.first else { throw Failure("No screen") }
        var pointer = NSPoint(x: screen.frame.midX, y: screen.frame.midY)
        var menuIsOpen = false
        let shelf = ShelfController(model: model, pointerLocation: { pointer }, menuIsOpen: { menuIsOpen })
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                      timestamp: 0, windowNumber: 0, context: nil,
                                      characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                      isARepeat: false, keyCode: 0x35)!

        shelf.show(includeStash: false, trigger: .click)
        try await wait("ordinary Shelf auto-hides") { !shelf.isVisible }
        model.settings.reveal.autoRehide = false
        shelf.show(includeStash: false, trigger: .click)
        try await Task.sleep(nanoseconds: 350_000_000)
        guard shelf.isVisible else { throw Failure("Auto-hide ignored its disabled setting") }
        shelf.handleExternalKey(escape)
        guard !shelf.isVisible else { throw Failure("Mouse-opened Shelf ignored Escape") }

        shelf.show(includeStash: false, trigger: .click)
        menuIsOpen = true
        shelf.handleExternalKey(escape)
        guard shelf.isVisible else { throw Failure("Escape closed Shelf while an external menu was open") }
        menuIsOpen = false
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        shelf.handleExternalKey(escape)
        guard shelf.isVisible else { throw Failure("Escape closed Shelf's context menu owner") }
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: nil)
        shelf.handleExternalKey(escape)
        guard !shelf.isVisible else { throw Failure("Shelf stayed after its context menu closed") }

        shelf.show(includeStash: false, trigger: .click)
        model.settings.reveal.autoRehide = true
        shelf.settingsChanged()
        pointer.y = screen.frame.maxY - 1
        try await Task.sleep(nanoseconds: 350_000_000)
        guard shelf.isVisible else { throw Failure("Auto-hide closed Shelf while the pointer was in the menu bar") }
        pointer.y = screen.frame.midY
        try await wait("Shelf closes after the pointer leaves") { !shelf.isVisible }

        shelf.show(includeStash: false, trigger: .click)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        try await Task.sleep(nanoseconds: 350_000_000)
        guard shelf.isVisible else { throw Failure("Auto-hide closed Shelf while a context menu was open") }
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: nil)
        try await wait("Shelf timer resumes after its context menu closes") { !shelf.isVisible }

        model.settings.reveal.autoRehide = false
        shelf.show(includeStash: false, trigger: .hover)
        try await wait("hover-opened Shelf hides even with the timer setting off") { !shelf.isVisible }
        model.settings.reveal.autoRehide = false
        shelf.show(includeStash: false, trigger: .click)
        let otherWindow = NSWindow(contentRect: NSRect(x: screen.frame.midX, y: screen.frame.midY, width: 100, height: 100),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                      timestamp: 0, windowNumber: otherWindow.windowNumber, context: nil,
                                      eventNumber: 1, clickCount: 1, pressure: 1)!
        NSApp.sendEvent(click)
        guard !shelf.isVisible else { throw Failure("Clicking another Meno window did not close Shelf") }

        shelf.show(includeStash: false, trigger: .click)
        let localEscape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                          timestamp: 0, windowNumber: otherWindow.windowNumber, context: nil,
                                          characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                          isARepeat: false, keyCode: 0x35)!
        NSApp.sendEvent(localEscape)
        guard !shelf.isVisible else { throw Failure("Escape in another Meno window did not close Shelf") }

        model.settings.reveal.rehideOnMouseExit = true
        pointer.y = screen.frame.maxY - 1
        shelf.show(includeStash: false, trigger: .click)
        pointer.y = screen.frame.midY
        let movement = NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [],
                                         timestamp: 0, windowNumber: otherWindow.windowNumber, context: nil,
                                         eventNumber: 2, clickCount: 0, pressure: 0)!
        NSApp.sendEvent(movement)
        try await wait("mouse-exit setting closes Shelf with the timer off") { !shelf.isVisible }
        model.settings.reveal.rehideOnMouseExit = false

        model.settings.reveal.autoRehide = true
        shelf.show(includeStash: false, trigger: .click)
        shelf.hide()
        model.settings.reveal.autoRehide = false
        shelf.show(includeStash: false, trigger: .click)
        try await Task.sleep(nanoseconds: 350_000_000)
        guard shelf.isVisible else { throw Failure("An earlier presentation's timer closed the new Shelf") }
        shelf.hide()
        print("Shelf: auto-hide, pointer, Escape, context menus, local outside clicks and timer cancellation passed")
    }

    private func exerciseToggles(_ storage: Storage) async throws {
        var settings = MenoSettings()
        settings.onboardingCompleted = true
        settings.general.hidingEngine = .stepped
        settings.general.appMenuHiding = .never
        settings.general.newItemPolicy = .ignore
        settings.reveal.autoRehide = false
        settings.reveal.rehideOnFocusChange = false
        storage.flush(settings: settings, usage: UsageLog())
        let model = AppModel(storage: storage)
        self.model = model
        let bar = model.statusBar
        bar.install()
        let collapsed = BarState(hiddenCollapsed: true, stashCollapsed: true)
        let expanded = BarState()
        let unit = CGFloat(CollapseMetrics.steppedUnit(screenWidths: ScreenGeometry.screenWidths))
        bar.apply(collapsed)
        try await wait("compatibility growth finishes after window moves") {
            bar.hiddenDivider?.length == unit && bar.stashDivider?.length == unit
                && bar.spacers.values.flatMap { $0 }.allSatisfy { $0.length == unit }
        }
        guard !bar.spacers.isEmpty else { throw Failure("No compatibility spacers were created") }

        for _ in 0..<20 {
            bar.apply(collapsed)
            await Task.yield()
            bar.apply(expanded)
            guard bar.hiddenDivider?.length == NSStatusItem.variableLength,
                  bar.stashDivider?.length == NSStatusItem.variableLength,
                  bar.spacers.isEmpty else {
                throw Failure("Expansion did not finish synchronously")
            }
        }
        try await Task.sleep(nanoseconds: 80_000_000)
        guard bar.hiddenDivider?.length == NSStatusItem.variableLength,
              bar.spacers.isEmpty else {
            throw Failure("A cancelled hide changed the final expansion")
        }
        bar.apply(collapsed)
        try await wait("compatibility spacers hide again") {
            bar.spacers.values.flatMap { $0 }.allSatisfy { $0.isVisible && $0.length == unit }
                && bar.hiddenDivider?.length == unit
        }
        bar.apply(expanded)
        bar.apply(collapsed)
        model.settings.general.hidingEngine = .wide
        bar.apply(collapsed)
        let wide = CGFloat(CollapseMetrics.wideLength(screenWidths: ScreenGeometry.screenWidths,
                                                      horizontalSpan: ScreenGeometry.horizontalSpan))
        try await Task.sleep(nanoseconds: 80_000_000)
        guard bar.hiddenDivider?.length == wide, bar.spacers.isEmpty else {
            throw Failure("Cancelled compatibility growth changed the wide engine")
        }

        guard let screen = NSScreen.screens.first else { throw Failure("No screen") }
        var pointer = NSPoint(x: screen.frame.midX, y: screen.frame.midY)
        let shelf = ShelfController(model: model, pointerLocation: { pointer }, menuIsOpen: { false })
        model.shelf = shelf
        guard let icon = bar.toggle?.button?.window?.frame else { throw Failure("No Meno icon window") }
        shelf.show(includeStash: false, trigger: .click)
        pointer = NSPoint(x: icon.midX, y: icon.midY)
        shelf.clickedOutside()
        guard shelf.isVisible else { throw Failure("Menu-bar mouse down closed Shelf before its toggle action") }
        model.reveal.primaryClick()
        guard !shelf.isVisible else { throw Failure("One icon click reopened Shelf instead of closing it") }
        pointer = NSPoint(x: screen.frame.midX, y: screen.frame.midY)
        for _ in 0..<20 {
            shelf.show(includeStash: false, trigger: .click)
            guard shelf.isVisible, NSApp.windows.contains(where: {
                $0 is FloatingPanel && $0.isVisible && $0.alphaValue == 1 && $0.animationBehavior == .none
            }) else {
                throw Failure("Shelf did not appear immediately")
            }
            shelf.hide()
            guard !shelf.isVisible, !NSApp.windows.contains(where: { $0 is FloatingPanel && $0.isVisible }) else {
                throw Failure("Shelf waited for a fade-out")
            }
            await Task.yield()
        }
        try await Task.sleep(nanoseconds: 80_000_000)
        guard !NSApp.windows.contains(where: { $0 is FloatingPanel && $0.isVisible }) else {
            throw Failure("An old Shelf presentation reopened its window")
        }
        print("Toggle transitions: synchronous expansion, cancellation, engine switch, icon mouse-down/up ordering and 20 immediate Shelf cycles passed")
    }
}
