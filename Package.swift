// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "NEV2R3D",
    defaultLocalization: "en",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(
            name: "NEV2R3D",
            targets: ["NEV2R3D"]
        )
    ],
    targets: [
        .testTarget(name: "NEV2R3DKitTests", dependencies: ["NEV2R3DKit"]),
        .target(
            name: "NEV2R3DKit",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "NEV2R3D",
            dependencies: ["NEV2R3DKit"]
        )
    ]
)
