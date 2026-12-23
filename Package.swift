// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Sup2Srt",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v11)
    ],
    products: [
        .executable(name: "Sup2Srt", targets: ["Sup2Srt"])
    ],
    targets: [
        .executableTarget(
            name: "Sup2Srt",
            path: "Sources/Sup2Srt"
        ),
        .testTarget(
            name: "Sup2SrtTests",
            dependencies: ["Sup2Srt"],
            path: "Tests/Sup2SrtTests"
        )
    ]
)
