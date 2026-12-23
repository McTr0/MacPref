// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacPref",
    defaultLocalization: "en",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "MacPref", targets: ["MacPrefApp"]), .executable(name: "MacPrefHelper", targets: ["MacPrefHelper"])],
    targets: [
        .target(name: "MacPrefCore", resources: [.process("Resources"), .copy("FeaturePackages")], linkerSettings: [.linkedLibrary("sqlite3"), .linkedFramework("Carbon"), .linkedFramework("CoreWLAN"), .linkedFramework("SecurityFoundation"), .linkedFramework("JavaScriptCore")]),
        .executableTarget(name: "MacPrefApp", dependencies: ["MacPrefCore"], linkerSettings: [.linkedFramework("CoreLocation")]),
        .executableTarget(name: "MacPrefHelper", dependencies: ["MacPrefCore"]),
        .target(name: "TestFixtures", dependencies: ["MacPrefCore"], path: "Tests/TestFixtures"),
        .executableTarget(name: "FixtureBuilder", dependencies: ["TestFixtures"]),
        .testTarget(name: "MacPrefCoreTests", dependencies: ["MacPrefCore", "TestFixtures"]),
        .testTarget(name: "MacPrefAppTests", dependencies: ["MacPrefApp", "TestFixtures"])
    ],
    swiftLanguageModes: [.v5]
)
