import AppKit
import AudioEngine
import AudiolyzerUI
import SwiftUI

/// Owns the app's state and its main window.
///
/// The window is managed here and not as a SwiftUI scene, so that it opens in
/// exactly three cases: a normal launch, reopening the app, and on request. It
/// stays closed when macOS opens the app at login.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = EqualizerModel(hardware: CoreAudioHardware())
    let icons = AppIconSettings(applyDockIcon: AppDelegate.setDockIcon)
    private var mainWindow: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The app starts without a Dock icon (LSUIElement) and adds it here, so a
        // hidden icon never flashes up.
        icons.apply()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await model.run() }
        if !Self.wasOpenedAtLogin { showMainWindow() }
    }

    /// Opening the app again, e.g. from Spotlight, always brings up the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { model.saveNow() }

    func showMainWindow() {
        let window = mainWindow ?? makeMainWindow()
        mainWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func makeMainWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Audiolyzer"
        let content = NSHostingController(rootView: EqualizerView(model: model))
        content.sizingOptions = .minSize // by default the window shrinks to fit
        window.contentViewController = content
        window.setContentSize(NSSize(width: 860, height: 680))
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("equalizer")
        return window
    }

    private static func setDockIcon(_ isVisible: Bool) {
        let window = NSApp.keyWindow
        NSApp.setActivationPolicy(isVisible ? .regular : .accessory)
        // Changing this sends the app to the background, which would hide the
        // settings window right after the switch was clicked.
        guard let window else { return }
        DispatchQueue.main.async {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    private static var wasOpenedAtLogin: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
