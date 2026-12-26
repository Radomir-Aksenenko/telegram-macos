#if canImport(AppKit)
import AppKit
import LoomAppKit
import QuartzCore
typealias TestWindow = Window
#else
import Foundation
typealias TestWindow = PortableWindow
#endif
import Colors
import LoomCore
import LoomSignalBridge
import LoomUI
import PlatformServices
import Strings
import XCTest

enum StoriesTestSupport {
    static func registerThemeImages() {
        #if canImport(AppKit)
        for name in ["Icon_SearchField", "Icon_SearchClear", "Icon_Quote", "Icon_Quote_Collapse", "Icon_Quote_Expand"] where NSImage(named: name) == nil {
            let image = NSImage(size: NSSize(width: 10, height: 10))
            image.lockFocus()
            PlatformColor(white: 0.5, alpha: 1).nsColor.setFill()
            NSRect(x: 0, y: 0, width: 10, height: 10).fill()
            image.unlockFocus()
            image.setName(name)
        }
        #endif
    }

    static func roundedRectImage(side: Int, radius: CGFloat) -> LoomPixelImage {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let r = min(Double(radius), Double(side) / 2.0)
        let s = Double(side)
        for y in 0 ..< side {
            for x in 0 ..< side {
                let px = Double(x) + 0.5
                let py = Double(y) + 0.5
                let dx = max(r - px, px - (s - r), 0)
                let dy = max(r - py, py - (s - r), 0)
                let inside = r <= 0 ? true : (dx * dx + dy * dy <= r * r)
                if inside {
                    let i = (y * side + x) * 4
                    bytes[i] = 255
                    bytes[i + 1] = 45
                    bytes[i + 2] = 85
                    bytes[i + 3] = 255
                }
            }
        }
        return PlatformImage(width: side, height: side, pixels: PlatformPixels(premultipliedRGBA: Data(bytes)))!.cgImage!
    }

    static func transparentImage(width: Int, height: Int) -> PlatformImage {
        PlatformImage(width: width, height: height, pixels: PlatformPixels(premultipliedRGBA: Data(count: width * height * 4)))!
    }

    static func flushTransactions() {
        #if canImport(QuartzCore)
        CATransaction.flush()
        #endif
    }

    static func withAutoreleasePool<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: body)
        #else
        return try body()
        #endif
    }

    static func isAnimating(_ layer: LoomHostLayer?, key: String) -> Bool {
        #if canImport(AppKit)
        return layer?.appKitLayer?.animation(forKey: key) != nil
        #else
        return layer?.appKitLayer?.animationKeys()?.contains(key) == true
        #endif
    }

    static func hasHoldReleaseAnimation(on layer: LoomHostLayer?) -> Bool {
        #if canImport(AppKit)
        guard let fade = layer?.appKitLayer?.animation(forKey: "loom.mirror.opacity") as? CAKeyframeAnimation else {
            return false
        }
        let values = fade.values?.compactMap { ($0 as? NSNumber)?.doubleValue }
        return values == [0, 1] && abs(fade.duration - 0.2) < 1e-9
        #else
        guard let shown = layer?.appKitLayer?.presentation()?.opacity else {
            return false
        }
        return shown < 0.99
        #endif
    }

    static func presentationSize(of layer: LoomHostLayer?) -> CGSize? {
        layer?.appKitLayer?.presentation()?.bounds.size
    }

    static func presentationFrame(of layer: LoomHostLayer?) -> CGRect? {
        layer?.appKitLayer?.presentation()?.frame
    }

    static func presentationScale(of layer: LoomHostLayer?) -> CGFloat? {
        #if canImport(AppKit)
        return layer?.appKitLayer?.presentation()?.transform.m11
        #else
        return layer?.appKitLayer?.shownScale.width
        #endif
    }

    static func presentationScaleEqual(_ layer: LoomHostLayer?) -> Bool {
        #if canImport(AppKit)
        guard let t = layer?.appKitLayer?.presentation()?.transform else { return false }
        return abs(t.m11 - t.m22) < 1e-9
        #else
        guard let s = layer?.appKitLayer?.shownScale else { return false }
        return abs(s.width - s.height) < 1e-9
        #endif
    }
}

extension TestWindow {
    static func make(rect: CGRect, key: Bool = false) -> TestWindow {
        #if canImport(AppKit)
        final class KeyWindow: Window {
            override var isKeyWindow: Bool { true }
        }
        let window = key
            ? KeyWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
            : Window(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
        #else
        let window = PortableWindow(size: rect.size)
        if key {
            window.makeKeyAndOrderFront(nil)
        }
        return window
        #endif
    }

    var hostRoot: LoomHostView {
        #if canImport(AppKit)
        return contentView!
        #else
        return root
        #endif
    }

    func setHostRoot(_ view: LoomHostView) {
        #if canImport(AppKit)
        contentView = view
        #else
        root.addSubview(view)
        #endif
    }

    func sendKey(_ key: KeyboardKey, modifiers: PlatformModifierFlags = []) throws {
        #if canImport(AppKit)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: modifiers.rawValue),
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: key.rawValue
        ))
        if event.window == nil {
            _ = routeKeyDown(event, isKeyWindow: { self.isKeyWindow })
        } else {
            sendEvent(event)
        }
        #else
        let mods = DesktopKeyModifiers([DesktopKeyModifiers.shift, .control, .alt, .meta].filter { modifiers.isSuperset(of: $0.platformFlags) })
        let event = DesktopInputEvent(typeMask: PlatformEventKind.keyDown.mask, kind: .keyDown, hostWindow: self, characters: "", charactersIgnoringModifiers: "", keyPress: key.rawValue, modifiers: mods, location: .zero)
        sendEvent(event)
        #endif
    }

    func makeMouseEvent(_ kind: PlatformEventKind, at point: CGPoint) throws -> PlatformInputEvent {
        #if canImport(AppKit)
        let type = NSEvent.EventType(rawValue: UInt(kind.mask.trailingZeroBitCount))!
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        #else
        return DesktopInputEvent(typeMask: kind.mask, kind: kind, hostWindow: self, clickCount: 1, location: point)
        #endif
    }

    func makeScrollEvent(phase: PlatformScrollPhase, dx: Int32, dy: Int32) throws -> PlatformInputEvent {
        #if canImport(AppKit)
        let phases: [PlatformScrollPhase: Int64] = [.began: 1, .active: 2, .ended: 4, .cancelled: 8]
        let scroll = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
        scroll.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        scroll.setIntegerValueField(.scrollWheelEventScrollPhase, value: phases[phase] ?? 0)
        scroll.location = CGPoint(x: 450, y: CGDisplayBounds(CGMainDisplayID()).height - 350)
        return try XCTUnwrap(NSEvent(cgEvent: scroll))
        #else
        return DesktopInputEvent(typeMask: PlatformEventKind.scroll.mask, kind: .scroll, hostWindow: self, scrollingDeltaX: CGFloat(dx), scrollingDeltaY: CGFloat(dy), hasPreciseScrollingDeltas: true, location: .zero, scrollPhase: phase, momentumScrollPhase: .none)
        #endif
    }
}

extension XCTestCase {
    @discardableResult func show(_ view: LoomHostView) -> TestWindow {
        let window = TestWindow.make(rect: view.bounds)
        window.setHostRoot(view)
        addTeardownBlock {
            #if canImport(AppKit)
            window.contentView = nil
            #endif
            window.close()
        }
        return window
    }
}
