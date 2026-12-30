// swift-tools-version: 6.2
import PackageDescription

// Every target is built with Swift 6 language mode (strict concurrency), strict memory safety and
// warnings as errors. FugueCheck, FugueCI and benchmark executables are deliberately absent from
// `products`: shipping Fugue never includes them, and only test targets and benchmark executables
// may depend on FugueCheck (CI's `Dependencies` step checks both).
let settings: [SwiftSetting] = [
    .strictMemorySafety(),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "Fugue",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "FugueCommands", targets: ["FugueCommands"]),
        .library(name: "FugueFiles", targets: ["FugueFiles"]),
        .library(name: "FugueLanguage", targets: ["FugueLanguage"]),
        .library(name: "FugueText", targets: ["FugueText"]),
        .library(name: "FugueUI", targets: ["FugueUI"]),
        .library(name: "FugueView", targets: ["FugueView"]),
    ],
    targets: [
        .target(name: "FugueCheck", swiftSettings: settings),
        .target(
            name: "FugueCommands",
            swiftSettings: settings
        ),
        .target(
            name: "FugueText",
            dependencies: ["FugueCommands"],
            swiftSettings: settings
        ),
        .target(name: "FugueFiles", swiftSettings: settings),
        .target(name: "FugueLanguage", dependencies: ["FugueText"], swiftSettings: settings),
        .target(name: "FugueView", dependencies: ["FugueCommands", "FugueLanguage", "FugueText"], swiftSettings: settings),
        .target(
            name: "FugueUI",
            dependencies: ["FugueCommands", "FugueLanguage", "FugueText", "FugueView"],
            swiftSettings: settings
        ),
        .executableTarget(name: "FugueCI", swiftSettings: settings),
        .executableTarget(
            name: "MDView",
            dependencies: ["FugueCommands", "FugueFiles", "FugueLanguage", "FugueText", "FugueUI", "FugueView"],
            path: "Apps/MDView",
            exclude: ["Bundle.zsh"],
            swiftSettings: settings
        ),
        .executableTarget(
            name: "FugueCommandsBenchmarks",
            dependencies: ["FugueCommands", "FugueCheck"],
            path: "Benchmarks/FugueCommands",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "FugueTextBenchmarks",
            dependencies: ["FugueText", "FugueCommands", "FugueCheck"],
            path: "Benchmarks/FugueText",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "FugueViewBenchmarks",
            dependencies: ["FugueView", "FugueText", "FugueCheck"],
            path: "Benchmarks/FugueView",
            swiftSettings: settings
        ),
        .testTarget(
            name: "FugueCheckTests",
            dependencies: ["FugueCheck"],
            exclude: ["Mutants"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "FugueCommandsTests",
            dependencies: ["FugueCommands", "FugueCheck"],
            exclude: ["Mutants"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "FugueTextTests",
            dependencies: ["FugueText", "FugueCommands", "FugueCheck"],
            exclude: ["Mutants"],
            swiftSettings: settings
        ),
        .testTarget(name: "FugueFilesTests", dependencies: ["FugueFiles", "FugueCheck"], swiftSettings: settings),
        .testTarget(
            name: "FugueLanguageTests",
            dependencies: ["FugueLanguage", "FugueText", "FugueCheck"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "FugueViewTests",
            dependencies: ["FugueView", "FugueLanguage", "FugueText", "FugueCheck"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "FugueUITests",
            dependencies: ["FugueUI", "FugueView", "FugueText", "FugueCommands"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "MDViewTests",
            dependencies: ["MDView", "FugueUI", "FugueView", "FugueText", "FugueFiles", "FugueCheck"],
            swiftSettings: settings
        ),
    ],
    swiftLanguageModes: [.v6]
)
