import Foundation
import Observation

/// Where the app can be found: the Dock, the menu bar or both, but never neither.
@Observable
public final class AppIconSettings {
    public private(set) var showsDockIcon: Bool
    public private(set) var showsMenuBarIcon: Bool

    private let defaults: UserDefaults
    @ObservationIgnored private let applyDockIcon: @MainActor (Bool) -> Void

    /// - Parameter applyDockIcon: Shows or hides the Dock icon. This setting is the
    ///   only thing that ever does, so open windows can't change it.
    public init(defaults: UserDefaults = .standard, applyDockIcon: @escaping @MainActor (Bool) -> Void) {
        self.defaults = defaults
        self.applyDockIcon = applyDockIcon
        defaults.register(defaults: ["showsDockIcon": true, "showsMenuBarIcon": true])
        let dock = defaults.bool(forKey: "showsDockIcon")
        let menuBar = defaults.bool(forKey: "showsMenuBarIcon")
        showsMenuBarIcon = menuBar
        showsDockIcon = dock || !menuBar // repairs settings edited by hand
    }

    public var canHideDockIcon: Bool { showsMenuBarIcon }
    public var canHideMenuBarIcon: Bool { showsDockIcon }

    /// Call once at launch, before any window opens.
    public func apply() { applyDockIcon(showsDockIcon) }

    public func setDockIcon(_ visible: Bool) {
        guard visible != showsDockIcon, visible || canHideDockIcon else { return }
        showsDockIcon = visible
        defaults.set(visible, forKey: "showsDockIcon")
        applyDockIcon(visible)
    }

    public func setMenuBarIcon(_ visible: Bool) {
        guard visible != showsMenuBarIcon, visible || canHideMenuBarIcon else { return }
        showsMenuBarIcon = visible
        defaults.set(visible, forKey: "showsMenuBarIcon")
    }

    /// The icon was dragged out of the menu bar. macOS has already removed it, so
    /// this can't be refused; the Dock icon comes back if needed.
    public func menuBarIconWasRemoved() {
        setDockIcon(true)
        setMenuBarIcon(false)
    }
}
