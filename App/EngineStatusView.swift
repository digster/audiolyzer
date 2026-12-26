import AudioEngine
import SwiftUI

/// Test panel for the pass-through phase. The real interface comes later.
///
/// Takes plain values instead of the model, so any state can be previewed or
/// drawn to an image without touching the audio system.
struct EngineStatusView: View {
    let snapshot: EngineSnapshot
    @Binding var isEnabled: Bool
    @Binding var scope: TapScope

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Pass sound through Audiolyzer").font(.headline).accessibilityHidden(true)
                Spacer()
                Toggle("Pass sound through Audiolyzer", isOn: $isEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }

            // Only the symbol is orange: orange text is too faint on white.
            Label {
                Text(status.text).foregroundStyle(status.needsAttention ? .primary : .secondary)
            } icon: {
                Image(systemName: status.symbol).foregroundStyle(status.needsAttention ? .orange : .secondary)
            }
            .fixedSize(horizontal: false, vertical: true)

            Picker("Capture", selection: $scope) {
                Text("This output only").tag(TapScope.currentDevice)
                Text("All apps").tag(TapScope.allApps)
            }
            .pickerStyle(.segmented)

            Divider()
            measurements

            HStack {
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private var measurements: some View {
        let meters = snapshot.meters
        let isPlaying = snapshot.state == .playing
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            row("Output", snapshot.device?.name ?? "None")
            row("Sample rate", snapshot.device.map { "\($0.sampleRate.formatted()) Hz" } ?? "None")
            row("Added delay", isPlaying ? (meters.addedDelaySeconds * 1_000).formatted(.number.precision(.fractionLength(1))) + " ms" : "Not playing")
            row("Skipped audio", "\(meters.discontinuities)")
            row("Late callbacks", "\(snapshot.overloads)")
            row("Short silent gaps", "\(meters.shortGaps)")
        }
        .monospacedDigit()
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    private var status: (text: LocalizedStringKey, symbol: String, needsAttention: Bool) {
        switch snapshot.state {
        case .off: ("Off. Your Mac plays sound normally.", "power", false)
        case .switching: ("Switching output…", "arrow.triangle.2.circlepath", false)
        case .idle: ("Ready. Nothing is playing.", "moon.zzz", false)
        case .listening(missingAudio: false): ("Ready. Play something to begin.", "ear", false)
        case .listening(missingAudio: true):
            ("No sound is reaching Audiolyzer. If something is playing, allow Audiolyzer in System Settings > Privacy & Security > Screen & System Audio Recording.", "exclamationmark.triangle", true)
        case .playing: ("Playing through Audiolyzer.", "waveform", false)
        case .callMode: ("Paused while the headset is in call mode.", "phone", false)
        case .failed(let reason): ("Stopped, and your Mac plays sound normally. \(reason)", "exclamationmark.triangle", true)
        }
    }
}
