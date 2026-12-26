import Foundation
import LoomCompiler
import LoomCore
import LoomSignalBridge
import LoomTelegram
import LoomUI
import PlatformServices
import Colors
import FoundationUtils
import XCTest
@testable import StoriesUI

final class StoryVolumeLoomMenuTests: XCTestCase {
    private func bundledDocument() throws -> Document {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = package.appendingPathComponent("Sources/StoriesUI/Loom/stories.viewer-volume.loomb")
        return try Document(data: try LoomScreenBuild.binary(at: url, profile: .telegram))
    }

    private func pointer(_ type: PlatformEventKind, fraction: CGFloat, in slider: LoomView, window: TestWindow) throws -> PlatformInputEvent {
        let point = slider.convert(CGPoint(x: 34 + 7 + 139 * fraction, y: 6 + 13), to: nil)
        return try window.makeMouseEvent(type, at: point)
    }

    func testBundledSliderKeepsBetaLayoutAndSnapsOnlyPointerChanges() throws {
        let document = try bundledDocument()
        let context = LoomUIContext(theme: .light, localize: { $0 })
        var amounts: [Float] = []
        let view = StoryVolumeLoomMenu.makeContent(document, context: context, value: 0.25) { amounts.append($0) }
        let size = LoomMenuLayout.measure(view, maxHeight: 600, screenHeight: 880)
        XCTAssertEqual(size, CGSize(width: 200, height: 38))
        view.frame = CGRect(origin: .zero, size: size)
        let window = show(view)
        view.updateNow()

        let track = try XCTUnwrap(view.element(id: "track"))
        let thumb = try XCTUnwrap(view.element(id: "thumb"))
        let control = try XCTUnwrap(view.element(id: "volume"))
        XCTAssertNil(view.nativeView(for: control))
        XCTAssertEqual(view.rect(of: track), CGRect(x: 43, y: 16, width: 141, height: 6))
        XCTAssertEqual(view.rect(of: thumb), CGRect(x: 73.75, y: 14, width: 6, height: 10))
        XCTAssertEqual(view.rect(of: control), CGRect(x: 34, y: 6, width: 159, height: 26))
        XCTAssertTrue(view.hitTest(CGPoint(x: 90, y: 19)) === view)

        let firstPress = try pointer(.mouseDown, fraction: 0.07, in: view, window: window)
        #if canImport(AppKit)
        XCTAssertTrue(view.acceptsFirstMouse(for: firstPress.native()!))
        view.mouseDown(with: firstPress.native()!)
        for fraction: CGFloat in [0.4, 0.55, 0.91, 0.95] {
            view.mouseDragged(with: try pointer(.mouseDragged, fraction: fraction, in: view, window: window).native()!)
        }
        view.mouseUp(with: try pointer(.mouseUp, fraction: 0.8, in: view, window: window).native()!)
        #else
        window.sendEvent(firstPress)
        for fraction: CGFloat in [0.4, 0.55, 0.91, 0.95] {
            window.sendEvent(try pointer(.mouseDragged, fraction: fraction, in: view, window: window))
        }
        window.sendEvent(try pointer(.mouseUp, fraction: 0.8, in: view, window: window))
        #endif
        XCTAssertEqual(amounts, [0, 0.4, 0.5, 0.91, 1, 1])
        view.updateNow()
        XCTAssertEqual(view.rect(of: thumb), CGRect(x: 178, y: 14, width: 6, height: 10))

        #if canImport(AppKit)
        let slider = try XCTUnwrap(view.accessibilityChildren()?.first as? NSAccessibilityElement)
        XCTAssertFalse(try XCTUnwrap(slider.accessibilityLabel()).isEmpty)
        XCTAssertEqual(slider.accessibilityRole(), .slider)
        XCTAssertEqual(slider.accessibilityValue() as? String, "100%")
        XCTAssertTrue(slider.accessibilityPerformDecrement())
        XCTAssertEqual(slider.accessibilityValue() as? String, "95%")
        XCTAssertEqual(amounts.last, 0.95)
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        XCTAssertEqual(amounts.last, 1)
        #else
        XCTAssertFalse(control.style.accessibilityLabel.isEmpty)
        XCTAssertEqual(control.style.accessibilityRole, "slider")
        XCTAssertEqual(control.style.accessibilityValue.asString, "100%")
        let adjust = try XCTUnwrap(control.style.onAccessibilityAdjust)
        view.runtime.perform(action: adjust, on: control, arguments: [.bool(false)])
        view.updateNow()
        XCTAssertEqual(control.style.accessibilityValue.asString, "95%")
        XCTAssertEqual(amounts.last, 0.95)
        view.runtime.perform(action: adjust, on: control, arguments: [.bool(true)])
        view.updateNow()
        XCTAssertEqual(amounts.last, 1)
        #endif
    }

    func testNamedVolumePanelDoesNotPauseTheStory() throws {
        let document = try bundledDocument()
        let host = LoomHostView(frame: CGRect(x: 0, y: 0, width: 480, height: 500))
        let window = show(host)
        let presenter = LoomMenuPresenter(entries: [.init(title: "", enabled: false)],
            style: .init(backdrop: .veil, dark: false, fill: PlatformColor.white.cgColor)) { _ in
            StoryVolumeLoomMenu.makeContent(document, context: .init(theme: .light, localize: { $0 }), value: 0.5) { _ in }
        }
        var volumeView: LoomView?
        presenter.onLevel = { view, _ in volumeView = view }
        presenter.name = StoryVolumeLoomMenu.make(volume: 0.5) { _ in }.name
        presenter.blocksParentInput = true
        defer {
            presenter.close()
        }
        let event = try window.makeMouseEvent(.rightMouseDown, at: CGPoint(x: 80, y: 300))
        presenter.show(event: event, fromHost: host)

        let menuFrame = try XCTUnwrap(presenter.menuFrame)
        XCTAssertEqual(menuFrame.size, CGSize(width: 240, height: 78))
        let content = try XCTUnwrap(volumeView)
        let hostWindow = try XCTUnwrap(content.window as? TestWindow)
        XCTAssertEqual(hostWindow.convertToScreen(content.convert(content.bounds, to: nil)), menuFrame.insetBy(dx: 20, dy: 20))
        XCTAssertTrue(LoomMenuPresenter.isShown)
        XCTAssertFalse(StoryInteraction.menuIsShown)
        presenter.name = nil
        XCTAssertTrue(StoryInteraction.menuIsShown)
    }

    func testOnlyTheReactionsWindowCountsAsAnOpenMenu() {
        let previous = Platform.current
        let windows = HeadlessWindows()
        Platform.install(Platform.headless(windows: windows))
        defer { Platform.install(previous) }
        let reactions = NSObject(), other = NSObject()

        XCTAssertFalse(StoryInteraction.menuIsShown)
        windows.setName("sticker-picker", of: other)
        XCTAssertFalse(StoryInteraction.menuIsShown)
        windows.setName("reactions", of: reactions)
        XCTAssertTrue(StoryInteraction.menuIsShown)
        windows.close(reactions)
        XCTAssertFalse(StoryInteraction.menuIsShown)
    }

    func testAReleasedReactionsWindowNoLongerCountsAsAnOpenMenu() {
        let previous = Platform.current
        let windows = HeadlessWindows()
        Platform.install(Platform.headless(windows: windows))
        defer { Platform.install(previous) }
        weak var released: NSObject?
        StoriesTestSupport.withAutoreleasePool {
            let reactions = NSObject()
            released = reactions
            windows.setName("reactions", of: reactions)
            XCTAssertTrue(StoryInteraction.menuIsShown)
        }
        XCTAssertNil(released)
        XCTAssertFalse(StoryInteraction.menuIsShown)
    }
}
