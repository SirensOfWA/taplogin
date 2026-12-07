// swift-tools-version:5.9
// TapLoginCore: the wire protocol, crypto and framing shared by the macOS
// companion and the iPhone app. Pure Apple frameworks (CryptoKit, Network),
// no third-party dependencies.
import PackageDescription

let package = Package(
    name: "TapLoginCore",
    platforms: [
        .macOS(.v13),
        .iOS(.v17)
    ],
    products: [
        .library(name: "TapLoginCore", targets: ["TapLoginCore"])
    ],
    targets: [
        .target(name: "TapLoginCore"),
        .testTarget(name: "TapLoginCoreTests", dependencies: ["TapLoginCore"])
    ]
)
