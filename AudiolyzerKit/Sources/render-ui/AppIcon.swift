import AppKit
import EQCore
import SwiftUI

/// The app icon: an EQ curve with one handle on its peak.
struct AppIcon: View {
    /// Apple's grid: the shape fills 824 of 1024 points.
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 186, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.24, green: 0.60, blue: 1), Color(red: 0.03, green: 0.27, blue: 0.80)], startPoint: .top, endPoint: .bottom))
            Canvas { context, size in
                let response = FrequencyResponse(
                    EQSettings(bands: [Band(frequency: 110, gain: -7, q: 0.8), Band(frequency: 1_900, gain: 9.5, q: 1.1), Band(kind: .highShelf, frequency: 9_000, gain: 2.5, q: 0.7)]),
                    sampleRate: 48_000)
                let points = FrequencyResponse.frequencies(count: 300, from: 20, to: 20_000).enumerated().map { index, frequency in
                    CGPoint(x: size.width * Double(index) / 299, y: size.height * (0.52 - response.gain(at: frequency) / 34))
                }
                var area = Path()
                area.addLines([CGPoint(x: 0, y: size.height)] + points + [CGPoint(x: size.width, y: size.height)])
                context.fill(area, with: .color(.white.opacity(0.2)))
                context.stroke(Path { $0.addLines(points) }, with: .color(.white), style: StrokeStyle(lineWidth: 44, lineCap: .round, lineJoin: .round))
                let peak = points.min { $0.y < $1.y }!
                let handle = Path(ellipseIn: CGRect(x: peak.x - 70, y: peak.y - 70, width: 140, height: 140))
                context.fill(handle, with: .color(.white))
                context.fill(Path(ellipseIn: CGRect(x: peak.x - 36, y: peak.y - 36, width: 72, height: 72)), with: .color(Color(red: 0.05, green: 0.35, blue: 0.9)))
            }
            .clipShape(RoundedRectangle(cornerRadius: 186, style: .continuous))
        }
        .frame(width: 824, height: 824)
        .shadow(color: .black.opacity(0.25), radius: 12, y: 10)
        .frame(width: 1_024, height: 1_024)
    }

    /// Writes an `AppIcon.appiconset` with every size macOS asks for.
    static func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var entries: [[String: String]] = []
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let name = "icon-\(points)@\(scale)x.png"
                let renderer = ImageRenderer(content: AppIcon().scaleEffect(Double(pixels) / 1_024).frame(width: Double(pixels), height: Double(pixels)))
                guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: folder.appending(path: name))
                entries.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
            }
        }
        let contents: [String: Any] = ["images": entries, "info": ["author": "xcode", "version": 1]]
        try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appending(path: "Contents.json"))
    }
}
