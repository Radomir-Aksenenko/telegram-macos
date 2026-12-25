// swift-tools-version:5.9

import PackageDescription

#if os(macOS)
let portableOnly = Context.environment["LOOM_PORTABLE"] == "1"
#else
let portableOnly = true
#endif
let hasEngine = Context.environment["TELEGRAM_ENGINE"]?.isEmpty == false

let package: Package
if portableOnly && !hasEngine {
    package = Package(name: "CallsUI")
} else {
    let commonDeps: [(String, String)] = [
        ("AppAnalytics", "../AppAnalytics"),
        ("SharedCore", "../SharedCore"),
        ("TelegramTheme", "../TelegramTheme"),
        ("TelegramContext", "../TelegramContext"),
        ("TelegramMediaImages", "../TelegramMediaImages"),
        ("TelegramUtils", "../TelegramUtils"),
        ("MediaPlayerCore", "../MediaPlayerCore"),
        ("LottiePlayer", "../LottiePlayer"),
        ("OnDeviceSpeech", "../OnDeviceSpeech"),
        ("TelegramCallsCore", "../TelegramCallsCore"),
        ("PrivateCallScreen", "../PrivateCallScreen"),
        ("CallVideoLayer", "../CallVideoLayer"),
        ("InputDataUI", "../InputDataUI"),
    ]
    let deps = commonDeps + (portableOnly ? [] : [("TgVoipWebrtc", "../../submodules/tgcalls")])
    let macPackages: [Package.Dependency] = portableOnly ? [] : [.package(name: "LoomAppKit", path: "../LoomAppKit")]
    let targetSettings: [SwiftSetting] = portableOnly ? [] : [.unsafeFlags(["-Xcc", "-DWEBRTC_MAC=1"])]
    let portableTargetDeps: [Target.Dependency] = portableOnly ? [.product(name: "LoomSignalBridge", package: "SharedCore")] : []
    let macTestDeps: [Target.Dependency] = portableOnly ? [.product(name: "LoomSignalBridge", package: "SharedCore")] : [.product(name: "LoomAppKit", package: "LoomAppKit")]
    let macOnlyTests = portableOnly ? ["CallNoticesTests.swift", "UITestBootstrap.swift"] : []

    package = Package(
        name: "CallsUI",
        platforms: [.macOS(.v10_13)],
        products: [
            .library(name: "CallsUI", targets: ["CallsUI"]),
        ],
        dependencies: [
            .package(name: "PlatformServices", path: "../PlatformServices"),
            .package(name: "TelegramCoreBackend", path: "../TelegramCoreBackend"),
            .package(name: "Loom", path: "../Loom"),
            .package(name: "LoomTelegram", path: "../LoomTelegram"),
        ] + macPackages + deps.map { .package(name: $0.0, path: $0.1) },
        targets: [
            .target(
                name: "CallsUI",
                dependencies: [
                    .product(name: "TelegramScreenBackend", package: "TelegramCoreBackend"),
                    .product(name: "LoomCore", package: "Loom"),
                    .product(name: "LoomUI", package: "Loom"),
                    .product(name: "PlatformServices", package: "PlatformServices"),
                ] + portableTargetDeps + deps.map { .product(name: $0.0, package: $0.0, condition: nil) },
                path: "Sources/CallsUI",
                exclude: ["Loom"],
                swiftSettings: targetSettings,
                plugins: [.plugin(name: "LoomScreensPlugin", package: "LoomTelegram")]),
            .testTarget(
                name: "CallsUITests",
                dependencies: [
                    "CallsUI",
                    .product(name: "InputDataUI", package: "InputDataUI"),
                    .product(name: "LoomCore", package: "Loom"),
                    .product(name: "LoomTelegram", package: "LoomTelegram"),
                    .product(name: "LoomUI", package: "Loom"),
                    .product(name: "SharedCore", package: "SharedCore"),
                    .product(name: "TelegramCallsCore", package: "TelegramCallsCore"),
                    .product(name: "TelegramContext", package: "TelegramContext"),
                    .product(name: "TelegramTheme", package: "TelegramTheme"),
                ] + macTestDeps,
                exclude: macOnlyTests),
        ]
    )
}
