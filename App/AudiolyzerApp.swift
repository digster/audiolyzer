import SwiftUI

@main
struct AudiolyzerApp: App {
    @State private var model = EngineModel()

    var body: some Scene {
        Window("Audiolyzer", id: "main") {
            statusView
                .onAppear { NSApp.activate() } // menu bar apps open behind other windows
        }
        .windowResizability(.contentSize)

        MenuBarExtra("Audiolyzer", systemImage: "slider.vertical.3") {
            statusView
        }
        .menuBarExtraStyle(.window)
    }

    private var statusView: some View {
        EngineStatusView(snapshot: model.snapshot, isEnabled: $model.isEnabled, scope: $model.scope)
    }
}
