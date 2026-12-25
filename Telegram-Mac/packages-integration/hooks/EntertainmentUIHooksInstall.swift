import Foundation
import LoomUI
import PlatformServices
import TelegramTheme
import TelegramCore
import TelegramContext
import ChatUI
import TelegramHelpers
import AppWiring

func installEntertainmentUIHooks() {
    installEntertainment { chatInteraction, host, rect, sourceLayer, mediaId in
        guard let flight = (chatInteraction as? ChatInteraction)?.mediaSendFlight, let view = host.appKitView,
              let source = ChatMediaSendFlightSource(view: view, rect: rect, sourceLayer: sourceLayer?.appKitLayer, isOwnLayer: sourceLayer === view.layer, capture: view.snapshotBitmap(in: rect)?.cgImage) else { return }
        flight.launch(source, mediaId: mediaId)
    }
}
