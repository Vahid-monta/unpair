// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Unpair",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Unpair", targets: ["Unpair"]),
        .library(name: "UnpairCore", targets: ["UnpairCore"]),
    ],
    targets: [
        // Pure logic: models, rule engine, persistence. No AppKit, no IOBluetooth.
        .target(name: "UnpairCore"),
        // Menu bar app: AppKit/SwiftUI shell plus the system adapters.
        .executableTarget(
            name: "Unpair",
            dependencies: ["UnpairCore"],
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(name: "UnpairCoreTests", dependencies: ["UnpairCore"]),
    ],
    swiftLanguageModes: [.v5]
)
