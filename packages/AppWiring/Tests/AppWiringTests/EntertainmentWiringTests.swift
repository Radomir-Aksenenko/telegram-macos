import AppWiring
import AvatarEditorUI
import EntertainmentUI
import Foundation
import LoomCore
import SwiftSignalKit
import TelegramContext
import XCTest

final class EntertainmentWiringTests: WiringTestCase {
    func testStickerCreationAndPremiumPreviewAreWiredForEveryApp() throws {
        installEntertainment { _, _, _, _, _ in }
        XCTAssertTrue(AppActions.isRegistered(.entertainmentMakeStickerImage))
        XCTAssertTrue(AppActions.isRegistered(.avatarEditorMakeStickerPremiumPreview))

        let context = try account()
        let preview = try XCTUnwrap(AppActions.perform(.avatarEditorMakeStickerPremiumPreview, context) ?? nil)
        XCTAssertTrue(preview is StickerPremiumPreview)

        var output: EntertainmentStickerImage??
        _ = makeWholeStickerImage(try picture()).start(next: { output = $0 })
        waitUntil("The sticker WebP is written") { output != nil }
        let sticker = try XCTUnwrap(output ?? nil)
        defer { try? FileManager.default.removeItem(at: sticker.url) }
        let data = try Data(contentsOf: sticker.url)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: data.dropFirst(8).prefix(4), as: UTF8.self), "WEBP")
        XCTAssertGreaterThan(sticker.dimensions.width, 0)
        XCTAssertGreaterThan(sticker.dimensions.height, 0)
    }
}
