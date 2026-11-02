// swift-tools-version: 6.0
// BLECore holds all the logic that is easy to get wrong (decoding, diffing,
// matching, exporting). It only uses Foundation, so `swift test` runs it on a
// Mac without a phone or Bluetooth.
import PackageDescription

let package = Package(
    name: "BLECore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "BLECore", targets: ["BLECore"]),
    ],
    targets: [
        .target(
            name: "BLECore",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "BLECoreTests",
            dependencies: ["BLECore"]
        ),
    ]
)
