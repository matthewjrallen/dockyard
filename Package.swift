// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dockyard",
    platforms: [.macOS(.v15)],
    products: [.library(name: "DockyardCore", targets: ["DockyardCore"])],
    targets: [
        .target(name: "DockyardCore"),
        .testTarget(name: "DockyardCoreTests", dependencies: ["DockyardCore"])
    ],
    swiftLanguageModes: [.v5]
)
