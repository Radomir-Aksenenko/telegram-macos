import Foundation
import PlatformServices

public struct LinuxWindowRecord: Equatable {
    public let handle: UInt
    public var processIdentifier: Int32
    public var applicationName: String?
    public var isVisible: Bool
    public var isMinimized: Bool
    public var isHidden: Bool
    public var isTopLevel: Bool
    public var isUtility: Bool

    public init(handle: UInt, processIdentifier: Int32, applicationName: String? = nil,
                isVisible: Bool = true, isMinimized: Bool = false, isHidden: Bool = false,
                isTopLevel: Bool = true, isUtility: Bool = false) {
        self.handle = handle
        self.processIdentifier = processIdentifier
        self.applicationName = applicationName
        self.isVisible = isVisible
        self.isMinimized = isMinimized
        self.isHidden = isHidden
        self.isTopLevel = isTopLevel
        self.isUtility = isUtility
    }
}

public struct LinuxWindowDetails: Equatable {
    public let window: LinuxWindowRecord
    public let title: String?
    public let frameBounds: LinuxRect
    public let isAbove: Bool

    public init(window: LinuxWindowRecord, title: String?, frameBounds: LinuxRect, isAbove: Bool = false) {
        self.window = window
        self.title = title
        self.frameBounds = frameBounds
        self.isAbove = isAbove
    }

    func info(in layout: LinuxDisplayLayout) -> PlatformWindowInfo? {
        guard window.processIdentifier > 0, window.isTopLevel, window.isVisible, !window.isHidden, !window.isMinimized,
              !frameBounds.isEmpty, let frame = layout.frame(of: frameBounds) else { return nil }
        return PlatformWindowInfo(processIdentifier: window.processIdentifier,
                                  layer: isAbove || window.isUtility ? 3 : 0,
                                  ownerName: Self.text(window.applicationName),
                                  title: Self.text(title),
                                  frame: frame)
    }

    private static func text(_ value: String?) -> String? {
        value.flatMap { $0.isEmpty ? nil : $0 }
    }
}

public protocol LinuxWindowSource: AnyObject {
    func window(_ handle: UInt) -> LinuxWindowDetails?
}

extension LinuxWindowSource {
    func info(number: Int, in layout: LinuxDisplayLayout) -> PlatformWindowInfo? {
        guard number > 0, let details = window(UInt(number)), details.window.handle == UInt(number) else { return nil }
        return details.info(in: layout)
    }
}
