// swift-tools-version: 6.0
// SelfDriveKit: the owner's in-app side of JC Pad's self-driving feedback loop. Send feedback
// (typed, dictated or a screen recording), follow it in the Changelog, answer the agent's
// questions. Talks to the Personal OS backend (docs/backend-api.md, "Feedback") with the app key.
// No third-party dependencies.
import PackageDescription

let package = Package(
    name: "SelfDriveKit",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "SelfDriveKit", targets: ["SelfDriveKit"]),
    ],
    targets: [
        .target(name: "SelfDriveKit"),
        .testTarget(name: "SelfDriveKitTests", dependencies: ["SelfDriveKit"]),
    ],
    swiftLanguageModes: [.v5]
)
