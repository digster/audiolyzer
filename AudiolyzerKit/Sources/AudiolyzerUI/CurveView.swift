import EQCore
import SwiftUI

/// Converts between sound and position on the graph.
struct CurveScale {
    static let frequencies = 20.0...20_000.0
    var size: CGSize
    var range: Double // dB above and below the centre line

    func x(_ frequency: Double) -> Double {
        size.width * log(frequency / Self.frequencies.lowerBound) / log(1_000)
    }
    func y(_ gain: Double) -> Double { size.height * (0.5 - gain / (2 * range)) }
    func frequency(_ x: Double) -> Double {
        Self.frequencies.lowerBound * pow(1_000, min(max(x / size.width, 0), 1))
    }
    func gain(_ y: Double) -> Double { min(max((0.5 - y / size.height) * 2 * range, -range), range) }

    /// The smallest range that fits everything, so the graph is never cramped.
    static func range(for settings: EQSettings, response: FrequencyResponse) -> Double {
        let gains = settings.bands.filter(\.kind.usesGain).map { abs($0.gain) } + [response.peakGain]
        return [12.0, 18].first { $0 >= (gains.max() ?? 0) + 1 } ?? 27
    }
}

/// The frequency response, with a spectrum behind it and, optionally, handles.
struct CurveView: View {
    let response: FrequencyResponse
    @Binding var settings: EQSettings
    @Binding var selection: Band.ID?
    var isActive = true
    var isEditable = false
    var showsLabels = true
    var spectrum: SpectrumView?

    /// Fixed during a drag. Otherwise the graph would rescale under the pointer.
    @State private var dragRange: Double?

    var body: some View {
        GeometryReader { geometry in
            let range = dragRange ?? CurveScale.range(for: settings, response: response)
            let scale = CurveScale(size: geometry.size, range: range)
            ZStack(alignment: .topLeading) {
                grid(scale)
                spectrum
                curve(scale)
                if isEditable { handles(scale) }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { location in if isEditable { addBand(at: location, scale) } }
            .onTapGesture { if isEditable { selection = nil } }
            .coordinateSpace(.named("curve"))
        }
        .accessibilityElement(children: isEditable ? .contain : .ignore)
        .accessibilityLabel("Frequency response")
    }

    // MARK: Drawing

    private func grid(_ scale: CurveScale) -> some View {
        Canvas { context, size in
            let step = scale.range > 18 ? 9.0 : 6
            for gain in stride(from: -scale.range + (scale.range.truncatingRemainder(dividingBy: step)), through: scale.range, by: step) {
                let y = scale.y(gain)
                context.stroke(
                    Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                    with: .color(.primary.opacity(gain == 0 ? 0.25 : 0.08)))
                if showsLabels, abs(gain) < scale.range {
                    context.draw(
                        Text(gain == 0 ? "0 dB" : Format.gain(gain).replacing(".0", with: "")).font(.caption).foregroundStyle(.secondary),
                        at: CGPoint(x: 6, y: y - 2), anchor: .bottomLeading)
                }
            }
            for frequency in [50.0, 100, 200, 500, 1_000, 2_000, 5_000, 10_000] {
                let x = scale.x(frequency)
                context.stroke(
                    Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                    with: .color(.primary.opacity(0.08)))
                if showsLabels {
                    context.draw(
                        Text(Format.shortFrequency(frequency)).font(.caption).foregroundStyle(.secondary),
                        at: CGPoint(x: x + 4, y: size.height - 4), anchor: .bottomLeading)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func curve(_ scale: CurveScale) -> some View {
        let count = max(Int(scale.size.width / 2), 2)
        let points = FrequencyResponse.frequencies(count: count, from: 20, to: 20_000).map {
            CGPoint(x: scale.x($0), y: scale.y(response.gain(at: $0)))
        }
        let line = Path { $0.addLines(points) }
        let area = Path { path in
            path.addLines([CGPoint(x: 0, y: scale.y(0))] + points + [CGPoint(x: scale.size.width, y: scale.y(0))])
            path.closeSubpath()
        }
        let tint = isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
        return ZStack {
            area.fill(tint.opacity(0.18))
            line.stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Editing

    private func handles(_ scale: CurveScale) -> some View {
        ForEach($settings.bands) { $band in
            BandHandle(band: $band, isSelected: selection == band.id, number: number(of: band)) {
                selection = band.id
            } onDelete: {
                settings.bands.removeAll { $0.id == band.id }
            }
            .position(x: scale.x(band.frequency), y: scale.y(band.kind.usesGain ? band.gain : 0))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("curve"))
                    .onChanged { drag in
                        dragRange = scale.range
                        selection = band.id
                        band.frequency = scale.frequency(drag.location.x).rounded()
                        if band.kind.usesGain { band.gain = Self.snapped(scale.gain(drag.location.y)) }
                    }
                    .onEnded { _ in dragRange = nil }
            )
        }
    }

    private func number(of band: Band) -> Int { (settings.bands.firstIndex { $0.id == band.id } ?? 0) + 1 }

    private func addBand(at location: CGPoint, _ scale: CurveScale) {
        guard settings.bands.count < EQSettings.maximumBands else { return }
        let band = Band(
            frequency: scale.frequency(location.x).rounded(), gain: Self.snapped(scale.gain(location.y)), q: 1)
        settings.bands.append(band)
        selection = band.id
    }

    /// Tenths of a dB, with a small catch at zero.
    static func snapped(_ gain: Double) -> Double { abs(gain) < 0.25 ? 0 : (gain * 10).rounded() / 10 }
}

/// A draggable dot for one band. Arrow keys move it, Delete removes it.
private struct BandHandle: View {
    @Binding var band: Band
    let isSelected: Bool
    let number: Int
    let onSelect: () -> Void
    let onDelete: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Text("\(number)")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(width: 22, height: 22)
            .background(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.background), in: .circle)
            .overlay(Circle().strokeBorder(.tint, lineWidth: isFocused ? 3 : 1.5))
            .opacity(band.isEnabled ? 1 : 0.4)
            .contentShape(Circle().inset(by: -6)) // easier to grab
            .onTapGesture(perform: onSelect)
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onChange(of: isFocused) { if isFocused { onSelect() } }
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], action: move)
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                onDelete()
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel("Band \(number), \(band.kind.title), \(Format.frequency(band.frequency))")
            .accessibilityValue(band.kind.usesGain ? "\(Format.gain(band.gain)) decibels" : "No gain")
            .accessibilityAdjustableAction { direction in changeGain(by: direction == .increment ? 0.5 : -0.5) }
    }

    private func move(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .upArrow: changeGain(by: 0.5)
        case .downArrow: changeGain(by: -0.5)
        case .rightArrow: band.frequency = (band.frequency * pow(2, 1 / 12)).rounded()
        default: band.frequency = (band.frequency / pow(2, 1 / 12)).rounded()
        }
        band = band.clamped
        return .handled
    }

    private func changeGain(by step: Double) {
        guard band.kind.usesGain else { return }
        band.gain += step
        band = band.clamped
    }
}
