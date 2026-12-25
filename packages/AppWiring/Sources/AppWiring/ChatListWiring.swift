import ApiCredentials
import ChatListUI
import ChatModeTypes
import ChatUI
import FeatureScreensUI
import Foundation
import InputDataUI
import InputView
import LoomCore
import LoomUI
import PeerInfoUI
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore

extension PeerInfoSession: @retroactive ChatListPeerInfoController {}

private let crashReportStore = CrashReportStore(handledKey: "crashReports.handledUntil." + ApiEnvironment.prefix)
private let harnessBundleIdentifier = "org.telegram.agent-harness"
private let harnessCrashReportStore = CrashReportStore(handledKey: "crashReports.teleharness.handledUntil." + ApiEnvironment.prefix, processName: "Dictator", formerNames: ["Teleharness"], bundleIdentifier: harnessBundleIdentifier)

private var crashReportSource: String {
    switch Configuration.value(for: .source) {
    case "APP_STORE": return "appstore"
    case "STABLE": return "stable"
    case "BETA": return "beta"
    case "ALPHA": return "alpha"
    case "GITHUB": return "github"
    default: return "debug"
    }
}

private func crashReportIcon(bundleIdentifier: String? = nil) -> LoomPixelImage? {
    let workspace = Platform.current.workspace
    let size = CGSize(width: 60, height: 60)
    if let application = bundleIdentifier.flatMap(workspace.urlForApplication(withBundleIdentifier:)) {
        return workspace.iconImage(forFile: application.path, pixelSize: size)?.cgImage
    }
    return Platform.current.application.icon?.bitmap(pixelSize: size)?.cgImage
}

private func sendCrashReports(_ reports: [CrashReport], caption: String, context: any AppAccountContext) {
    _ = (namedPeer(crashReportsBotUsername, context: context) |> take(1) |> deliverOnMainQueue).start(next: { peer in
        guard let peer else {
            LoomAppUI.toast(L.crashReport.couldNotOpenBot(crashReportsBotUsername), for: context.window)
            return
        }
        context.openChat(.peer(peer.id), opened: { page in
            guard let interaction = ChatController.binding(page)?.chatInteraction else { return }
            LoomScreens.present("media.preview_sender", context: context, state: ["asMedia": false],
                native: ["urls": reports.map { $0.url }, "interaction": interaction, "caption": Updated_ChatTextInputState(string: caption)])
        })
    })
}

public func makeChatListCrashReportCard(_ context: any AccountContextProtocol, reports: CrashReportStore? = nil, harnessReports: CrashReportStore? = nil) -> Signal<ChatListCrashReportCard?, NoError> {
    let appReports = reports ?? crashReportStore
    let agentReports = harnessReports ?? harnessCrashReportStore
    return combineLatest(appReports.reports, agentReports.reports) |> deliverOnMainQueue |> map { reports, harnessReports -> ChatListCrashReportCard? in
        let harness = reports.isEmpty
        let pending = harness ? harnessReports : reports
        guard let newest = pending.first else { return nil }
        let store = harness ? agentReports : appReports
        let title = harness ? L.chatListUI.hooksInstallDictatorQuitUnexpectedly(pending.count)
            : pending.count == 1 ? L.crashReport.cardTitle : L.crashReport.cardTitleTimes(pending.count)
        let caption = harness ? L.chatListUI.hooksInstallDictatorCrashReport(newest.appVersion, newest.buildVersion)
            : L.crashReport.caption(newest.appVersion, newest.buildVersion, crashReportSource)
        let dismiss = { store.markHandled(pending) }
        return ChatListCrashReportCard(id: newest.incidentId, title: title, info: L.crashReport.cardInfo, icon: crashReportIcon(bundleIdentifier: harness ? harnessBundleIdentifier : nil), action: {
            dismiss()
            if let accountContext = context as? any AppAccountContext {
                sendCrashReports(pending, caption: caption, context: accountContext)
            }
        }, dismiss: dismiss)
    }
}
