// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Instran",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Instran", targets: ["Instran"]),
    ],
    targets: [
        .target(name: "InstranCore"),
        .executableTarget(name: "Instran", dependencies: ["InstranCore"]),
        .testTarget(name: "InstranCoreTests", dependencies: ["InstranCore"]),
    ],
    swiftLanguageModes: [.v5]
)
