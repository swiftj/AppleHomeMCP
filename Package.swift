// swift-tools-version: 5.9
import PackageDescription

// The app itself is built by AppleHomeMCP.xcodeproj. This package exists so the
// HomeKit-free core in AppleHomeMCP/Core can be unit-tested with `swift test`,
// which needs no code signing. The same files are compiled into the app target
// through the project's folder-synchronized group.
let package = Package(
    name: "AppleHomeCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AppleHomeCore", targets: ["AppleHomeCore"])
    ],
    targets: [
        .target(name: "AppleHomeCore", path: "AppleHomeMCP/Core"),
        .testTarget(name: "AppleHomeCoreTests", dependencies: ["AppleHomeCore"], path: "Tests/AppleHomeCoreTests")
    ]
)
