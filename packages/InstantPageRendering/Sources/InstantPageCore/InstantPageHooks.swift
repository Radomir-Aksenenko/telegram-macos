import Foundation

public struct InstantPageHooks {
    public let audioPlayer: () -> AnyObject?

    public init(audioPlayer: @escaping () -> AnyObject?) {
        self.audioPlayer = audioPlayer
    }

    public static var shared: InstantPageHooks = InstantPageHooks(audioPlayer: { return nil })
}

public func installInstantPageHooks(_ hooks: InstantPageHooks) {
    InstantPageHooks.shared = hooks
}
