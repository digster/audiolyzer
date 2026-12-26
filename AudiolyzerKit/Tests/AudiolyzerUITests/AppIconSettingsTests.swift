import Foundation
import Testing

@testable import AudiolyzerUI

@Suite struct AppIconSettingsTests {
    private let suite = "tests-\(UUID().uuidString)"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private final class Dock { var changes: [Bool] = [] }
    private let dock = Dock()

    private func settings() -> AppIconSettings {
        AppIconSettings(defaults: defaults) { [dock] in dock.changes.append($0) }
    }

    @Test func startsWithBothIcons() {
        let icons = settings()
        #expect(icons.showsDockIcon && icons.showsMenuBarIcon)
    }

    @Test func hidingTheDockIconAppliesAndIsRemembered() {
        let icons = settings()
        icons.setDockIcon(false)
        #expect(dock.changes == [false])
        #expect(!icons.canHideMenuBarIcon)
        #expect(!settings().showsDockIcon)
    }

    @Test func neverHidesBoth() {
        let first = settings()
        first.setDockIcon(false)
        first.setMenuBarIcon(false)
        #expect(!first.showsDockIcon && first.showsMenuBarIcon)

        first.setDockIcon(true)
        first.setMenuBarIcon(false)
        first.setDockIcon(false)
        #expect(first.showsDockIcon && !first.showsMenuBarIcon)
    }

    @Test func draggingTheIconOutOfTheMenuBarBringsBackTheDock() {
        let icons = settings()
        icons.setDockIcon(false)
        icons.menuBarIconWasRemoved()
        #expect(icons.showsDockIcon && !icons.showsMenuBarIcon)
        #expect(dock.changes == [false, true])
    }

    @Test func repairsSettingsWithNeitherIcon() {
        defaults.set(false, forKey: "showsDockIcon")
        defaults.set(false, forKey: "showsMenuBarIcon")
        #expect(settings().showsDockIcon)
    }
}
