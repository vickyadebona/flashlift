// swift-tools-version:5.9
import PackageDescription

// Runs the app's editing engine on the Mac, without Xcode. The iPhone app itself is FlashLift.xcodeproj.
let package = Package(
    name: "flashlift",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "flashlift", path: ".", exclude: ["App/Library", "App/Views", "App/FlashLiftApp.swift", "App/Assets.xcassets", "Design", "Tests", "samples", "FlashLift.xcodeproj", "Info.plist", "LICENSE", "README.md"], sources: ["App/Engine", "Tools"]),
        .testTarget(name: "FlashLiftTests", dependencies: ["flashlift"], path: "Tests"),
    ]
)
