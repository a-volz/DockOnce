// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "DockOnceCore", platforms: [.macOS(.v15)], targets: [
    .target(name: "DockOnceCore", path: "Sources/Core"),
    .testTarget(name: "CoreTests", dependencies: ["DockOnceCore"], path: "Tests")
])
