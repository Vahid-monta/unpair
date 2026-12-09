// swift-tools-version:6.0
import Foundation
import PackageDescription

// Workaround for Command Line Tools only setups (no Xcode): the default build system sometimes fails to
// resolve the swift-testing macro plugin ("plugin for module 'TestingMacros' not found"). Pointing the
// compiler at the plugin folder explicitly makes `swift test` reliable. Not applied when Xcode is selected.
let cltRoot = "/Library/Developer/CommandLineTools"
let cltTestingPlugins = cltRoot + "/usr/lib/swift/host/plugins/testing"
let selectedDeveloperDir = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")) ?? ""
let testSwiftSettings: [SwiftSetting] =
    selectedDeveloperDir.hasPrefix(cltRoot) && FileManager.default.fileExists(atPath: cltTestingPlugins)
    ? [.unsafeFlags(["-plugin-path", cltTestingPlugins])]
    : []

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
        .testTarget(name: "UnpairCoreTests", dependencies: ["UnpairCore"], swiftSettings: testSwiftSettings),
    ],
    swiftLanguageModes: [.v5]
)
