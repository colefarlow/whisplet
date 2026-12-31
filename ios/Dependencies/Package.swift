// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "WhispletIOSDependencies",
    platforms: [.iOS(.v17)],
    products: [.library(name: "RuntimeDependencies", targets: ["RuntimeDependencies"])],
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", revision: "2d6c42ca5f3accc0faf9fee9e0fff5b9b2cf6042", traits: ["Diarizer"])],
    targets: [
        // Built from the pinned llama.cpp source by script/prepare-ios-llama.sh;
        // upstream release frameworks no longer include the Simulator slice.
        .binaryTarget(name: "llama", path: "build/llama.xcframework"),
        .target(name: "RuntimeDependencies", dependencies: ["llama", .product(name: "FluidAudio", package: "FluidAudio")])
    ]
)
