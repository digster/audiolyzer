// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AudiolyzerKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "AudioEngine", targets: ["AudioEngine"]),
    ],
    targets: [
        // Bands, curves, presets. No audio or interface code.
        .target(name: "EQCore"),
        // Everything that runs on the real-time audio thread. Plain C, so the
        // Swift runtime (reference counting, allocation) can never get involved.
        .target(
            name: "RenderKernel",
            linkerSettings: [.linkedFramework("CoreAudio")]
        ),
        // Tap and device lifecycle, plus the state machine that drives it.
        .target(name: "AudioEngine", dependencies: ["EQCore", "RenderKernel"]),
        .testTarget(name: "EQCoreTests", dependencies: ["EQCore"], resources: [.copy("Resources")]),
        .testTarget(name: "RenderKernelTests", dependencies: ["RenderKernel"]),
        .testTarget(name: "AudioEngineTests", dependencies: ["AudioEngine"]),
    ],
    swiftLanguageModes: [.v6]
)
