import AppWiring
import ChatCore
import ChatHistoryModel
import ChatListUI
import ChatUI
import DataUsageUI
import FeatureScreensUI
import Foundation
import HiddenChats
import InputDataUI
import InstantPageRendering
import LoomCore
import LoomUI
import MediaRecorder
import PeerInfoUI
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCallsCore
import TelegramContext
@testable import TelegramCore
import XCTest

final class ChatAndMediaWiringTests: WiringTestCase {
    private let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(55))
    private let hiddenPeerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(56))

    private func writeCrashReport(at folder: URL, name: String, procPath: String, incidentId: String, bundleIdentifier: String? = nil) throws {
        var body: [String: Any] = ["procPath": procPath]
        if let bundleIdentifier {
            body["bundleInfo"] = ["CFBundleIdentifier": bundleIdentifier]
        }
        let header: [String: Any] = [
            "bug_type": "309",
            "incident_id": incidentId,
            "app_version": "12.10",
            "build_version": "283256",
        ]
        let headerData = try JSONSerialization.data(withJSONObject: header)
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        var data = Data()
        data.append(headerData)
        data.append(UInt8(ascii: "\n"))
        data.append(bodyData)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try data.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    private func makeMessage(_ id: Int32, peerId: PeerId) -> Message {
        Message(
            stableId: UInt32(id),
            stableVersion: 0,
            id: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id),
            globallyUniqueId: nil,
            groupingKey: nil,
            groupInfo: nil,
            threadId: nil,
            timestamp: 1_700_000_000,
            flags: [.Incoming],
            tags: [],
            globalTags: [],
            localTags: [],
            customTags: [],
            forwardInfo: nil,
            author: nil,
            text: "hi",
            attributes: [],
            media: [],
            peers: SimpleDictionary(),
            associatedMessages: SimpleDictionary(),
            associatedMessageIds: [],
            associatedMedia: [:],
            associatedThreadInfo: nil,
            associatedStories: [:]
        )
    }

    func testPeerInfoSessionConformsToChatListPeerInfoController() {
        let controllerType: any ChatListPeerInfoController.Type = PeerInfoSession.self
        XCTAssertTrue(controllerType == PeerInfoSession.self)
    }

    func testCrashReportCardBuildsFromPendingReportsAndDismisses() throws {
        let context = try account()
        AppHooks.install { context }

        let emptySignal = AppActions.perform(.chatListCrashReportCard, context)
        XCTAssertNotNil(emptySignal)

        let dir = try folder()
        let suiteName = "ChatAndMediaWiringTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appFolder = dir.appendingPathComponent("app")
        let harnessFolder = dir.appendingPathComponent("harness")
        let emptyFolder = dir.appendingPathComponent("empty")
        let past = Date(timeIntervalSinceNow: -60)
        let executablePath = dir.appendingPathComponent("Telegram").path

        let appStore = CrashReportStore(handledKey: "app", directory: appFolder, executablePath: executablePath, homeDirectory: dir.path, defaults: defaults, now: past)
        let emptyHarnessStore = CrashReportStore(handledKey: "emptyHarness", processName: "Dictator", bundleIdentifier: "org.telegram.agent-harness", directory: emptyFolder, defaults: defaults, now: past)
        let harnessStore = CrashReportStore(handledKey: "harness", processName: "Dictator", bundleIdentifier: "org.telegram.agent-harness", directory: harnessFolder, defaults: defaults, now: past)

        var none: ChatListCrashReportCard?
        var resolvedEmpty = false
        let emptyDisposable = (makeChatListCrashReportCard(context, reports: appStore, harnessReports: emptyHarnessStore) |> take(1) |> deliverOnMainQueue).start(next: { card in
            none = card
            resolvedEmpty = true
        })
        waitUntil("Empty crash report stores emit nil") { resolvedEmpty }
        emptyDisposable.dispose()
        XCTAssertNil(none)

        try writeCrashReport(at: appFolder, name: "Telegram-1.ips", procPath: executablePath, incidentId: "inc-app-1")
        appStore.rescan()

        var appCard: ChatListCrashReportCard?
        let appDisposable = (makeChatListCrashReportCard(context, reports: appStore, harnessReports: emptyHarnessStore) |> deliverOnMainQueue).start(next: { card in
            if appCard == nil, card != nil { appCard = card }
        })
        waitUntil("App crash report emits a card") { appCard != nil }
        XCTAssertEqual(appCard?.id, "inc-app-1")
        XCTAssertFalse(appCard?.title.isEmpty ?? true)
        XCTAssertFalse(appCard?.info.isEmpty ?? true)

        appCard?.dismiss()
        var afterDismiss: ChatListCrashReportCard? = appCard
        var resolvedAfterDismiss = false
        let afterDisposable = (makeChatListCrashReportCard(context, reports: appStore, harnessReports: emptyHarnessStore) |> take(1) |> deliverOnMainQueue).start(next: { card in
            afterDismiss = card
            resolvedAfterDismiss = true
        })
        waitUntil("Dismissed crash report emits nil") { resolvedAfterDismiss }
        appDisposable.dispose()
        afterDisposable.dispose()
        XCTAssertNil(afterDismiss)

        try writeCrashReport(at: harnessFolder, name: "Dictator-1.ips", procPath: "/tmp/Dictator", incidentId: "inc-harness-1", bundleIdentifier: "org.telegram.agent-harness")
        harnessStore.rescan()

        var harnessCard: ChatListCrashReportCard?
        let harnessDisposable = (makeChatListCrashReportCard(context, reports: appStore, harnessReports: harnessStore) |> deliverOnMainQueue).start(next: { card in
            if harnessCard == nil, card != nil { harnessCard = card }
        })
        waitUntil("Harness crash report emits a card") { harnessCard != nil }
        harnessDisposable.dispose()
        XCTAssertEqual(harnessCard?.id, "inc-harness-1")
        XCTAssertFalse(harnessCard?.title.isEmpty ?? true)
        harnessCard?.dismiss()
    }

    func testGroupCallPanelDataActionResolvesThroughAppShared() throws {
        let context = try account()
        AppHooks.install { context }
        let info = GroupCallInfo(
            id: 77,
            accessHash: 88,
            participantCount: 5,
            streamDcId: nil,
            title: "Room",
            scheduleTimestamp: nil,
            subscribedToScheduled: false,
            recordingStartTimestamp: nil,
            sortAscending: false,
            defaultParticipantsAreMuted: nil,
            messagesAreEnabled: nil,
            isVideoEnabled: false,
            unmutedVideoLimit: 0,
            isStream: false,
            isCreator: false,
            defaultSendAs: context.peerId
        )
        let summary = GroupCallSummary(info: info, topParticipants: [])
        let signal = try XCTUnwrap(AppActions.perform(.chatInterfaceMakeGroupCallPanelData, context, (peerId, true, summary)))
        var panelData: GroupCallPanelData?
        var completed = false
        let disposable = (signal |> take(1) |> deliverOnMainQueue).start(next: { data in
            panelData = data
            completed = true
        })
        waitUntil("Group call panel data resolves") { completed }
        disposable.dispose()
        XCTAssertEqual(panelData?.peerId, peerId)
        XCTAssertEqual(panelData?.isChannel, true)
        XCTAssertEqual(panelData?.info, info)
        XCTAssertEqual(panelData?.participantCount, 5)
        XCTAssertEqual(panelData?.isJoined, false)
    }

    func testMediaRecorderAndChatHistoryModelHooksWorkThroughAppHooks() throws {
        let context = try account()
        AppHooks.install { context }

        let previousMakeAlert = AlertsLoomScreens.makeAlert
        var alerts: [ModalAlertData] = []
        AlertsLoomScreens.makeAlert = { request in
            alerts.append(request.data)
            return nil
        }
        defer { AlertsLoomScreens.makeAlert = previousMakeAlert }

        MediaRecorderHooks.shared.recordingNotStored(context, 4.0)
        MediaRecorderHooks.shared.videoNotStored(context, 6.0, true)
        waitUntil("Voice and video warning alerts are dispatched") { alerts.count == 2 }
        XCTAssertTrue(alerts.allSatisfy { !$0.info.isEmpty })

        let replacements = ChatHistoryModelHooks.shared.replaceEmojis(":smile:", [])
        XCTAssertEqual(replacements.map(\.emoji), ["😄"])
        XCTAssertEqual(replacements.map(\.range), [NSRange(location: 0, length: 7)])

        let hiddenReady = expectation(description: "Hide peer")
        let hiddenDisposable = HiddenChatsStorage.update(postbox: context.account.postbox, userId: context.peerId) { [hiddenPeerId] in
            $0.adding([hiddenPeerId])
        }.start(completed: { hiddenReady.fulfill() })
        wait(for: [hiddenReady], timeout: 5)
        hiddenDisposable.dispose()

        var visibilityUpdated = false
        let visibilityDisposable = (HiddenChatsContext.context(for: context.account).visibility |> deliverOnMainQueue).start(next: { visibility in
            if visibility.hiddenPeerIds.contains(self.hiddenPeerId) { visibilityUpdated = true }
        })
        waitUntil("Hidden chats visibility updates") { visibilityUpdated }
        visibilityDisposable.dispose()

        let shown = makeMessage(1, peerId: peerId)
        let hidden = makeMessage(2, peerId: hiddenPeerId)
        let filtered = ChatHistoryModelHooks.shared.filterVisibleMessages(context.account, [shown, hidden])
        XCTAssertEqual(filtered.map(\.id), [shown.id])
    }

    func testInstantPageAndCheckForUpdatesHooksResolve() throws {
        let context = try account()
        let previousLinks = AppLinks.shared
        defer {
            if let previousLinks {
                installLinks(previousLinks)
            }
        }
        var links = AppLinks(window: { window })
        var updates: [Bool] = []
        links.update = { updates.append($0) }
        installLinks(links)

        AppHooks.install { context }
        XCTAssertNil(InstantPageHooks.shared.audioPlayer())
        ChatHistoryUIHooks.shared.checkForUpdates()
        XCTAssertEqual(updates, [false])
    }
}
