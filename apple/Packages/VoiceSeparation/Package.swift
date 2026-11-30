// swift-tools-version: 6.2
// EC Pad's one outside dependency (owner-approved 2026-11-24, for Label Speakers only): FluidAudio's
// offline speaker diarizer, pinned to an exact release. This local package exists so the app can ask
// for FluidAudio's `Diarizer` trait alone: XcodeGen cannot write package traits, and without them
// FluidAudio links its text-to-speech code and a prebuilt Rust text-processing framework the
// diarizer never uses. Nothing else of FluidAudio (speech recognition, TTS, VAD) is called.
import PackageDescription

let package = Package(
    name: "VoiceSeparation",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "VoiceSeparation", targets: ["VoiceSeparation"]),
    ],
    dependencies: [
        // v0.18.4 (2026-11-19, e0c6103b). The 2026-11-24 trial ran main @ e2ea498 (18 commits later);
        // none of those commits touch the diarizer, its models or its model revision.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.4", traits: ["Diarizer"]),
    ],
    targets: [
        .target(
            name: "VoiceSeparation",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
