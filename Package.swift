// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MfluxStudio",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "MfluxStudio", path: "Sources/MfluxStudio")
    ]
)
