// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TrackWrite",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "TrackWrite", targets: ["TrackWrite"])
    ],
    targets: [
        .target(
            name: "TrackpadBridge",
            path: "Sources/TrackpadBridge",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "TrackWrite",
            dependencies: ["TrackpadBridge"],
            path: "Sources/TrackWrite"
        )
    ]
)
