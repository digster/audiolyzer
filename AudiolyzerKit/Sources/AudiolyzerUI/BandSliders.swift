import EQCore
import SwiftUI

/// The simple view: one vertical slider per band, low to high.
struct BandSliders: View {
    @Binding var settings: EQSettings

    var body: some View {
        // Sorted for display only. The stored order stays as it was imported.
        let order = settings.bands.indices.sorted { settings.bands[$0].frequency < settings.bands[$1].frequency }
        GeometryReader { geometry in
            let width = max(geometry.size.width / Double(max(order.count, 1)), 52)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(order, id: \.self) { index in
                        column($settings.bands[index]).frame(width: width)
                    }
                }
                .frame(height: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .overlay {
            if settings.bands.isEmpty {
                ContentUnavailableView(
                    "No bands", systemImage: "slider.vertical.3",
                    description: Text("Switch to Advanced to add one, or pick a preset."))
            }
        }
    }

    private func column(_ band: Binding<Band>) -> some View {
        let value = band.wrappedValue
        return VStack(spacing: 8) {
            Text(value.kind.usesGain ? Format.gain(value.gain) : value.kind == .lowPass ? "Low" : "High")
                .foregroundStyle(value.gain == 0 || !value.kind.usesGain ? .secondary : .primary)
            GainSlider(
                gain: band.gain, label: "\(Format.frequency(value.frequency)), \(value.kind.title)",
                isAdjustable: value.kind.usesGain)
            Text(Format.shortFrequency(value.frequency)).foregroundStyle(.secondary)
        }
        .font(.callout)
        .monospacedDigit()
        .opacity(value.isEnabled ? 1 : 0.4)
    }
}

/// A vertical slider with zero in the middle. Double-click resets it.
struct GainSlider: View {
    private static let range = 12.0
    private static let thumb = 18.0

    @Binding var gain: Double
    let label: String
    var isAdjustable = true
    @FocusState private var isFocused: Bool

    var body: some View {
        GeometryReader { geometry in
            let travel = max(geometry.size.height - Self.thumb, 1)
            // Presets can go beyond the slider's range; the thumb then rests at the end.
            let shown = min(max(gain, -Self.range), Self.range)
            let y = Self.thumb / 2 + travel * (0.5 - shown / (2 * Self.range))
            let middle = geometry.size.height / 2
            ZStack(alignment: .top) {
                Capsule().fill(.quaternary).frame(width: 4)
                Rectangle().fill(.tertiary).frame(width: 14, height: 1).offset(y: middle)
                if isAdjustable {
                    Capsule().fill(.tint).frame(width: 4, height: abs(y - middle)).offset(y: min(y, middle))
                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                        .overlay(Circle().strokeBorder(.black.opacity(0.18), lineWidth: 0.5)) // visible on white
                        .overlay(Circle().strokeBorder(.tint, lineWidth: isFocused ? 3 : 0))
                        .frame(width: Self.thumb, height: Self.thumb)
                        .offset(y: y - Self.thumb / 2)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let position = (drag.location.y - Self.thumb / 2) / travel
                    let value = (0.5 - position) * 2 * Self.range
                    gain = CurveView.snapped(min(max(value, -Self.range), Self.range))
                },
                isEnabled: isAdjustable
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { if isAdjustable { gain = 0 } })
        }
        .frame(minHeight: 80)
        .focusable(isAdjustable)
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            step(press.key == .upArrow ? 0.5 : -0.5)
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(isAdjustable ? "\(Format.gain(gain)) decibels" : "Edit in Advanced")
        .accessibilityAdjustableAction { step($0 == .increment ? 0.5 : -0.5) }
        .help(isAdjustable ? "Double-click to reset" : "Edit this filter in Advanced")
    }

    private func step(_ change: Double) {
        guard isAdjustable else { return }
        gain = min(max(gain + change, Band.gainRange.lowerBound), Band.gainRange.upperBound)
    }
}
