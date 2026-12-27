import AudioEngine
import SwiftUI

/// What the engine is doing, in words.
struct Status {
    var text: String
    var symbol: String
    var needsAttention = false

    init(_ state: EngineState, isBypassed: Bool) {
        switch state {
        case .off: self.init("Off", "power")
        case .switching: self.init("Switching output…", "arrow.triangle.2.circlepath")
        case .idle, .listening(missingAudio: false): self.init("Ready", "checkmark.circle")
        case .listening(missingAudio: true):
            self.init(
                "No sound is reaching Audiolyzer. If something is playing, allow Audiolyzer under System Audio Recording.",
                "exclamationmark.triangle.fill", needsAttention: true)
        case .playing where isBypassed: self.init("Playing without EQ", "waveform.slash")
        case .playing: self.init("Playing with EQ", "waveform")
        case .callMode: self.init("Paused during your call", "phone.fill")
        case .failed(let reason):
            self.init("Stopped, and your Mac plays sound normally. \(reason).", "exclamationmark.triangle.fill", needsAttention: true)
        }
    }

    private init(_ text: String, _ symbol: String, needsAttention: Bool = false) {
        self.text = text
        self.symbol = symbol
        self.needsAttention = needsAttention
    }
}

/// The output device and the current status, for the top of a panel.
struct DeviceLabel: View {
    let model: EqualizerModel

    var body: some View {
        let status = Status(model.state, isBypassed: model.isBypassed)
        HStack(spacing: 10) {
            Image(systemName: Self.symbol(for: model.device?.name ?? ""))
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.device?.name ?? "No output").font(.headline).lineLimit(1)
                Label(status.needsAttention ? "Needs attention" : status.text, systemImage: status.symbol)
                    .labelStyle(.titleOnly)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// A guess from the name, which is all that is known about most devices.
    static func symbol(for name: String) -> String {
        let name = name.lowercased()
        if name.contains("airpods") { return "airpods" }
        if ["wh-", "headphone", "headset", "beats"].contains(where: name.contains) { return "headphones" }
        if ["wf-", "earbud", "buds"].contains(where: name.contains) { return "earbuds" }
        if name.contains("macbook") { return "laptopcomputer" }
        return "hifispeaker"
    }
}

/// Explains a problem and offers the way to fix it.
struct AttentionBanner: View {
    let state: EngineState

    var body: some View {
        let status = Status(state, isBypassed: false)
        if status.needsAttention {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                // Only the symbol is orange: orange text is too faint on white.
                Image(systemName: status.symbol).foregroundStyle(.orange)
                Text(status.text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if case .listening = state {
                    Link("Open Settings", destination: URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture")!)
                        .buttonStyle(.bordered)
                }
            }
            .padding(12)
            .background(.orange.opacity(0.12), in: .rect(cornerRadius: 10))
            .accessibilityElement(children: .combine)
        }
    }
}
