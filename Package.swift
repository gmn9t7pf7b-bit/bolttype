// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Murmel",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Murmel",
            path: "Sources/Murmel",
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .executableTarget(
            name: "murmel-mcp",
            path: "Sources/murmel-mcp"
        ),
    ]
)
