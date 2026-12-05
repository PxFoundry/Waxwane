// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WaxwaneKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "WaxwaneKit", targets: ["WaxwaneKit"])
    ],
    targets: [
        .target(name: "WaxwaneKit"),
        .testTarget(
            name: "WaxwaneKitTests",
            dependencies: ["WaxwaneKit"],
            resources: [.process("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
