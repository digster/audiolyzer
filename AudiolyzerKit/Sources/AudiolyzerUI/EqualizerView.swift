import AudioEngine
import EQCore
import SwiftUI

/// The main window.
public struct EqualizerView: View {
    enum Mode: String, CaseIterable { case simple = "Simple", advanced = "Advanced" }

    @Bindable var model: EqualizerModel
    @AppStorage private var mode: Mode
    @State private var selection: Band.ID?
    private let spectrum: SpectrumAnalyzer

    public init(model: EqualizerModel) { self.init(model: model, defaults: .standard) }

    /// `spectrum` is only passed in to draw a picture of the window.
    init(model: EqualizerModel, defaults: UserDefaults, spectrum: SpectrumAnalyzer = SpectrumAnalyzer()) {
        self.model = model
        self.spectrum = spectrum
        _mode = AppStorage(wrappedValue: .simple, "editorMode", store: defaults)
    }

    public var body: some View {
        VStack(spacing: 16) {
            header
            AttentionBanner(state: model.state)
            CurveView(
                response: model.response, settings: $model.settings, selection: $selection,
                isActive: model.isEnabled && !model.isBypassed, isEditable: mode == .advanced,
                spectrum: SpectrumView(model: model, analyzer: spectrum)
            )
            .background(.background.secondary)
            .clipShape(.rect(cornerRadius: 10))
            .frame(minHeight: 180)

            HStack {
                Picker("Editor", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                preamp
            }

            Group {
                switch mode {
                case .simple: BandSliders(settings: $model.settings)
                case .advanced:
                    BandTable(settings: $model.settings, selection: $selection)
                        .background(.background.secondary)
                        .clipShape(.rect(cornerRadius: 10))
                }
            }
            .frame(minHeight: 180)
        }
        .padding(20)
        .frame(minWidth: 720, minHeight: 600)
        .dropDestination(for: URL.self) { urls, _ in
            model.importPresets(from: urls)
            return !urls.isEmpty
        }
        .sheet(isPresented: Binding(get: { !model.hasSeenWelcome }, set: { if !$0 { model.hasSeenWelcome = true } })) {
            WelcomeView(model: model)
        }
        .alert("Audiolyzer", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.notice ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            DeviceLabel(model: model)
            Spacer()
            PresetMenu(model: model)
            Toggle("Bypass", isOn: $model.isBypassed)
                .toggleStyle(.button)
                .keyboardShortcut("b")
                .disabled(!model.isEnabled)
                .help("Hear the sound without the EQ, at the same loudness")
            Toggle("Equalizer", isOn: $model.isEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .help(model.isEnabled ? "Turn the equalizer off" : "Turn the equalizer on")
        }
    }

    private var preamp: some View {
        HStack(spacing: 10) {
            if model.isLimiting {
                Label("Limiting", systemImage: "gauge.with.dots.needle.100percent")
                    .foregroundStyle(.secondary)
                    .help("The sound is too loud at times, so peaks are being turned down. Lower the preamp to avoid this.")
            }
            Text("Preamp")
            Slider(value: preampLevel, in: Preamp.range) { Text("Preamp") }
                .labelsHidden()
                .frame(width: 140)
                .disabled(model.settings.preamp == .automatic)
            Text("\(Format.gain(model.response.preampGain)) dB")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .trailing)
            Toggle("Automatic", isOn: isPreampAutomatic)
                .toggleStyle(.checkbox)
                .help("Lowers the volume just enough that boosts can’t distort")
        }
    }

    private var preampLevel: Binding<Double> {
        Binding(
            get: { model.response.preampGain },
            set: { model.settings.preamp = .manual(($0 * 10).rounded() / 10) })
    }
    private var isPreampAutomatic: Binding<Bool> {
        Binding(
            get: { model.settings.preamp == .automatic },
            // Turning it off starts from the current level, so nothing jumps.
            set: { model.settings.preamp = $0 ? .automatic : .manual((model.response.preampGain * 10).rounded(.down) / 10) })
    }
}
