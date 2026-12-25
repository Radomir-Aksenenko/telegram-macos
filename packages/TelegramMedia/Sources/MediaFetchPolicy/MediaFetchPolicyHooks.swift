import Foundation
import LockdownMode
import PlatformServices

public enum MediaFetchCategory: Int32 {
    case image
    case file
    case voice
    case animation
}

func confirmLockdownCategory(for window: PlatformWindow, category: LockdownMode.Category, scope: LockdownMode.Scope = .baseline, title: String, information: String, action: String, blockedInformation: String, useLoomCaption: Bool = true, completion: @escaping (Bool) -> Void) {
    MediaRenderHooks.shared.confirmLockdownCategory(window, category, scope, title, information, action, blockedInformation, useLoomCaption, completion)
}
