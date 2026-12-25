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
package = Package(
    name: "GroupCallScreenUI",
    dependencies: [.package(name: "PlatformServices", path: "../PlatformServices")],
    targets: [
        .target(
            name: "GroupCallScreenUI",
            dependencies: ["PlatformServices"],
            path: "Sources/GroupCallScreenUI/Portable"),
        .testTarget(
            name: "GroupCallScreenUITests",
            dependencies: ["GroupCallScreenUI", "PlatformServices"],
            path: "Tests/GroupCallScreenUITests/Portable"),
    ]
)
} else {
let macDeps: [(String, String)] = portableOnly ? [] : [
    ("TgVoipWebrtc", "../../submodules/tgcalls"),
]
let deps: [(String, String)] = [
    ("AppAnalytics", "../AppAnalytics"),
    ("SharedCore", "../SharedCore"),
    ("HotKey", "../HotKey"),
    ("TelegramTheme", "../TelegramTheme"),
    ("TelegramContext", "../TelegramContext"),
    ("InlineStickerLayer", "../InlineStickerLayer"),
    ("TelegramUtils", "../TelegramUtils"),
    ("LottiePlayer", "../LottiePlayer"),
    ("TelegramMediaImages", "../TelegramMediaImages"),
    ("TelegramMedia", "../TelegramMedia"),
    ("TelegramCallsCore", "../TelegramCallsCore"),
    ("CallVideoLayer", "../CallVideoLayer"),
    ("OnDeviceSpeech", "../OnDeviceSpeech"),
    ("InputDataUI", "../InputDataUI"),
    ("FeatureNavigation", "../FeatureNavigation"),
] + macDeps
let macPackages: [Package.Dependency] = portableOnly ? [] : [.package(name: "LoomAppKit", path: "../LoomAppKit")]
let macSwiftSettings: [SwiftSetting] = portableOnly ? [] : [.unsafeFlags(["-Xcc", "-DWEBRTC_MAC=1"])]
let macTestDeps: [Target.Dependency] = portableOnly ? [] : [.product(name: "LoomAppKit", package: "LoomAppKit")]
let macTestExcludes: [String] = portableOnly ? ["GroupVideoCoverageTests.swift", "PushToTalk/PushToTalkReleaseTests.swift"] : []

package = Package(
    name: "GroupCallScreenUI",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(name: "GroupCallScreenUI", targets: ["GroupCallScreenUI"]),
    ],
    dependencies: [
        .package(path: "../ChatModeTypes"),
        .package(name: "Loom", path: "../Loom"),
        .package(name: "LoomTelegram", path: "../LoomTelegram"), .package(name: "InputView", path: "../InputView"), .package(name: "PlatformServices", path: "../PlatformServices"),
    ] + macPackages + deps.map { .package(name: $0.0, path: $0.1) },
    targets: [
        .target(
            name: "GroupCallScreenUI",
            dependencies: [
                .product(name: "ChatPermissions", package: "ChatModeTypes"),
                .product(name: "ChatModeTypes", package: "ChatModeTypes"),
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomTelegram", package: "LoomTelegram"),
                .product(name: "LoomUI", package: "Loom"), .product(name: "InputView", package: "InputView"), .product(name: "PlatformServices", package: "PlatformServices"),
            ] + deps.map { .product(name: $0.0, package: $0.0, condition: nil) },
            path: "Sources/GroupCallScreenUI",
            exclude: ["Loom"],
            swiftSettings: macSwiftSettings,
            plugins: [.plugin(name: "LoomScreensPlugin", package: "LoomTelegram")]),
        .testTarget(
            name: "GroupCallScreenUITests",
            dependencies: [
                "GroupCallScreenUI",
                .product(name: "InputDataUI", package: "InputDataUI"),
                .product(name: "OnDeviceSpeech", package: "OnDeviceSpeech"),
                .product(name: "SharedCore", package: "SharedCore"),
                .product(name: "TelegramContext", package: "TelegramContext"),
                .product(name: "TelegramTheme", package: "TelegramTheme"),
                .product(name: "TelegramCallsCore", package: "TelegramCallsCore"),
                .product(name: "LottiePlayer", package: "LottiePlayer"),
                .product(name: "TelegramUtils", package: "TelegramUtils"),
                .product(name: "RepliesPeerIds", package: "TelegramUtils"),
                .product(name: "FeatureNavigation", package: "FeatureNavigation"),
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomCompiler", package: "Loom"),
                .product(name: "LoomTelegram", package: "LoomTelegram"),
                .product(name: "LoomUI", package: "Loom"),
            ] + macTestDeps,
            exclude: macTestExcludes),
    ]
)
}
