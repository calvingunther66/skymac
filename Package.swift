// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "skymac",
    platforms: [.macOS("27.0")],
    dependencies: [
        // The submodule, used in place. A by-path package is named after its folder.
        .package(path: "freefall/app")
    ],
    targets: [
        // Plain types shared by everything. No AppKit.
        .target(name: "SkymacCore"),
        // The only target that may use Freefall's input code. scripts/build-app.sh
        // and scripts/test.sh refuse an undeclared import from any other.
        .target(
            name: "SkymacControl",
            dependencies: [
                "SkymacCore",
                .product(name: "FreefallCore", package: "app"),
                .product(name: "FreefallClient", package: "app"),
            ]),
        // Microphone and on-device speech.
        .target(name: "SkymacSenses"),
        .executableTarget(
            name: "SkymacApp", dependencies: ["SkymacCore", "SkymacControl", "SkymacSenses"]),
        // A window with buttons that only count, for the tests.
        .executableTarget(name: "SkymacFixture"),
        .testTarget(name: "SkymacCoreTests", dependencies: ["SkymacCore"]),
        .testTarget(name: "SkymacSensesTests", dependencies: ["SkymacSenses"]),
        .testTarget(name: "SkymacControlTests", dependencies: ["SkymacControl", "SkymacCore", "SkymacFixture"]),
        .testTarget(name: "SkymacAppTests", dependencies: ["SkymacApp", "SkymacSenses"]),
    ]
)
