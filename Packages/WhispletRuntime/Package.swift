// swift-tools-version: 6.2
import PackageDescription

// WhispletRuntime — Whisplet's local inference package.
//
// Owns Parakeet ASR (FluidAudio / Core ML, in-process) and the two llama.cpp
// text models it starts as its own loopback child processes. Owns nothing else:
// no SwiftUI, no recording, no permissions, no clipboard, no insertion, no
// history.
//
// FluidAudio is pinned to an exact revision so the build is reproducible and the
// package stays portable — it does not depend on a checkout sitting next to it
// on a developer’s disk. The pin is main after v0.17.7 because the CTC keyword-spotter
// padding fix (#1003) and its memory fix (#1034) are not in a release yet.
//
// traits: ["Diarizer"] keeps Sortformer for Meetings and opts OUT of the other
// default traits: NemoTextProcessing (text normalization is S1-mini's job) and
// TTS (Whisplet never speaks). An empty list would drop the diarizer too.
//
// Measured, not assumed: SwiftPM still RESOLVES the NemoTextProcessing binary
// target with the trait off, downloading its xcframework from a GitHub release.
// So the first BUILD needs network. Inference does not: transcription runs with
// ModelHub.offlineMode = true against local model files.
let package = Package(
    name: "WhispletRuntime",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "WhispletRuntime", targets: ["WhispletRuntime"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            revision: "2d6c42ca5f3accc0faf9fee9e0fff5b9b2cf6042",
            traits: ["Diarizer"]
        )
    ],
    targets: [
        .target(
            name: "WhispletRuntime",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]
        )
    ]
)
