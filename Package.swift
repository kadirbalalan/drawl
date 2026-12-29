// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Drawl",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "DrawlCore", targets: ["DrawlCore"]),
        .executable(name: "Drawl", targets: ["Drawl"])
    ],
    targets: [
        .target(
            name: "DrawlCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "Drawl",
            dependencies: ["DrawlCore"]
        ),
        .testTarget(
            name: "DrawlCoreTests",
            dependencies: ["DrawlCore"]
        )
    ]
)
