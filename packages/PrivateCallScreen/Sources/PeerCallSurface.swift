import Foundation
import InputDataUI
import LoomUI

struct PeerCallSurfaceUpdate {
    var state: PeerCallState
    var arguments: Arguments
    var size: CGSize
    var animated: Bool
    var videos: [PeerCallVideoFrames.Video]
}

enum PeerCallBackdropMedia {
    static var isAvailable: Bool {
    #if arch(arm64)
        return true
    #else
        return false
    #endif
    }
}

final class PeerCallMedia: LoomScreenLibrary {
    let chrome = PeerCallChrome()
    let video: PeerCallVideoFrames
    private let avatars: (any PeerCallAvatarImages)?
    var audioLevel: ((Double) -> Void)?

    init(avatars: (any PeerCallAvatarImages)? = nil) {
        self.avatars = avatars
        video = PeerCallVideoFrames(photos: avatars)
    }

    func bind(_ screen: inout LoomScreenConfiguration) {
        screen.libraries = chrome.bindings()
        screen.images = video
    }

    func attach(_ screen: LoomScreenController) { chrome.screen = screen }

    func updateAudioLevel(_ level: Float) {
        audioLevel?(Double(max(0, min(1, level))))
    }

    func update(_ update: PeerCallSurfaceUpdate) {
        let peer = update.state.peer?._asPeer()
        avatars?.update([peer].compactMap { $0 } + update.state.externalState.participants.map { $0._asPeer() })
        let appearance = PeerCallSurfaceAppearance(metal: PeerCallBackdropMedia.isAvailable, avatar: peer.flatMap { avatars?.imageName($0.id) } ?? "")
        chrome.update(update.state, arguments: update.arguments, size: update.size, animated: update.animated, appearance: appearance, videos: video.bind(update.videos))
    }
}

final class PeerCallSurface {
    let media: PeerCallMedia
    private let controller: LoomScreenController

    init?(environment: LoomUIEnvironment?, avatars: (any PeerCallAvatarImages)? = nil) {
        guard let environment else { return nil }
        let media = PeerCallMedia(avatars: avatars)
        guard let controller = LoomScreens.controller("call.peer", environment: environment, native: ["media": media]) as? LoomScreenController else { return nil }
        self.media = media
        self.controller = controller
        controller.loadViewIfNeeded(.zero)
        #if os(macOS)
        loomView?.dragThreshold = 0
        #endif
        loomView?.passesThroughNonInteractive = true
        loomView?.claimsUnhandledHit = { _ in true }
        media.audioLevel = { [weak controller] level in
            controller?.set("level", .double(level))
        }
    }

    private(set) lazy var view = controller.view
    var loomView: LoomView? { controller.loomView }

    var frame: CGRect {
        get { view.frame }
        set {
            let sizeChanged = view.frame.size != newValue.size || loomView?.frame.size != newValue.size
            view.frame = newValue
            if sizeChanged { controller.viewDidResized(newValue.size) }
        }
    }

    func resize(to size: CGSize) {
        if frame.size != size || loomView?.frame.size != size {
            frame = CGRect(origin: frame.origin, size: size)
        }
    }

    func setAnimationsActive(_ active: Bool) {
        controller.set("animating", .bool(active))
    }

    func update(_ update: PeerCallSurfaceUpdate) {
        media.update(update)
    }
}

public enum PeerCallChromePrewarm {
    private static var prepared = false
    private static var warmed = false

    public static func prepare() {
        guard !prepared else { return }
        prepared = true
        DispatchQueue.global(qos: .utility).async {
            _ = try? LoomScreenSource.bundled(id: "call.peer", bundle: .module).bundledDocument()
        }
    }

    public static func warmOnce(dark: Bool, environment: LoomUIEnvironment) {
        guard !warmed else { return }
        warmed = true
        run(dark: dark, environment: environment)
    }

    public static func run(dark: Bool, environment: LoomUIEnvironment? = nil) {
        run(dark: dark, environment: environment, onLoaded: nil)
    }

    private static func withPool(_ body: () -> Void) {
        #if canImport(ObjectiveC)
        autoreleasepool(invoking: body)
        #else
        body()
        #endif
    }

    private static func warmMaterial(dark: Bool) {
        #if os(macOS)
        LoomMaterialWarmup.warm("dark", dark: dark)
        #endif
    }

    static func run(dark: Bool, environment: LoomUIEnvironment?, onLoaded: ((LoomScreenController, PeerCallMedia) -> Void)?) {
        withPool {
            _ = try? LoomScreenSource.bundled(id: "call.peer", bundle: .module).bundledDocument()
            warmMaterial(dark: dark)
            guard let environment else { return }
            let media = PeerCallMedia()
            guard let controller = LoomScreens.controller("call.peer", environment: environment, native: ["media": media]) as? LoomScreenController else { return }
            withExtendedLifetime(media) {
                controller.loadViewIfNeeded(CGRect(x: 0, y: 0, width: 720, height: 560))
                let size = CGSize(width: 720, height: 560)
                media.update(PeerCallSurfaceUpdate(state: PeerCallState(), arguments: Arguments(openSettings: {}, addMembers: { _ in }), size: size, animated: false, videos: []))
                controller.loomView?.updateNow()
                onLoaded?(controller, media)
            }
        }
    }
}
