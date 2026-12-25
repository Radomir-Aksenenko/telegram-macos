// swift-tools-version:5.9

import PackageDescription
import Foundation

#if os(macOS)
let portableOnly = Context.environment["LOOM_PORTABLE"] == "1"
#else
let portableOnly = true
#endif
let hasEngine = Context.environment["TELEGRAM_ENGINE"]?.isEmpty == false
let includeWhole = !portableOnly || hasEngine

let mozjpegLibraryPath = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../core-xprojects/Mozjpeg/build").standardized.path

let deps: [(String, String)] = [
    ("SharedCore", "../SharedCore"),
    ("InputDataUI", "../InputDataUI"),
    ("HostedRows", "../HostedRows"),
    ("TelegramContext", "../TelegramContext"),
    ("TelegramTheme", "../TelegramTheme"),
    ("ChatModeTypes", "../ChatModeTypes"),
    ("LockdownMode", "../LockdownMode"),
]
let macPackages: [Package.Dependency] = portableOnly ? [] : [
    .package(name: "twidget", path: "../../third-party/twidget"),
    .package(name: "PlatformMac", path: "../PlatformMac"),
]
let macTestDeps: [Target.Dependency] = portableOnly ? [] : [
    .product(name: "PlatformMac", package: "PlatformMac"),
    .product(name: "WidgetRenderServer", package: "WidgetRenderXPC", condition: nil),
    .product(name: "LiteHTML", package: "twidget", condition: nil),
    .product(name: "TwidgetRenderer", package: "twidget", condition: nil),
    .product(name: "WidgetSandboxNova", package: "WidgetSandbox", condition: nil),
]
let macTestExcludes: [String] = portableOnly ? [
    "AllWidgetsOpenTests.swift",
    "BotDocumentAnimationTests.swift",
    "CanvasGradientLifetimeTests.swift",
    "ChipClickTests.swift",
    "DemoCatalogTests.swift",
    "HTMLDemoChatLifetimeTests.swift",
    "HTMLDocumentBubblesTests.swift",
    "InProcessRenderer.swift",
    "LongArticleTests.swift",
    "NovaTestCase.swift",
    "RedTeamRendererTests.swift",
    "RemoteDocumentTests.swift",
    "UserActionGateTests.swift",
    "WebKitBubbleTests.swift",
    "WidgetContentSafeAreaTests.swift",
    "WidgetDataTests.swift",
    "WidgetFeedFixture.swift",
    "WidgetPassivePreviewTests.swift",
    "WidgetPointerStateTests.swift",
    "WidgetResizePresentationTests.swift",
    "WidgetStorageTests.swift",
    "WidgetTextSelectionWindowTests.swift",
    "WidgetThemeMappingTests.swift",
    "WidgetWalletHostTests.swift",
    "WidgetWindowVisibilityTests.swift",
] : []
let macTestLinker: [LinkerSetting] = portableOnly ? [] : [
    .unsafeFlags(["-L" + mozjpegLibraryPath, "-ljpeg"]),
]
let baseProducts: [Product] = includeWhole ? [
    .library(name: "HTMLBubbles", targets: ["HTMLBubbles"]),
] : []
let basePackages: [Package.Dependency] = includeWhole ? [
    .package(name: "WidgetSandbox", path: "../../third-party/widget-sandbox"),
    .package(name: "PlatformServices", path: "../PlatformServices"),
    .package(name: "WidgetRenderXPC", path: "../WidgetRenderXPC"),
    .package(name: "LoomTelegram", path: "../LoomTelegram"),
    .package(name: "Loom", path: "../Loom"),
] + macPackages + deps.map { .package(name: $0.0, path: $0.1) } : []
let htmlTargetDeps: [Target.Dependency] = [
    "HTMLBubblePolicy",
    .product(name: "WidgetSandbox", package: "WidgetSandbox", condition: nil),
    .product(name: "WidgetRenderXPC", package: "WidgetRenderXPC", condition: nil),
    .product(name: "LoomUI", package: "Loom"),
    .product(name: "LoomCore", package: "Loom", condition: nil),
    .product(name: "LoomAssetClient", package: "Loom"),
    .product(name: "LoomAssetWire", package: "Loom"),
] + deps.map { .product(name: $0.0, package: $0.0, condition: nil) }
let htmlTestDeps: [Target.Dependency] = [
    "HTMLBubbles",
    "HTMLBubblePolicy",
    .product(name: "ChatModeTypes", package: "ChatModeTypes"),
    .product(name: "LockdownMode", package: "LockdownMode"),
    .product(name: "PlatformServices", package: "PlatformServices"),
    .product(name: "WidgetRenderContract", package: "WidgetRenderXPC"),
    .product(name: "TelegramTheme", package: "TelegramTheme", condition: nil),
    .product(name: "SharedCore", package: "SharedCore"),
    .product(name: "LoomUI", package: "Loom"),
] + macTestDeps
let htmlTargets: [Target] = includeWhole ? [
    .target(
        name: "HTMLBubbles",
        dependencies: htmlTargetDeps,
        path: "Sources/HTMLBubbles",
        exclude: ["Loom"],
        plugins: [.plugin(name: "LoomScreensPlugin", package: "LoomTelegram")]),
    .testTarget(
        name: "HTMLBubblesTests",
        dependencies: htmlTestDeps,
        path: "Tests/HTMLBubblesTests",
        exclude: ["Fixtures"] + macTestExcludes,
        linkerSettings: macTestLinker),
] : []

let package = Package(
    name: "HTMLBubbles",
    platforms: [.macOS(.v10_13)],
    products: baseProducts,
    dependencies: basePackages,
    targets: [
        .target(name: "HTMLBubblePolicy"),
        .testTarget(name: "HTMLBubblePolicyTests", dependencies: ["HTMLBubblePolicy"]),
    ] + htmlTargets
)
