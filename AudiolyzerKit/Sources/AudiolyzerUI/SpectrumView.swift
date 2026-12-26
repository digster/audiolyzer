import SwiftUI

/// What is playing right now, drawn behind the curve. Only works while a window
/// can be seen, and not at all with Reduce Motion.
struct SpectrumView: View {
    let model: EqualizerModel
    @State private var analyzer: SpectrumAnalyzer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: EqualizerModel, analyzer: SpectrumAnalyzer = SpectrumAnalyzer()) {
        self.model = model
        _analyzer = State(initialValue: analyzer)
    }

    var body: some View {
        Canvas { context, size in
            guard !analyzer.isSilent else { return }
            let step = size.width / Double(analyzer.levels.count - 1)
            var path = Path()
            path.move(to: CGPoint(x: 0, y: size.height))
            for (index, level) in analyzer.levels.enumerated() {
                path.addLine(to: CGPoint(x: Double(index) * step, y: size.height * (1 - Double(level) * 0.92)))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.closeSubpath()
            context.fill(path, with: .color(.primary.opacity(0.1)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                let isBusy = await update()
                try? await Task.sleep(for: isBusy ? .milliseconds(40) : .milliseconds(400))
            }
        }
    }

    /// Returns whether there is anything to animate.
    private func update() async -> Bool {
        guard EqualizerModel.isAnyWindowVisible else { return false }
        if let output = await model.recentOutput(count: SpectrumAnalyzer.sampleCount) {
            analyzer.update(with: output.samples, sampleRate: output.sampleRate)
            return true
        }
        guard !analyzer.isSilent else { return false }
        analyzer.fade()
        return true
    }
}
