// swift-tools-version: 6.4
import PackageDescription

// The recorder's speech and embedding libraries, built in advance and kept in Recorder/Vendors.
let whisper = "Recorder/Vendors/whisper"
let llama = "Recorder/Vendors/llama"
let here = Context.packageDirectory

// The recorder came from another project and is written in Swift 5's concurrency rules.
let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]
let nativeHeaders: [CSetting] = [
    .unsafeFlags(["-I\(whisper)/include", "-I\(whisper)/include/ggml", "-I\(llama)/include/llama"])
]
let nativeLibraries: [LinkerSetting] = [
    .unsafeFlags(["-L\(here)/\(whisper)/lib", "-lwhisper", "-L\(here)/\(llama)/lib", "-lllama"]),
    .linkedFramework("Accelerate"),
    .linkedFramework("CoreML"),
    .linkedFramework("Metal"),
]
// Tests run from the build folder, where no app holds the libraries.
let nativeLibrariesInPlace: [LinkerSetting] = nativeLibraries + [
    .unsafeFlags([
        "-Xlinker", "-rpath", "-Xlinker", "\(here)/\(llama)/lib",
        "-Xlinker", "-rpath", "-Xlinker", "\(here)/\(whisper)/lib",
    ])
]
let nativeLibrariesInApp: [LinkerSetting] = nativeLibraries + [
    .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
]
let sqlcipher: Target.Dependency = .product(name: "SQLCipher", package: "swift-sqlcipher")

/// One module of the recorder, in Recorder/, with its tests beside it.
func recorder(
    _ folder: String, needs: [Target.Dependency] = [], leavingOut: [String] = [],
    testsNeed: [Target.Dependency]? = nil, testsLeaveOut: [String] = []
) -> [Target] {
    let name = "Recorder" + folder
    var targets: [Target] = [
        .target(
            name: name, dependencies: needs, path: "Recorder/" + folder,
            exclude: (testsNeed == nil ? [] : ["Tests"]) + leavingOut,
            cSettings: nativeHeaders, swiftSettings: swift5)
    ]
    if let testsNeed {
        targets.append(
            .testTarget(
                name: name + "Tests", dependencies: [.target(name: name)] + testsNeed,
                path: "Recorder/\(folder)/Tests", exclude: testsLeaveOut,
                cSettings: nativeHeaders, swiftSettings: swift5, linkerSettings: nativeLibrariesInPlace))
    }
    return targets
}

let recorderModules: [Target] =
    [
        .systemLibrary(name: "CWhisper", path: whisper),
        .systemLibrary(name: "CLlama", path: llama),
    ]
    + [.target(name: "ScreenImage", path: "Recorder/ScreenImage")]
    // Text recognition, and the helper process that does it for the background queue.
    + [
        .target(name: "RecorderRead", path: "Recorder/Read", swiftSettings: swift5),
        .executableTarget(name: "skymac-read", dependencies: ["RecorderRead"], path: "Recorder/ReadHelper", swiftSettings: swift5),
    ]
    + recorder("Shared")
    + recorder(
        "Database", needs: ["RecorderShared", sqlcipher],
        testsNeed: ["RecorderShared", "RecorderStorage", "RecorderProcessing", "RecorderSearch", sqlcipher],
        testsLeaveOut: ["_future"])
    + recorder(
        "Storage", needs: ["RecorderShared"], leavingOut: ["AGENTS.md"], testsNeed: ["RecorderShared"])
    + recorder(
        "Export", needs: ["RecorderShared", "RecorderDatabase", "RecorderStorage"], leavingOut: ["AGENTS.md"],
        testsNeed: ["RecorderShared", "RecorderDatabase", "RecorderStorage"])
    + recorder(
        "Capture", needs: ["RecorderShared", "ScreenImage"],
        leavingOut: ["AppleScriptHelper", "AGENTS.md", "Input/AGENTS.md"], testsNeed: ["RecorderShared"])
    + recorder(
        "Search", needs: ["RecorderShared", "RecorderDatabase", "CLlama"], leavingOut: ["AGENTS.md"],
        testsNeed: ["RecorderShared", "RecorderDatabase"])
    + recorder(
        "Processing",
        needs: ["RecorderShared", "RecorderDatabase", "RecorderStorage", "RecorderSearch", "RecorderRead", "CWhisper"],
        leavingOut: ["AGENTS.md"],
        testsNeed: ["RecorderShared", "RecorderDatabase", "RecorderStorage", "RecorderSearch", "RecorderRead", "skymac-read"])
    + recorder(
        "Migration", needs: ["RecorderShared", sqlcipher])
    + recorder(
        "Archive", needs: ["RecorderShared", "RecorderDatabase", "RecorderStorage", "RecorderSearch"],
        testsNeed: ["RecorderShared", "RecorderDatabase", "RecorderStorage"])
    + recorder(
        "Core",
        needs: [
            "RecorderShared", "RecorderDatabase", "RecorderStorage", "RecorderCapture", "RecorderProcessing",
            "RecorderSearch", "RecorderMigration", "RecorderArchive", "RecorderRead", sqlcipher,
        ],
        testsNeed: ["RecorderShared", "RecorderDatabase"])
    + [
        // The colours, cells, cursor and cards that the app and the recorder's windows share.
        .target(name: "SkymacLook", path: "Sources/SkymacLook"),
        // The timeline, the dashboard and the settings.
        .target(
            name: "Recorder",
            dependencies: [
                "RecorderShared", "RecorderCore", "RecorderDatabase", "RecorderStorage", "RecorderCapture",
                "RecorderProcessing", "RecorderSearch", "RecorderMigration", "RecorderRestart", "ScreenImage", "SkymacLook",
                .product(name: "SwiftyChrono", package: "SwiftyChrono"),
            ],
            path: "Recorder/UI",
            exclude: [
                "RestartHelper", "Restart", "Tests",
                // scripts/build-app.sh puts these in the app.
                "Assets.xcassets",
            ],
            swiftSettings: swift5),
        .testTarget(
            name: "RecorderTests",
            dependencies: [
                "Recorder", "RecorderRestart", "RecorderShared", "RecorderCore", "RecorderDatabase",
                "RecorderCapture", "RecorderProcessing", "RecorderSearch", "RecorderStorage", "SkymacLook",
            ],
            path: "Recorder/UI/Tests", swiftSettings: swift5, linkerSettings: nativeLibrariesInPlace),
        // Starts skymac again after a crash, so that the history has no long gap.
        .target(name: "RecorderRestart", path: "Recorder/UI/Restart", swiftSettings: swift5),
        .executableTarget(
            name: "skymac-restart", dependencies: ["RecorderRestart"], path: "Recorder/UI/RestartHelper",
            swiftSettings: swift5),
        // Asks browsers for their address without a Dock icon flashing by.
        .executableTarget(name: "skymac-script", path: "Recorder/Capture/AppleScriptHelper", swiftSettings: swift5),
        // Search and indexing from a terminal, on a copy of the database.
        .executableTarget(
            name: "skymac-history",
            dependencies: [
                "RecorderShared", "RecorderDatabase", "RecorderSearch", "RecorderProcessing", "RecorderStorage",
                "RecorderExport",
            ],
            path: "Recorder/CommandLine", swiftSettings: swift5, linkerSettings: nativeLibrariesInPlace),
    ]

let package = Package(
    name: "skymac",
    platforms: [.macOS("27.0")],
    dependencies: [
        // The submodule, used in place. A by-path package is named after its folder.
        .package(path: "freefall/app"),
        // SQLite, with the encryption that a history may use.
        .package(url: "https://github.com/skiptools/swift-sqlcipher.git", exact: "1.7.0"),
        // The natural voice. Only its speech synthesis: the text normalizer and the speaker diarization are left out.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["TTS"]),
        // Dates in plain words, for the timeline's search.
        .package(url: "https://github.com/batmac/SwiftyChrono.git", revision: "e1bf3bde0f09112909157360b6bf39302f10ae5f"),
    ],
    targets: [
        // Plain types shared by everything. No AppKit.
        .target(name: "SkymacCore"),
        // The only target that may use Freefall's input code. scripts/build-app.sh
        // and scripts/test.sh refuse an undeclared import from any other.
        .target(
            name: "SkymacControl",
            dependencies: [
                "SkymacCore", "SkymacSpawn", "RecorderShared",
                .product(name: "FreefallCore", package: "app"),
                .product(name: "FreefallClient", package: "app"),
            ]),
        // What a model may see of the history, demonstrations and skills. It only ever reads.
        .target(
            name: "SkymacMemory",
            dependencies: [
                "SkymacCore", "RecorderShared", "RecorderDatabase", "RecorderExport", "RecorderStorage", sqlcipher,
            ]),
        // Microphone and on-device speech.
        .target(name: "SkymacSenses"),
        // Claude's tools: the protocol and a socket. It knows nothing about the screen.
        .target(name: "SkymacMCP"),
        // The small program Claude starts, which talks to the app.
        .executableTarget(name: "skymac-mcp"),
        // The command for a terminal and Claude Code, which talks to the app over a socket of its own.
        .executableTarget(name: "skymac-cli"),
        // The owner's own models: their messages, what they may do and their socket. It knows nothing about the screen or the gate.
        .target(name: "SkymacModel"),
        // Asks Apple's model the tasks in bench/. scripts/build-app.sh does not put it in the app.
        .executableTarget(name: "skymac-bench", dependencies: ["SkymacModel"]),
        // Starts Claude Code, and commands, without skymac's permissions.
        .target(name: "SkymacSpawn"),
        .executableTarget(
            name: "SkymacApp",
            dependencies: [
                "SkymacCore", "SkymacControl", "SkymacMemory", "SkymacSenses", "SkymacMCP", "SkymacModel", "SkymacSpawn", "Recorder",
                "SkymacLook", "RecorderShared",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            linkerSettings: nativeLibrariesInApp),
        // Makes the display that nobody sees, and keeps it while it runs.
        .executableTarget(name: "skymac-display", linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("CoreGraphics")]),
        // A window with buttons that only count, for the tests.
        .executableTarget(name: "SkymacFixture"),
        .testTarget(name: "SkymacCoreTests", dependencies: ["SkymacCore"]),
        .testTarget(name: "SkymacMCPTests", dependencies: ["SkymacMCP", "skymac-mcp"]),
        .testTarget(name: "SkymacModelTests", dependencies: ["SkymacModel"]),
        .testTarget(name: "SkymacMemoryTests", dependencies: ["SkymacMemory", sqlcipher]),
        .testTarget(name: "SkymacSensesTests", dependencies: ["SkymacSenses"]),
        .testTarget(name: "SkymacControlTests", dependencies: ["SkymacControl", "SkymacCore", "SkymacFixture", "skymac-display"]),
        .testTarget(
            name: "SkymacAppTests",
            dependencies: ["SkymacApp", "SkymacControl", "SkymacModel", "SkymacMemory", "SkymacSenses", "SkymacLook", "Recorder", "skymac-mcp", "skymac-cli"],
            linkerSettings: nativeLibrariesInPlace),
    ] + recorderModules
)
