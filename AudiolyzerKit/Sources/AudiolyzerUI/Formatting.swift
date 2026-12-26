import EQCore
import SwiftUI

enum Format {
    /// "63", "2.4k"
    static func shortFrequency(_ hertz: Double) -> String {
        hertz < 1_000
            ? hertz.formatted(.number.precision(.fractionLength(0)))
            : (hertz / 1_000).formatted(.number.precision(.fractionLength(0...1))) + "k"
    }
    /// "2,448 Hz"
    static func frequency(_ hertz: Double) -> String {
        hertz.formatted(.number.precision(.fractionLength(0))) + " Hz"
    }
    /// "+6.9", "0.0", "−3.2"
    static func gain(_ decibels: Double) -> String {
        // Avoids "-0.0".
        let rounded = (decibels * 10).rounded() / 10 + 0
        return rounded.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
    }
}

extension FilterKind {
    var title: String {
        switch self {
        case .peak: "Peak"
        case .lowShelf: "Low Shelf"
        case .highShelf: "High Shelf"
        case .lowPass: "Low Pass"
        case .highPass: "High Pass"
        }
    }
}
