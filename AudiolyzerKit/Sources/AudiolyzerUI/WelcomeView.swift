import SwiftUI

/// Explains the permission before macOS asks for it.
struct WelcomeView: View {
    let model: EqualizerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Shape how your Mac sounds").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 16) {
                point(
                    "waveform", "macOS will ask to record system audio",
                    "Audiolyzer needs this to adjust the sound. It works on the sound as it plays, and never saves or sends it. macOS shows its recording indicator while the equalizer is active.")
                point(
                    "headphones", "Each output keeps its own sound",
                    "Switch between headphones and speakers, and the right preset comes back by itself.")
                if usesSonyHeadphones {
                    point(
                        "iphone", "Turn off the EQ in Sony’s phone app",
                        "Your headphones apply it on top of this one, so the two would add up.")
                }
            }
            HStack {
                Spacer()
                Button("Not Now") { model.hasSeenWelcome = true }
                Button("Turn On") {
                    model.hasSeenWelcome = true
                    model.isEnabled = true
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 460)
    }

    private var usesSonyHeadphones: Bool {
        let name = model.device?.name.uppercased() ?? ""
        return name.contains("WH-") || name.contains("WF-")
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
