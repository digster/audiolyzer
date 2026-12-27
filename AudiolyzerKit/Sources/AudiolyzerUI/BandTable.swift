import EQCore
import SwiftUI

/// The advanced view's list: every value of every band, editable by typing.
struct BandTable: View {
    @Binding var settings: EQSettings
    @Binding var selection: Band.ID?

    private static let columns = (number: 48.0, kind: 130.0, value: 96.0)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Band").frame(width: Self.columns.number, alignment: .leading)
                Text("Type").frame(width: Self.columns.kind, alignment: .leading)
                Text("Frequency").frame(width: Self.columns.value, alignment: .trailing)
                Text("Gain").frame(width: Self.columns.value, alignment: .trailing)
                Text("Q").frame(width: Self.columns.value, alignment: .trailing)
                Spacer()
                Button("Add Band", systemImage: "plus", action: add)
                    .disabled(settings.bands.count >= EQSettings.maximumBands)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array($settings.bands.enumerated()), id: \.element.id) { index, $band in
                            row(index + 1, $band)
                                .background(selection == band.id ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.clear))
                                .contentShape(Rectangle())
                                .onTapGesture { selection = band.id }
                                .id(band.id)
                        }
                    }
                }
                .onChange(of: selection) { if let selection { proxy.scrollTo(selection) } }
            }
        }
        .overlay {
            if settings.bands.isEmpty {
                ContentUnavailableView(
                    "No bands", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                    description: Text("Add a band, or double-click the graph."))
            }
        }
    }

    private func row(_ number: Int, _ band: Binding<Band>) -> some View {
        HStack(spacing: 12) {
            Toggle("\(number)", isOn: band.isEnabled)
                .toggleStyle(.checkbox)
                .accessibilityLabel("Use band \(number)")
                .frame(width: Self.columns.number, alignment: .leading)
            Picker("Type of band \(number)", selection: band.kind) {
                ForEach(FilterKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: Self.columns.kind)
            field("Frequency of band \(number)", band.frequency, Band.frequencyRange, unit: "Hz", digits: 0...1)
            field("Gain of band \(number)", band.gain, Band.gainRange, unit: "dB", digits: 1...1)
                .opacity(band.wrappedValue.kind.usesGain ? 1 : 0)
                .disabled(!band.wrappedValue.kind.usesGain)
            field("Q of band \(number)", band.q, Band.qRange, unit: "", digits: 2...2)
            Spacer()
            Button("Remove band \(number)", systemImage: "minus.circle") {
                let id = band.wrappedValue.id
                settings.bands.removeAll { $0.id == id }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Remove this band")
        }
        .monospacedDigit()
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    private func field(
        _ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, unit: String, digits: ClosedRange<Int>
    ) -> some View {
        HStack(spacing: 4) {
            TextField(
                label,
                value: Binding(
                    get: { value.wrappedValue },
                    set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }),
                format: .number.precision(.fractionLength(digits)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary).frame(width: 20, alignment: .leading) }
        }
        .frame(width: Self.columns.value)
    }

    private func add() {
        let band = Band(frequency: 1_000, gain: 0, q: 1)
        settings.bands.append(band)
        selection = band.id
    }
}
