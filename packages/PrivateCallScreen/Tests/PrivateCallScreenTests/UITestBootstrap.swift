#if canImport(AppKit)
import AppKit
import LoomAppKit
#endif
import Colors
import ColorPalette
import ThemeSettings
import InAppSettings
import LoomCore
import LoomUI
import PlatformServices
import TelegramTheme

enum UITestBootstrap {
    private static let installed: Void = {
        System.updateScaleFactor(2)
        #if canImport(AppKit)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        System.liquidGlass = false
        TestImages.registerNamedImages()
        let image: (TelegramThemeImage) -> LoomImage = { LoomImage(TestImages.stub(String(describing: $0))) }
        #else
        let image: (TelegramThemeImage) -> LoomImage = { _ in
            LoomImage(LoomPixelImage(width: 16, height: 16, bytesPerRow: 64, pixels: [UInt8](repeating: 0, count: 16 * 64))!, size: CGSize(width: 16, height: 16))
        }
        #endif
        _ = TestStrings.loaded
        TelegramThemeHooks.install(TelegramThemeHooks(
            image: image,
            icons: { generateIcons(from: $0, bubbled: $1) },
            setDefaultTheme: { _ in },
            liteMode: { .standart },
            darkAppearance: { theme }))
        let telegramTheme = generateTheme(palette: dayClassicPalette, cloudTheme: nil, bubbled: false, fontSize: 13, wallpaper: ThemeWallpaper(), liquidGlass: false)
        telegramUpdateTheme(telegramTheme, window: nil, animated: false)
    }()

    static func install() {
        _ = installed
    }
}

#if canImport(AppKit)
private enum TestImages {
    private static let namedImages: [NSImage] = ["Icon_SearchField", "Icon_SearchClear", "Icon_Quote", "Icon_Quote_Collapse", "Icon_Quote_Expand"].map { name in
        if let image = NSImage(named: name) {
            return image
        }
        let image = stub(name)
        image.setName(name)
        return image
    }

    static func registerNamedImages() {
        _ = namedImages
    }

    static func stub(_ name: String) -> NSImage {
        let hash = name.unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) }
        let offset = CGFloat((hash & 0x7fffffff) % 12)
        return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            PlatformColor.black.nsColor.setFill()
            NSRect(x: offset, y: 0, width: 4, height: rect.height).fill()
            return true
        }
    }
}
#endif
