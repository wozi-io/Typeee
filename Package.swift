// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Typeee",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Typeee", targets: ["Typeee"]),
        .library(name: "TypeeeCore", targets: ["TypeeeCore"]),
    ],
    targets: [
        .target(name: "TypeeeCore"),
        .executableTarget(name: "Typeee", dependencies: ["TypeeeCore"]),
        .testTarget(name: "TypeeeCoreTests", dependencies: ["TypeeeCore"]),
        .testTarget(name: "TypeeeTests", dependencies: ["Typeee"]),
    ],
    swiftLanguageModes: [.v6]
)

