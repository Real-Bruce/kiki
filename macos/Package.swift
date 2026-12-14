// swift-tools-version: 6.0
import PackageDescription

// The Command Line Tools can compile and run these same unhosted Xcode logic tests.
let package = Package(
    name: "KikiLogic",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "KikiLogic", path: "Kiki", exclude: ["KikiApp.swift", "KikiSettings.swift", "CaptureEditor.swift"],
                swiftSettings: [.define("DEBUG", .when(configuration: .debug))]),
        .testTarget(name: "KikiLogicTests", dependencies: ["KikiLogic"], path: "KikiLogicTests")
    ],
    swiftLanguageModes: [.v5]
)
