import AppAnalytics
import AvatarEditorUI
import ChatCore
import ChatModeTypes
import EntertainmentUI
import FeatureNavigation
import FeatureScreensUI
import Foundation
import ImageCanvasUI
import InputDataUI
import LoomCore
import LoomUI
import OnDeviceSpeech
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramHelpers
import TelegramMediaImages
import TelegramTheme

extension StickerPremiumPreview: @retroactive AvatarEditorStickerPremiumPreview {}

public func makeWholeStickerImage(_ image: LoomPixelImage) -> Signal<EntertainmentStickerImage?, NoError> {
    return Signal { subscriber in
        var result: EntertainmentStickerImage?
        if let (data, size) = stickerWebP(from: image) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("sticker_\(Int64.random(in: 0 ... Int64.max)).webp")
            if (try? data.write(to: url, options: .atomic)) != nil {
                result = EntertainmentStickerImage(url: url, dimensions: PixelDimensions(width: Int32(size.width), height: Int32(size.height)))
            }
        }
        subscriber.putNext(result)
        subscriber.putCompletion()
        return EmptyDisposable
    }
    |> runOn(.concurrentDefaultQueue())
    |> deliverOnMainQueue
}

public func presentStickerImageEditor(context: any AccountContextProtocol, window: PlatformWindow, analyticsContext: AnalyticsContext, journey: AnalyticsStickerJourney? = nil, doneMenu: ((EntertainmentStickerImage, @escaping () -> Void) -> [ContextMenuItem])?, completion: @escaping (EntertainmentStickerImage) -> Void) {
    let presentation = analyticsContext.beginPresentation()
    FeatureFilePanelsHooks.filePanel(with: FeatureFilePanelsHooks.photoExts + ["webp"], allowMultiple: false, for: window, analyticsContext: analyticsContext, cancelled: { journey?.cancel() }, completion: { paths in
        defer { withExtendedLifetime(presentation) {} }
        guard let paths else {
            journey?.discard()
            return
        }
        guard let path = paths.first else {
            journey?.fail(.imageUnreadable)
            return
        }
        _ = (isolatedImageSignal(URL(fileURLWithPath: path)) |> deliverOnMainQueue).start(next: { image in
            guard let image else {
                journey?.fail(.imageUnreadable)
                return
            }
            journey?.imageSelected()
            #if os(macOS)
            if #available(macOS 14.0, *), let handlerWindow = window as? HandlerWindow {
                let stickerImage: (URL, CGSize) -> EntertainmentStickerImage = { url, size in
                    EntertainmentStickerImage(url: url, dimensions: PixelDimensions(width: Int32(size.width), height: Int32(size.height)))
                }
                let menu: ((URL, CGSize, @escaping () -> Void) -> [ContextMenuItem])? = doneMenu.map { doneMenu in
                    { url, size, close in doneMenu(stickerImage(url, size), close) }
                }
                let cutout = ImageCutout(image, window: handlerWindow) { completion(stickerImage($0, $1)) }
                cutout.doneMenu = menu
                cutout.presented = { journey?.editorShown() }
                cutout.cancelled = { journey?.cancel() }
                cutout.prepared = { journey?.editorApplied(mode: $0 ? .cutout : .wholeImage) }
                cutout.failed = { journey?.blocked(.preparation) }
                guard let controller = LoomScreens.modal("imagecanvas.cutout", context: context, state: ["allowsWholeImage": true], native: ["cutout": cutout]) else {
                    journey?.fail(.preparation)
                    presentation.end()
                    return
                }
                controller.screen.analyticsContext = analyticsContext
                let onDeinit = controller.onDeinit
                controller.onDeinit = {
                    onDeinit?()
                    journey?.endEditor()
                    presentation.end()
                }
                LoomScreens.present(controller, for: handlerWindow, style: .alert)
                return
            }
            #endif
            _ = analyticsContext.preservingPresentation(makeWholeStickerImage(image)).start(next: { result in
                if let result {
                    journey?.preparedWithoutEditor()
                    completion(result)
                } else {
                    journey?.fail(.preparation)
                }
            })
        })
    })
}

public func installEntertainment(launchSendFlight: @escaping (any ChatInteractionProtocol, LoomHost, CGRect, LoomHostLayer?, MediaId) -> Void) {
    var hooks = EntertainmentUIHooks(launchSendFlight: launchSendFlight)
    hooks.appendPackEmojiWithContext = { interaction, text, analyticsContext in
        if let interaction = interaction as? ChatInteraction {
            interaction.appendTextObserved(text, analyticsContext: analyticsContext)
        } else {
            let presentation = analyticsContext.beginPresentation()
            defer { presentation.end() }
            _ = interaction.appendText(text.excludingAnalytics, selectedRange: nil)
        }
    }
    hooks.sendPackStickerWithContext = { interaction, file, silent, scheduled, analyticsContext in
        if let interaction = interaction as? ChatInteraction {
            interaction.sendAppFileObserved(file, silent, nil, scheduled, nil, nil, nil, analyticsContext: analyticsContext)
        } else {
            let presentation = analyticsContext.beginPresentation()
            defer { presentation.end() }
            interaction.sendFile(file, silent: silent, query: nil, scheduled: scheduled, collectionId: nil)
        }
    }
    hooks.sendCreatedStickerWithAnalytics = { interaction, file, analyticsContext, request in
        if let interaction = interaction as? ChatInteraction, let send = interaction.sendCreatedStickerWithAnalytics {
            send(file, analyticsContext, request)
        } else {
            request?.end()
            let presentation = analyticsContext.beginPresentation()
            withExtendedLifetime(presentation) {
                interaction.sendFile(file, silent: false, query: nil, scheduled: false, collectionId: nil)
            }
        }
    }
    hooks.emojiPanelCategories = {
        return EmojiPanelStore.shared.panel().categories
    }
    EntertainmentUIHooks.install(hooks)
    AppActions.register(.featureEmojiPicker) { context, request in
        EmojiesControllerMode(rawValue: request.mode).flatMap { AppEmojiPicker(context, mode: $0, peerId: request.peerId, selected: request.selected, sendAnimatedEmoji: { sticker, _, _, _, from in request.pick(sticker, from) }) }
    }
    AppActions.register(.avatarEditorMakeStickerPremiumPreview) { context, _ in StickerPremiumPreview(account: context.account) }
    AppActions.register(.entertainmentMakeStickerImage) { presentStickerImageEditor(context: $0, window: $1.0, analyticsContext: $1.1, journey: $1.2, doneMenu: $1.3, completion: $1.4) }
}

public final class AppEmojiPicker: EmojiPicker {
    public let controller: LoomScreenController
    public let panel: EmojiesPanel
    public let interactions: EntertainmentInteractions
    public let chatInteraction: ChatInteraction

    public init?(
        _ context: any AccountContextProtocol,
        mode: EmojiesControllerMode = .emoji,
        peerId: PeerId? = nil,
        selected: [Int64] = [],
        presentation: TelegramPresentationTheme? = nil,
        ignorePremium: Bool = false,
        glass: Bool = false,
        glassSurface: Bool = false,
        staticEmojiFilter: ((String) -> Bool)? = nil,
        analyticsScreen: AnalyticsScreen? = nil,
        analyticsContext: AnalyticsContext? = nil,
        sendEmoji: ((String, CGRect?) -> Void)? = nil,
        sendAnimatedEmoji: ((StickerPackItem, StarGift.UniqueGift?, StickerPackCollectionInfo?, Int32?, CGRect?) -> Void)? = nil
    ) {
        panel = EmojiesPanel(selectedItems: selected.map(Self.item))
        guard let controller = LoomScreens.controller("entertainment.emojies", context: context, state: ["mode": .string(mode.rawValue), "ignorePremium": .bool(ignorePremium), "glass": .bool(glass), "glassSurface": .bool(glassSurface)], native: ["panel": panel, "presentation": presentation as Any, "staticEmojiFilter": staticEmojiFilter as Any]) as? LoomScreenController else {
            return nil
        }
        if let analyticsContext { controller.analyticsContext = analyticsContext }
        if let analyticsScreen { controller.analyticsScreen = analyticsScreen }
        interactions = EntertainmentInteractions(.emoji, peerId: peerId ?? context.peerId)
        if let sendEmoji { interactions.sendEmoji = sendEmoji }
        if let sendAnimatedEmoji { interactions.sendAnimatedEmoji = sendAnimatedEmoji }
        chatInteraction = ChatInteraction(chatLocation: .peer(peerId ?? context.peerId), context: context)
        if let analyticsContext { chatInteraction.inheritedAnalyticsContext = analyticsContext }
        panel.update(with: interactions, chatInteraction: chatInteraction)
        self.controller = controller
    }

    private static func item(_ fileId: Int64) -> EmojiesSectionRowItem.SelectedItem { .init(source: .custom(fileId), type: .normal) }
    public func select(_ fileIds: [Int64]) { panel.setSelectedItems(fileIds.map(Self.item)) }
    public func showTopic(_ title: String, color: Int32) { panel.setExternalForumTitle(title, iconColor: color) }
}
