// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "quint-swift",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
        .tvOS(.v16),
        .watchOS(.v9),
        .visionOS(.v1),
    ],
    products: [
        .library(
            name: "QuintSwift",
            targets: ["QuintSwift"]
        ),
    ],
    targets: [
        .target(
            name: "QuintSwift"
        ),
        .testTarget(
            name: "QuintSwiftTests",
            dependencies: ["QuintSwift"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
