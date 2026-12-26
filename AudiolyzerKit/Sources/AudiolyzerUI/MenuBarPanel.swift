import EQCore
import SwiftUI

/// The quick controls behind the menu bar icon.
public struct MenuBarPanel: View {
    @Bindable var model: EqualizerModel
    let openMainWindow: () -> Void
    let openSettings: () -> Void

    public init(model: EqualizerModel, openMainWindow: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.model = model
        self.openMainWindow = openMainWindow
        self.openSettings = openSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                DeviceLabel(model: model)
                Spacer()
                Toggle("Equalizer", isOn: $model.isEnabled).toggleStyle(.switch).labelsHidden()
            }
            AttentionBanner(state: model.state)
            CurveView(
                response: model.response, settings: .constant(model.settings), selection: .constant(nil),
                isActive: model.isEnabled && !model.isBypassed, showsLabels: false
            )
            .frame(height: 90)
            .background(.quaternary.opacity(0.5))
            .clipShape(.rect(cornerRadius: 8))

            HStack {
                Picker("Preset", selection: Binding(get: { model.profile.presetID }, set: { model.select($0) })) {
                    Text("Flat").tag(UUID?.none)
                    ForEach(model.library.presets) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle("Bypass", isOn: $model.isBypassed).toggleStyle(.button).disabled(!model.isEnabled)
            }
            Divider()
            HStack {
                Button("Open Audiolyzer", action: openMainWindow)
                Spacer()
                Button("Settings", systemImage: "gearshape", action: openSettings).labelStyle(.iconOnly).help("Settings")
                Button("Quit", systemImage: "power") { NSApp.terminate(nil) }.labelStyle(.iconOnly).help("Quit Audiolyzer")
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}
