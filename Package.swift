// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Claudio",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.0.0"),
        // Parakeet, the other dictation engine. Speech recognition only: no
        // trait, so neither its voices nor its bundled Rust library come in.
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.8", traits: [])
    ],
    targets: [
        .executableTarget(
            name: "Claudio",
            dependencies: ["KeyboardShortcuts", "FluidAudio"]
        ),
        .testTarget(
            name: "ClaudioTests",
            dependencies: ["Claudio"]
        )
    ]
)
