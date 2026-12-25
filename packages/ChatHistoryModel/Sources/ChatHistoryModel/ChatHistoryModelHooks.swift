import Foundation
import Postbox
import TelegramCore
import TelegramContext
import TelegramUtils
import ChatInputText

public struct ChatInputContextQueryTypes: OptionSet {
    public var rawValue: Int32
    public init() { self.rawValue = 0 }
    public init(rawValue: Int32) { self.rawValue = rawValue }

    public static let swapEmoji = Self(rawValue: 1 << 7)
}

public struct ChatHistoryModelHooks {
    public let textInputStateContextQueryRange: (ChatTextInputState, Bool) -> (Range<String.Index>, ChatInputContextQueryTypes, Range<String.Index>?)?
    public let interactiveDiceEmojis: (AppConfiguration) -> [String]

    public init(
        textInputStateContextQueryRange: @escaping (ChatTextInputState, Bool) -> (Range<String.Index>, ChatInputContextQueryTypes, Range<String.Index>?)? = { _, _ in nil },
        interactiveDiceEmojis: @escaping (AppConfiguration) -> [String] = { _ in [] }
    ) {
        self.textInputStateContextQueryRange = textInputStateContextQueryRange
        self.interactiveDiceEmojis = interactiveDiceEmojis
    }

    private static var _shared: ChatHistoryModelHooks?
    public static let placeholder = ChatHistoryModelHooks()

    public static var shared: ChatHistoryModelHooks {
        if let value = _shared { return value }
        assertionFailure("ChatHistoryModelHooks.install must be called before the chat interface model is used")
        return .placeholder
    }

    public static func install(_ hooks: ChatHistoryModelHooks) {
        assert(Thread.isMainThread, "ChatHistoryModelHooks.install must be called on the main thread")
        _shared = hooks
    }
}
