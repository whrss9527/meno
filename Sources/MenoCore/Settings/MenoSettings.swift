import Foundation

/// Every user preference Meno persists.
///
/// Settings are stored as JSON. Decoding goes through ``TolerantJSON`` so
/// files written by older versions (with missing keys) still load and fall
/// back to the defaults declared here.
public struct MenoSettings: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    /// Retain a newer version number when saving from an older app.
    public private(set) var schemaVersion = 1
    public var usesNewerSchema: Bool { schemaVersion > Self.currentSchemaVersion }
    private var preservedFields = SettingsPreservation()

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, general, reveal, appearance, shelf, zen, tint, spacing, hotkeys
        case itemHotkeys, itemNames, itemSymbols, revealOnChange, markers, groups, temporaryPlacements
        case scenes, rules, rulesPaused, onboardingCompleted
    }

    public var general = GeneralSettings()
    public var reveal = RevealSettings()
    public var appearance = AppearanceSettings()
    public var shelf = ShelfSettings()
    public var zen = ZenSettings()
    public var tint = MenuBarTint()
    public var spacing = IconSpacing()
    public var hotkeys = HotkeyBindings()
    @LossyArray public var itemHotkeys: [ItemHotkey] = []
    /// Names given to items in Meno, by item key.
    public var itemNames: [String: String] = [:]
    /// SF Symbols chosen to stand for items in Meno, by item key.
    public var itemSymbols: [String: String] = [:]
    /// Keys of hidden items that are shown for a moment when their icon or
    /// text changes.
    public var revealOnChange: [String] = []
    @LossyArray public var markers: [MenuMarker] = []
    @LossyArray public var groups: [ItemGroup] = []
    /// Items shown in the menu bar for a while.
    @LossyArray public var temporaryPlacements: [TemporaryPlacement] = []
    @LossyArray public var scenes: [LayoutScene] = []
    @LossyArray public var rules: [AutomationRule] = []
    /// Stops all rules for a while without turning each one off.
    public var rulesPaused = false
    public var onboardingCompleted = false

    public init() {}

    /// Shortcuts used more than once by actions, items, groups and scenes.
    public var hotkeyConflicts: Set<KeyCombo> {
        hotkeys.conflicts(
            with: itemHotkeys,
            groupHotkeys: groups.compactMap(\.hotkey) + scenes.compactMap(\.hotkey)
        )
    }

    /// The rules as they apply now: while rules are paused, none is on.
    public var effectiveRules: [AutomationRule] {
        guard rulesPaused else { return rules }
        return rules.map { rule in
            var paused = rule
            paused.isEnabled = false
            return paused
        }
    }

    /// Whether hidden items can be shown without the Meno icon: by clicking,
    /// hovering or scrolling over the menu bar, or with a hotkey.
    public var canRevealWithoutIcon: Bool {
        reveal.onEmptyAreaClick || reveal.onHover || reveal.onScroll
            || hotkeys[.toggleHidden] != nil || hotkeys[.toggleShelf] != nil
    }

    /// Decodes settings, filling in defaults for anything missing.
    public static func decode(from data: Data) throws -> MenoSettings {
        var settings = try TolerantJSON.decode(MenoSettings.self, from: data, defaults: MenoSettings(), mergeDisjointObjects: true)
        let decoder = TolerantJSON.makeDecoder()
        // Fields kept for later versions must not make the settings
        // unreadable when one holds a value they cannot represent.
        if let original = try? decoder.decode(SettingsJSON.self, from: data),
           let known = try? decoder.decode(SettingsJSON.self, from: TolerantJSON.makeEncoder().encode(settings)) {
            settings.preservedFields = SettingsPreservation(original: original, known: known)
        }
        return settings
    }

    /// Why a file picked for importing settings was not imported.
    public enum ImportError: Error, Equatable {
        /// The file holds no Meno settings, for example `{}`.
        case notSettings
        /// The file is a `.meno` file of scenes and rules.
        case shareFile
    }

    /// Decodes a file someone picked to import. Unlike ``decode(from:)``,
    /// which fills in whatever is missing, it only takes a file with Meno's
    /// settings in it, so that importing a `.meno` file or `{}` does not
    /// turn every setting back to its default.
    public static func decodeImport(from data: Data) throws -> MenoSettings {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ImportError.notSettings
        }
        if object["format"] != nil {
            throw ImportError.shareFile
        }
        let sections = ["general", "reveal", "appearance", "shelf", "zen", "hotkeys"]
        guard sections.contains(where: { object[$0] is [String: Any] }) else {
            throw ImportError.notSettings
        }
        return try decode(from: data)
    }

    /// Turns off the rules this version cannot read, kept for a later one,
    /// and returns whether one of them was on.
    mutating func disableUnreadableRules() -> Bool {
        preservedFields.disableUnreadableRecords(in: "rules")
    }

    /// Encodes settings as pretty-printed JSON with stable key order.
    public func encoded() throws -> Data {
        let encoder = TolerantJSON.makeEncoder()
        let known = try TolerantJSON.makeDecoder().decode(SettingsJSON.self, from: encoder.encode(self))
        return try encoder.encode(preservedFields.merging(into: known))
    }
}

// MARK: - General

public struct GeneralSettings: Codable, Equatable, Sendable {
    /// Whether the Stash section (and its divider) exists.
    public var stashEnabled = true
    /// How hidden items are presented when revealed.
    public var revealStyle: RevealStyle = .automatic
    /// Whether to clear the app menus when revealed items need the room.
    public var appMenuHiding: AppMenuHiding = .whenNeeded
    /// What to do when an item Meno has never seen appears.
    public var newItemPolicy: NewItemPolicy = .notify
    /// Puts items back in their section when their app or macOS puts them
    /// elsewhere, for example after the app restarted.
    public var keepsSections = true
    /// How Meno pushes hidden items out of the menu bar.
    public var hidingEngine: HidingEngine = .automatic
    /// Records how often items are used (stored locally only).
    public var usageTracking = true
    /// Shows the number of hidden items next to the Meno icon.
    public var showsHiddenCount = false
    /// Looks for a newer release on GitHub once a day.
    public var checksForUpdates = false

    public init() {}
}

/// How revealed items are presented.
public enum RevealStyle: String, Codable, CaseIterable, Sendable {
    /// Expand the hidden section in place.
    case menuBar
    /// Show the items in the glass Shelf below the menu bar.
    case shelf
    /// Expand in place, but use the Shelf when the items would not fit
    /// (for example next to the camera housing on notched displays).
    case automatic
}

/// Whether the frontmost app's menus are cleared while items are revealed.
public enum AppMenuHiding: String, Codable, CaseIterable, Sendable {
    case never
    case whenNeeded
    case always

    /// How long after a key press the app menus are left alone for a
    /// reveal the person did not ask for directly.
    public static let typingPause: TimeInterval = 1.5

    /// Whether Meno may become the active app to clear the app menus, which
    /// sends the keys typed meanwhile to Meno. It may for a reveal the
    /// person asked for directly, such as with a click or a shortcut. For
    /// others, such as by hovering or scrolling, it may only while the
    /// pointer is in the menu bar and no key was pressed for a moment.
    public static func mayActivate(direct: Bool, pointerInMenuBar: Bool, secondsSinceKeyDown: TimeInterval) -> Bool {
        direct || (pointerInMenuBar && secondsSinceKeyDown >= typingPause)
    }
}

/// What happens to an item that appears for the first time.
public enum NewItemPolicy: String, Codable, CaseIterable, Sendable {
    /// Leave it where macOS placed it.
    case ignore
    /// Leave it and show a notification with quick actions.
    case notify
    /// Move it into the Hidden section.
    case hide
    /// Move it into the Stash.
    case stash
}

/// The technique used to push items out of the menu bar.
public enum HidingEngine: String, Codable, CaseIterable, Sendable {
    /// Pick the right engine for the running macOS version.
    case automatic
    /// Grow a single divider far beyond the screen width (macOS 14 – 26).
    case wide
    /// Grow the divider and helper spacers in small steps, each below the
    /// per-item width limit introduced in macOS 27.
    case stepped

    public func resolved(osMajorVersion: Int) -> ResolvedHidingEngine {
        switch self {
        case .wide: return .wide
        case .stepped: return .stepped
        case .automatic:
            return osMajorVersion >= CollapseMetrics.firstSteppedMajorVersion ? .stepped : .wide
        }
    }
}

public enum ResolvedHidingEngine: String, Sendable {
    case wide
    case stepped
}

// MARK: - Reveal

public struct RevealSettings: Codable, Equatable, Sendable {
    /// Reveal when the pointer rests on an empty part of the menu bar.
    public var onHover = false
    /// Seconds the pointer must rest before revealing.
    public var hoverDelay: Double = 0.25
    /// A key that has to be held for hovering to reveal, so passing over
    /// the menu bar does not.
    public var hoverModifier: HoverModifier = .none
    /// Reveal while a file or other content is dragged onto the menu bar,
    /// so it can be dropped on a hidden item.
    public var onDrag = true
    /// Toggle when an empty part of the menu bar is clicked.
    public var onEmptyAreaClick = true
    /// Reveal or collapse with a scroll or two-finger swipe over the menu bar.
    public var onScroll = false
    /// Collapse again automatically.
    public var autoRehide = true
    /// Seconds before collapsing again.
    public var rehideDelay: Double = 10
    /// Collapse as soon as another app becomes active.
    public var rehideOnFocusChange = true
    /// Collapse when the pointer leaves the menu bar.
    public var rehideOnMouseExit = false
    /// How long an item picked for Show When It Changes is shown after it
    /// changed, in seconds.
    public var changeDuration: Double = 6
    /// Whether Show When It Changes compares the items' icons as well as
    /// their text. Icons are captured for that every few seconds, and macOS
    /// shows its screen recording indicator while they are.
    public var comparesIcons = false

    public init() {}
}

/// A modifier key that has to be held for hovering to reveal.
public enum HoverModifier: String, Codable, CaseIterable, Sendable {
    case none
    case option
    case control
    case command

    /// Whether the key is among the held modifiers. Always true for `none`.
    public func isHeld(in modifiers: KeyModifiers) -> Bool {
        switch self {
        case .none: return true
        case .option: return modifiers.contains(.option)
        case .control: return modifiers.contains(.control)
        case .command: return modifiers.contains(.command)
        }
    }
}

// MARK: - Appearance

public struct AppearanceSettings: Codable, Equatable, Sendable {
    /// Whether the Meno icon is in the menu bar. Without it, hidden items
    /// are shown from the empty part of the menu bar or with a hotkey.
    public var showsMenoIcon = true
    public var icon: MenoIcon = .meno
    /// The SF Symbol of the custom Meno icon.
    public var customIconSymbol = "star"
    /// Show the section dividers while items are revealed.
    public var showsDividers = true
    public var dividerGlyph: DividerGlyph = .chevron

    public init() {}
}

/// The artwork of the Meno icon in the menu bar.
public enum MenoIcon: String, Codable, CaseIterable, Sendable {
    case meno
    case chevron
    case dots
    case eye
    case sparkles
    case stack
    case circle
    /// An SF Symbol the person picked.
    case custom

    /// SF Symbols for the collapsed and revealed state, or `nil` when the
    /// artwork is drawn by Meno itself or picked by the person.
    public var symbolNames: (collapsed: String, revealed: String)? {
        switch self {
        case .meno, .custom: return nil
        case .chevron: return ("chevron.left", "chevron.right")
        case .dots: return ("ellipsis.circle", "ellipsis.circle.fill")
        case .eye: return ("eye.slash", "eye")
        case .sparkles: return ("sparkles", "wand.and.stars")
        case .stack: return ("square.stack.3d.up", "square.stack.3d.up.fill")
        case .circle: return ("circle", "circle.fill")
        }
    }

    /// The states of a symbol the person picked: its outline while items
    /// are hidden and its filled variant while they are shown, when the
    /// symbol has both. `exists` tells whether a symbol name is known.
    public static func customSymbolNames(for symbol: String, exists: (String) -> Bool) -> (collapsed: String, revealed: String) {
        let name = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = name.hasSuffix(".fill") ? String(name.dropLast(".fill".count)) : name
        let collapsed = exists(base) ? base : name
        let filled = base + ".fill"
        return (collapsed, exists(filled) ? filled : collapsed)
    }
}

/// The glyph drawn for section dividers.
public enum DividerGlyph: String, Codable, CaseIterable, Sendable {
    case chevron
    case line
    case dot
}

// MARK: - Shelf

public struct ShelfSettings: Codable, Equatable, Sendable {
    public var material: GlassMaterial = .regular
    /// Optional tint mixed into the glass.
    public var tint: RGBAColor? = nil
    /// Point size of item artwork.
    public var iconSize: Double = 18
    public var showsLabels = false
    /// Show Stash items after the hidden ones.
    public var includesStash = true
    public var placement: ShelfPlacement = .underIcon
    /// Close the Shelf after an item was opened.
    public var closesAfterAction = true

    public init() {}
}

public enum GlassMaterial: String, Codable, CaseIterable, Sendable {
    case regular
    case clear
}

public enum ShelfPlacement: String, Codable, CaseIterable, Sendable {
    /// Right-aligned below the Meno icon.
    case underIcon
    /// Centered below the menu bar.
    case center
    /// Below the pointer.
    case pointer
}

// MARK: - Zen

/// Zen clears every app icon from the menu bar, leaving only system status
/// items. It is meant for screenshots, recordings and presentations.
public struct ZenSettings: Codable, Equatable, Sendable {
    /// Also hide the items in the Visible section.
    public var hidesVisibleItems = true
    /// Ignore hover, scroll and click reveals while Zen is on.
    public var blocksReveal = true

    public init() {}
}

// MARK: - Menu bar tint

/// A tint painted behind the menu bar (experimental).
public struct MenuBarTint: Codable, Equatable, Sendable {
    public var enabled = false
    public var fill: TintFill = .gradient
    /// Whether the colors are picked or come from the wallpaper.
    public var colorSource: TintColorSource = .custom
    /// How much the wallpaper's colors cover, from 0 to 1.
    public var wallpaperOpacity: Double = 0.45
    public var color = RGBAColor(red: 0.36, green: 0.47, blue: 1.0, alpha: 0.32)
    public var secondaryColor = RGBAColor(red: 0.80, green: 0.36, blue: 0.96, alpha: 0.32)
    /// Use other colors while the Mac is in Dark Mode.
    public var usesDarkColors = false
    public var darkColor = RGBAColor(red: 0.16, green: 0.22, blue: 0.62, alpha: 0.45)
    public var darkSecondaryColor = RGBAColor(red: 0.45, green: 0.16, blue: 0.62, alpha: 0.45)
    public var shape: TintShape = .full
    public var border = false
    public var borderColor = RGBAColor(red: 1, green: 1, blue: 1, alpha: 0.35)
    public var borderWidth: Double = 1
    public var shadow = false

    public init() {}
}

extension MenuBarTint {
    /// The fill colors for the current appearance.
    public func colors(dark: Bool) -> (primary: RGBAColor, secondary: RGBAColor) {
        dark && usesDarkColors ? (darkColor, darkSecondaryColor) : (color, secondaryColor)
    }

    /// The fill colors, from `wallpaper` when the colors come from it. `nil`
    /// while the wallpaper's colors are not known.
    public func colors(dark: Bool, wallpaper: WallpaperPalette?) -> (primary: RGBAColor, secondary: RGBAColor)? {
        guard colorSource == .wallpaper else { return colors(dark: dark) }
        guard let wallpaper else { return nil }
        let opacity = min(max(wallpaperOpacity, 0), 1)
        func covering(_ color: RGBAColor) -> RGBAColor {
            RGBAColor(red: color.red, green: color.green, blue: color.blue, alpha: opacity)
        }
        switch fill {
        case .solid:
            return (covering(wallpaper.average), covering(wallpaper.average))
        case .gradient:
            return (covering(wallpaper.leading), covering(wallpaper.trailing))
        }
    }
}

/// Where the colors of the menu bar tint come from.
public enum TintColorSource: String, Codable, CaseIterable, Sendable {
    /// The colors picked in Settings.
    case custom
    /// The colors of the wallpaper under the menu bar, so that the tint
    /// blends in and keeps the menu bar as easy to read as the wallpaper.
    case wallpaper
}

public enum TintFill: String, Codable, CaseIterable, Sendable {
    case solid
    case gradient
}

public enum TintShape: String, Codable, CaseIterable, Sendable {
    /// Edge to edge.
    case full
    /// One floating rounded bar.
    case rounded
    /// Separate rounded islands behind the app menus and the status items.
    case split
}

/// A color stored as sRGB components in 0…1.
public struct RGBAColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

// MARK: - Icon spacing

/// System-wide spacing between menu bar icons.
///
/// These map to the `NSStatusItemSpacing` and `NSStatusItemSelectionPadding`
/// preferences. `nil` means the macOS default.
public struct IconSpacing: Codable, Equatable, Sendable {
    public var spacing: Int? = nil
    public var padding: Int? = nil

    public static let range = 0...24
    public static let defaultSpacing = 16
    public static let defaultPadding = 16

    public init() {}

    public var isDefault: Bool { spacing == nil && padding == nil }
}

// MARK: - Markers

/// A decorative item Meno adds to the menu bar: blank space, a thin line,
/// a dot, an SF Symbol or a short text label. Markers can be dragged
/// anywhere with ⌘-drag to group other items.
public struct MenuMarker: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var kind: MarkerKind
    /// Width in points for `.space`.
    public var width: Double
    /// Label for `.text`.
    public var text: String
    /// Symbol name for `.symbol`.
    public var symbol: String

    public init(
        id: UUID = UUID(),
        kind: MarkerKind = .space,
        width: Double = 12,
        text: String = "",
        symbol: String = "star.fill"
    ) {
        self.id = id
        self.kind = kind
        self.width = width
        self.text = text
        self.symbol = symbol
    }

    /// The autosave name of the backing status item.
    public var autosaveName: String { "meno.marker.\(id.uuidString)" }
}

public enum MarkerKind: String, Codable, CaseIterable, Sendable {
    case space
    case line
    case dot
    case symbol
    case text
}

// MARK: - Values from newer versions

// A value a newer version of Meno wrote reads as the setting's default.
extension RevealStyle: SettingChoice { public static let fallback = RevealStyle.automatic }
extension AppMenuHiding: SettingChoice { public static let fallback = AppMenuHiding.whenNeeded }
extension NewItemPolicy: SettingChoice { public static let fallback = NewItemPolicy.notify }
extension HidingEngine: SettingChoice { public static let fallback = HidingEngine.automatic }
extension HoverModifier: SettingChoice { public static let fallback = HoverModifier.none }
extension MenoIcon: SettingChoice { public static let fallback = MenoIcon.meno }
extension DividerGlyph: SettingChoice { public static let fallback = DividerGlyph.chevron }
extension GlassMaterial: SettingChoice { public static let fallback = GlassMaterial.regular }
extension ShelfPlacement: SettingChoice { public static let fallback = ShelfPlacement.underIcon }
extension TintColorSource: SettingChoice { public static let fallback = TintColorSource.custom }
extension TintFill: SettingChoice { public static let fallback = TintFill.gradient }
extension TintShape: SettingChoice { public static let fallback = TintShape.full }
