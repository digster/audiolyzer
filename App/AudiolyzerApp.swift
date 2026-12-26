import AudiolyzerUI
import SwiftUI

@main
struct AudiolyzerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra("Audiolyzer", systemImage: "slider.vertical.3", isInserted: isMenuBarIconShown) {
            MenuBarContent(delegate: delegate)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: delegate.model, icons: delegate.icons)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(before: .windowList) {
                Button("Equalizer") { delegate.showMainWindow() }.keyboardShortcut("0")
            }
        }
    }

    private var isMenuBarIconShown: Binding<Bool> {
        Binding(
            get: { delegate.icons.showsMenuBarIcon },
            // macOS sets this to false when the icon is dragged out of the menu bar.
            set: { isShown in
                if !isShown, delegate.icons.showsMenuBarIcon { delegate.icons.menuBarIconWasRemoved() }
            })
    }
}

/// Separate view, because `openSettings` is only available inside one.
private struct MenuBarContent: View {
    let delegate: AppDelegate
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        MenuBarPanel(model: delegate.model, openMainWindow: delegate.showMainWindow) {
            // Without this, settings open behind other windows when the app has no Dock icon.
            NSApp.activate()
            openSettings()
        }
    }
}
