// swift-tools-version:5.9

import PackageDescription
import Foundation

#if os(macOS)
let portableOnly = Context.environment["LOOM_PORTABLE"] == "1"
#else
let portableOnly = true
#endif
let hasEngine = Context.environment["TELEGRAM_ENGINE"]?.isEmpty == false

let package: Package
if portableOnly && !hasEngine {
    package = Package(name: "PrivateCallScreen")
} else {
    let coreLibraries: [(path: String, name: String)] = [
        ("webrtc/build/webrtc", "mac_framework_objc_static"),
        ("openssl/build/openssl/lib", "ssl"),
        ("openssl/build/openssl/lib", "crypto"),
        ("ffmpeg/build/ffmpeg/lib", "avformat"),
        ("ffmpeg/build/ffmpeg/lib", "avcodec"),
        ("ffmpeg/build/ffmpeg/lib", "swresample"),
        ("ffmpeg/build/ffmpeg/lib", "avutil"),
        ("OpenH264/build/output/lib", "openh264"),
        ("libvpx/build/libvpx/lib", "vpx"),
        ("dav1d/build/dav1d/lib", "dav1d"),
        ("tde2e/build/tde2e/lib", "tde2e"),
        ("tde2e/build/tde2e/lib", "tdutils"),
        ("libopus/build/libopus/lib", "opus"),
        ("Mozjpeg/build", "jpeg"),
    ]
    let coreXprojects = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../core-xprojects").standardized
    let coreLinkerFlags: [String] = coreLibraries.flatMap { ["-L", coreXprojects.appendingPathComponent($0.path).path, "-l\($0.name)"] }
    let macPackages: [Package.Dependency] = portableOnly ? [] : [.package(name: "LoomAppKit", path: "../LoomAppKit")]
    let macTestDeps: [Target.Dependency] = portableOnly ? [.product(name: "LoomSignalBridge", package: "SharedCore")] : [.product(name: "LoomAppKit", package: "LoomAppKit")]
    let portableTargetDeps: [Target.Dependency] = portableOnly ? [.product(name: "LoomSignalBridge", package: "SharedCore")] : []
    let macTestLinker: [LinkerSetting] = portableOnly ? [] : [
        .unsafeFlags(coreLinkerFlags),
        .linkedFramework("VideoToolbox"),
        .linkedFramework("CoreMedia"),
        .linkedFramework("AudioToolbox"),
        .linkedFramework("CoreAudio"),
        .linkedFramework("AVFoundation"),
        .linkedFramework("ScreenCaptureKit"),
        .linkedLibrary("z"),
        .linkedLibrary("bz2"),
        .linkedLibrary("iconv"),
        .linkedLibrary("c++"),
    ]
    let macOnlyTests = portableOnly ? [
        "CallVideoSourceDemandTests.swift",
        "CallWindowSourceTests.swift",
        "MetalCallVideoTests.swift",
        "PeerCallChromeLazyTests.swift",
        "PeerCallFrameTests.swift",
        "PeerCallLoomAvatarTests.swift",
        "PeerCallLoomBackgroundTests.swift",
        "PeerCallScreenAccessibilityTests.swift",
    ] : []

    package = Package(
        name: "PrivateCallScreen",
        platforms: [.macOS(.v10_13)],
        products: [
            .library(
                name: "PrivateCallScreen",
                targets: ["PrivateCallScreen"]),
        ],
        dependencies: [
            .package(name: "FeatureNavigation", path: "../FeatureNavigation"),
            .package(name: "SharedCore", path: "../SharedCore"),
            .package(name: "Loom", path: "../Loom"),
            .package(name: "LoomTelegram", path: "../LoomTelegram"),
            .package(name: "InputDataUI", path: "../InputDataUI"),
            .package(name: "CallVideoLayer", path: "../CallVideoLayer"),
            .package(name: "TelegramCallsCore", path: "../TelegramCallsCore"),
            .package(name: "AppAnalytics", path: "../AppAnalytics"),
        ] + macPackages,
        targets: [
            .target(
                name: "PrivateCallScreen",
                dependencies: [.product(name: "FeatureNavigation", package: "FeatureNavigation"), .product(name: "SharedCore", package: "SharedCore"),
                               .product(name: "LoomCore", package: "Loom"),
                               .product(name: "LoomUI", package: "Loom"),
                               .product(name: "InputDataUI", package: "InputDataUI"),
                               .product(name: "LoomTelegram", package: "LoomTelegram"),
                               .product(name: "CallVideoLayer", package: "CallVideoLayer", condition: nil),
                               .product(name: "AppAnalytics", package: "AppAnalytics", condition: nil)] + portableTargetDeps,
                path: "Sources/",
                exclude: ["Loom"], plugins: [.plugin(name: "LoomScreensPlugin", package: "LoomTelegram")]),
            .testTarget(
                name: "PrivateCallScreenTests",
                dependencies: [
                    "PrivateCallScreen",
                    .product(name: "SharedCore", package: "SharedCore"),
                    .product(name: "LoomCore", package: "Loom"),
                    .product(name: "LoomUI", package: "Loom"),
                    .product(name: "InputDataUI", package: "InputDataUI"),
                    .product(name: "CallVideoLayer", package: "CallVideoLayer", condition: nil),
                    .product(name: "CallEngine", package: "TelegramCallsCore"),
                ] + macTestDeps,
                path: "Tests/PrivateCallScreenTests",
                exclude: macOnlyTests,
                linkerSettings: macTestLinker),
        ]
    )
}
