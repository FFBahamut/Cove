import AppKit
import CoveCore
import Observation
import SwiftUI

// MARK: - Island Kit
//
// Cove Music is the base app; everything else (shelf, system monitor,
// alerts, timer, calendar) is a mod living in `Mods/<Name>/`. A mod is
// compiled in only when the build asks for it (`./build_app.sh --with shelf`),
// and every compiled-in mod can be switched off in Settings › Mods.
//
// A mod is a main-actor class that conforms to `CoveMod`. The island asks it
// for views in a fixed set of slots and tells it about a few events; the mod
// calls back through `ModHost`. Every slot has a default (nothing), so a mod
// implements only what it uses.

/// System access a mod needs. Shown in Settings › Mods, and used by
/// `build_app.sh` to add only the Info.plist usage strings that the included
/// mods need.
public enum ModPermission: String, Sendable, CaseIterable {
    case calendars
    case accessibility
    case files

    public var displayName: String {
        switch self {
        case .calendars: return "Calendars"
        case .accessibility: return "Accessibility (optional)"
        case .files: return "Files you drop on the island"
        }
    }
}

/// Static description of a mod.
public struct ModInfo: Sendable, Equatable {
    /// Short lowercase identifier, also the `--with` name ("shelf").
    public let id: String
    public let name: String
    public let summary: String
    /// SF Symbol for Settings.
    public let symbol: String
    public let permissions: [ModPermission]
    public let enabledByDefault: Bool
    /// UserDefaults key of the on/off switch. Defaults to `Cove.mod.<id>`;
    /// mods that existed before the split keep their old key.
    public let enabledKey: String

    public init(
        id: String, name: String, summary: String, symbol: String, permissions: [ModPermission] = [],
        enabledByDefault: Bool = true, enabledKey: String? = nil
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.symbol = symbol
        self.permissions = permissions
        self.enabledByDefault = enabledByDefault
        self.enabledKey = enabledKey ?? "Cove.mod.\(id)"
    }
}

/// What a slot view gets to know about the island right now.
public struct ModContext {
    public let metrics: NotchMetrics
    public let state: NotchState
    public let palette: VisualizerPalette
    public let isAudioActive: Bool

    public init(metrics: NotchMetrics, state: NotchState, palette: VisualizerPalette, isAudioActive: Bool) {
        self.metrics = metrics
        self.state = state
        self.palette = palette
        self.isAudioActive = isAudioActive
    }

    /// The theme accent (follows the visualizer colours).
    public var accent: Color { palette.accent.color }
}

/// A status-menu entry contributed by a mod. Closure-based, so mods never
/// deal with selectors.
public struct ModMenuItem {
    public var title: String
    public var isChecked: Bool
    public var isEnabled: Bool
    public var children: [ModMenuItem]
    public var action: (@MainActor () -> Void)?
    /// A separator (title and action are ignored).
    public var isSeparator: Bool

    public init(
        _ title: String, checked: Bool = false, enabled: Bool = true, children: [ModMenuItem] = [],
        action: (@MainActor () -> Void)? = nil
    ) {
        self.title = title
        self.isChecked = checked
        self.isEnabled = enabled
        self.children = children
        self.action = action
        self.isSeparator = false
    }

    public static var separator: ModMenuItem {
        var item = ModMenuItem("")
        item.isSeparator = true
        return item
    }
}

/// What the island offers a running mod.
@MainActor
public protocol ModHost: AnyObject {
    var islandState: NotchState { get }
    var isOverlayVisible: Bool { get }
    /// The overlay panel's frame in global (bottom-left origin) coordinates.
    var panelFrame: CGRect { get }
    /// Last pointer position the island saw (global coordinates).
    var pointer: CGPoint { get }
    /// Panel-local frame of the card a mod is showing, as laid out.
    var cardFrame: CGRect? { get }
    /// Whether the tray (the `.activeShelf` state) is open.
    var isTrayOpen: Bool { get }

    /// Shows a short alert in the closed island (queued; dropped while the
    /// island is hidden, level banners also while it's open).
    func post(_ banner: IslandBanner)
    /// The mod has something staged (keeps the closed island in its
    /// activity form while nothing plays, like shelf items).
    func setHasStagedContent(_ hasContent: Bool)
    /// Opens or closes the tray.
    func toggleTray()
    /// Shows the island first if it was hidden from the menu.
    func revealIsland()
    /// Something the mod draws changed size or appeared (re-runs hit
    /// testing and the card frame).
    func layoutChanged()
}

/// A Cove mod. All requirements have defaults (see the extension below).
@MainActor
public protocol CoveMod: AnyObject {
    var info: ModInfo { get }

    /// Switched on (at launch, or from Settings). Keep the host weakly.
    func start(host: any ModHost)
    /// Switched off or quitting: stop timers, monitors and listeners.
    func stop()

    /// Closed island: replaces the visualizer while non-nil and no audio is
    /// active (the shelf's item count).
    func capsuleBadge(_ context: ModContext) -> AnyView?
    /// Open island: a button on the right of the top bar.
    func headerButton(_ context: ModContext) -> AnyView?
    /// Open island: small chips over the visualizer's top-left corner.
    func panelChips(_ context: ModContext) -> AnyView?
    /// Open island: a column on the right of the player.
    func sideColumn(_ context: ModContext) -> AnyView?
    /// Width of the `sideColumn` view (give the view exactly this width).
    /// The open island grows by it, so the player keeps its size. 0, the
    /// default, adds no room: the column then shares the player's width.
    var sideColumnWidth: CGFloat { get }
    /// The tray that slides out of the open island (`.activeShelf`).
    func tray(_ context: ModContext) -> AnyView?
    /// A card next to the open island; the island stays open while the
    /// pointer is over it.
    func card(_ context: ModContext) -> AnyView?
    /// Settings › Mods section body.
    func settingsView() -> AnyView?
    /// Status-menu entries (shown under the island controls).
    func menuItems() -> [ModMenuItem]

    /// Accepts files and text dragged onto the island.
    var acceptsDrops: Bool { get }
    func dropTargetChanged(_ isInside: Bool)
    func performDrop(from pasteboard: NSPasteboard) -> Bool

    /// The island changed state (dormant / ambient / open / tray).
    func islandStateChanged(_ state: NotchState, previous: NotchState)
    /// Called after every pointer or layout event while the island is open
    /// (for hover hit-testing against the mod's own frames).
    func pointerMoved()
    /// The Mac switched between battery and power adapter.
    func powerSourceChanged(onBattery: Bool)
    /// Settings window poll (about once a second while it's open): pick up
    /// permission changes.
    func refreshPermissions()
}

extension CoveMod {
    public func capsuleBadge(_ context: ModContext) -> AnyView? { nil }
    public func headerButton(_ context: ModContext) -> AnyView? { nil }
    public func panelChips(_ context: ModContext) -> AnyView? { nil }
    public func sideColumn(_ context: ModContext) -> AnyView? { nil }
    public var sideColumnWidth: CGFloat { 0 }
    public func tray(_ context: ModContext) -> AnyView? { nil }
    public func card(_ context: ModContext) -> AnyView? { nil }
    public func settingsView() -> AnyView? { nil }
    public func menuItems() -> [ModMenuItem] { [] }
    public var acceptsDrops: Bool { false }
    public func dropTargetChanged(_ isInside: Bool) {}
    public func performDrop(from pasteboard: NSPasteboard) -> Bool { false }
    public func islandStateChanged(_ state: NotchState, previous: NotchState) {}
    public func pointerMoved() {}
    public func powerSourceChanged(onBattery: Bool) {}
    public func refreshPermissions() {}
}

/// Owns the compiled-in mods and their on/off switches. Observable, so the
/// island and Settings follow switches immediately.
@MainActor
@Observable
public final class ModRegistry {
    /// Every compiled-in mod, in build order.
    public let all: [any CoveMod]
    /// Ids of the mods that are switched on and started.
    public private(set) var runningIDs: [String] = []

    @ObservationIgnored private weak var host: (any ModHost)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var onChange: (() -> Void)?
    /// Just before a mod starts (the host gets ready for what it may report
    /// from `start`, such as files restored onto the shelf).
    @ObservationIgnored var onWillStart: ((any CoveMod) -> Void)?

    public init(mods: [any CoveMod], defaults: UserDefaults = .standard) {
        // One instance per id: a mod listed twice is ignored the second time.
        var seen = Set<String>()
        all = mods.filter { seen.insert($0.info.id).inserted }
        self.defaults = defaults
    }

    /// Running mods, in build order.
    public var running: [any CoveMod] {
        all.filter { runningIDs.contains($0.info.id) }
    }

    public func isEnabled(_ mod: any CoveMod) -> Bool {
        let key = mod.info.enabledKey
        guard defaults.object(forKey: key) != nil else { return mod.info.enabledByDefault }
        return defaults.bool(forKey: key)
    }

    /// Starts every mod that's switched on.
    func start(host: any ModHost) {
        self.host = host
        for mod in all where isEnabled(mod) && !runningIDs.contains(mod.info.id) {
            onWillStart?(mod)
            mod.start(host: host)
            runningIDs.append(mod.info.id)
        }
        onChange?()
    }

    func stopAll() {
        for mod in running { mod.stop() }
        runningIDs.removeAll()
    }

    public func setEnabled(_ enabled: Bool, for mod: any CoveMod) {
        defaults.set(enabled, forKey: mod.info.enabledKey)
        let id = mod.info.id
        if enabled, !runningIDs.contains(id), let host {
            onWillStart?(mod)
            mod.start(host: host)
            runningIDs = all.map(\.info.id).filter { $0 == id || runningIDs.contains($0) }
        } else if !enabled, runningIDs.contains(id) {
            mod.stop()
            runningIDs.removeAll { $0 == id }
        }
        onChange?()
    }

    // MARK: Slots, aggregated over running mods

    var acceptsDrops: Bool { running.contains { $0.acceptsDrops } }

    func menuItems() -> [ModMenuItem] {
        running.flatMap { $0.menuItems() }
    }
}

/// Turns `ModMenuItem`s into `NSMenuItem`s whose actions call the closures.
@MainActor
final class ModMenuBuilder: NSObject {
    private var actions: [@MainActor () -> Void] = []

    func reset() {
        actions.removeAll()
    }

    func makeItems(_ items: [ModMenuItem]) -> [NSMenuItem] {
        items.map(makeItem)
    }

    private func makeItem(_ item: ModMenuItem) -> NSMenuItem {
        if item.isSeparator { return .separator() }
        let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
        menuItem.state = item.isChecked ? .on : .off
        menuItem.isEnabled = item.isEnabled
        if let action = item.action {
            menuItem.target = self
            menuItem.action = #selector(menuItemChosen(_:))
            menuItem.tag = actions.count
            actions.append(action)
        }
        if !item.children.isEmpty {
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for child in item.children { submenu.addItem(makeItem(child)) }
            menuItem.submenu = submenu
        }
        return menuItem
    }

    // Not `perform(_:)`: NSObject's performSelector imports under that name.
    @objc private func menuItemChosen(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag) else { return }
        actions[sender.tag]()
    }
}
