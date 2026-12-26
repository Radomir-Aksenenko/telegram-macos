import XCTest
import Cocoa
import LoomAppKit; import FoundationUtils; import Colors; import TelegramTheme
@testable import StoriesUI

final class StoryMorphMacTests: XCTestCase {
    private var window: NSWindow!
    private var home: View!
    private var content: View!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        StoriesTestSupport.registerThemeImages()
        StoriesTestTheme.installWithApplication()
        self.window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        self.window.isReleasedWhenClosed = false
        let root = View(frame: NSRect(x: 0, y: 0, width: 1200, height: 760))
        self.window.contentView = root
        self.home = View(frame: NSRect(x: 397, y: 20, width: 406, height: 740))
        root.addSubview(self.home)
        self.content = View(frame: NSRect(x: 0.5, y: 0, width: 405, height: 720))
        self.home.addSubview(self.content)
        self.window.orderFrontRegardless()
    }

    override func tearDown() {
        self.window.orderOut(nil)
        self.window = nil
        super.tearDown()
    }

    private func avatar(frame: NSRect) -> View {
        let avatar = View(frame: frame)
        avatar.layer?.contents = StoriesTestSupport.roundedRectImage(side: Int(frame.width * 2), radius: frame.width)
        self.window.contentView!.addSubview(avatar)
        return avatar
    }

    private func restore() {
        self.home.addSubview(content)
        content.frame = NSRect(x: 0.5, y: 0, width: 405, height: 720)
    }

    private func startPending() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.001))
    }

    private func spin(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
    }

    func testRejectsScrolledOutSourceInNSScrollView() {
        let host = self.window.contentView!
        let scroll = NSScrollView(frame: NSRect(x: 600, y: 600, width: 100, height: 100))
        let document = View(frame: NSRect(x: 0, y: 0, width: 100, height: 1000))
        scroll.documentView = document
        host.addSubview(scroll)
        let clipped = View(frame: NSRect(x: 0, y: 900, width: 50, height: 50))
        document.addSubview(clipped)
        scroll.contentView.scroll(to: .zero)
        XCTAssertNil(StoryMorphEndpoint.resolve(clipped, in: host))
    }

    func testAnimationContextLeakedByTablesDoesNotWarpTheMorph() throws {
        let avatar = self.avatar(frame: NSRect(x: 30, y: 400, width: 50, height: 50))
        let leak = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_000_000, { _, _ in
            NSAnimationContext.current.duration = 0
            NSAnimationContext.current.timingFunction = CAMediaTimingFunction(name: .easeOut)
        })
        CFRunLoopAddObserver(CFRunLoopGetMain(), leak, .commonModes)
        defer {
            CFRunLoopObserverInvalidate(leak)
        }
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let transition = try XCTUnwrap(StoryMorphTransition.open(content: self.content, from: avatar, targetRadius: 10, chrome: { _ in false }, restore: { [weak self] in self?.restore() }))
        self.startPending()
        CATransaction.flush()
        let plan = try XCTUnwrap(transition.timeline?.plan)
        var worst: CGFloat = 0
        for _ in 0 ..< 6 {
            self.spin(0.03)
            let presented = try XCTUnwrap(transition.bubble.layer?.presentation()).bounds.size.height
            let expected = plan.state(at: CACurrentMediaTime() - transition.startTime).size.height
            worst = max(worst, abs(presented - expected))
        }
        XCTAssertLessThan(worst, 12, "keyframes must follow the spring even when the run loop's implicit transaction carries an ease-out curve")
        transition.finish()
    }
}
