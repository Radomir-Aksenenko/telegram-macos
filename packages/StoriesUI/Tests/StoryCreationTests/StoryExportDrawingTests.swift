import Foundation
import LoomCore
import LoomUI
import PlatformServices
import XCTest
@testable import StoryCreation

#if !canImport(AppKit)
private final class StoryExportTestInkBackend: LoomInkBackend {
    func image(of picture: LoomVectorPicture) -> LoomPixelImage? { nil }
    func draw(_ scene: LoomInkScene, in context: LoomDrawingContext, dirtyRect: CGRect) -> Bool { false }
    func image(of scene: LoomInkScene, width: Int, height: Int, space: LoomColorSpace?, over previous: LoomPixelImage?) -> LoomPixelImage? {
        guard scene.frame.width > 0, scene.frame.height > 0 else { return nil }
        var drawing = LoomPictureDrawing(size: scene.frame.size, scale: CGFloat(width) / scene.frame.width, space: space)
        func walk(_ element: Element, origin: CGPoint) {
            let style = element.style
            guard !style.hidden else { return }
            let transparent = element.kind.isTransparent
            let frame = transparent ? CGRect(origin: origin, size: .zero) : element.frame.offsetBy(dx: origin.x + style.offsetX, dy: origin.y + style.offsetY)
            if !transparent, let color = scene.theme.colorOrNil(style.background ?? (element.kind == .rect || element.kind == .circle ? style.foreground : nil)) {
                drawing.isolated {
                    if style.cornerRadius > 0 { $0.clip(to: frame, cornerRadius: style.cornerRadius) }
                    if element.kind == .circle { $0.fillEllipse(frame, color) } else { $0.fill(frame, color) }
                }
            }
            let next = transparent ? origin : frame.origin
            element.children.forEach { walk($0, origin: next) }
        }
        walk(scene.root, origin: .zero)
        return drawing.image()
    }
}
#endif

final class StoryExportDrawingTests: XCTestCase {
    #if !canImport(AppKit)
    private var previousBackend: LoomPictureBackend?

    override func setUp() {
        super.setUp()
        previousBackend = LoomPictureBackends.current
        if LoomPictureBackends.current == nil {
            LoomPictureBackends.current = StoryExportTestInkBackend()
        }
    }

    override func tearDown() {
        LoomPictureBackends.current = previousBackend
        previousBackend = nil
        super.tearDown()
    }
    #endif

    func testLinkChipDrawsOnlyInsideItsArea() throws {
        let link = StoryCreationLink(url: "https://telegram.org", title: "Telegram")
        let bytes = try XCTUnwrap(link.overlay(size: CGSize(width: 1080, height: 1920))?.pixels.map { [UInt8]($0.premultipliedRGBA) })
        func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(y * 1080 + x) * 4 + 3] }
        XCTAssertEqual(alpha(540, 960), 0)
        XCTAssertEqual(alpha(40, 1497), 0)
        XCTAssertGreaterThan(alpha(540, 1440), 0)
        XCTAssertGreaterThan(alpha(540, 1555), 0)
    }

    func testExportedPictureOverlayKeepsItsSize() throws {
        let link = StoryCreationLink(url: "https://telegram.org", title: String(repeating: "telegram.org/blog/", count: 12))
        let image = try XCTUnwrap(link.overlay(size: CGSize(width: 720, height: 1280)))
        XCTAssertEqual([image.width, image.height], [720, 1280])
    }
}
