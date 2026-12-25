import Foundation

public protocol DesktopDisplayLayout: Equatable {
    associatedtype Monitor
    associatedtype WindowRect
    var screens: [PlatformScreen] { get }
    init(_ monitors: [Monitor])
    func screenIndex(for window: WindowRect) -> Int?
    func frame(of window: WindowRect) -> CGRect?
}

public extension DesktopDisplayLayout {
    func screen(for window: WindowRect) -> PlatformScreen? { screenIndex(for: window).map { screens[$0] } }
}

public protocol DesktopDisplaySource: AnyObject {
    associatedtype Monitor
    func currentMonitors() -> [Monitor]
    func observeDisplayChanges(_ handler: @escaping () -> Void) -> PlatformObservation
}

public extension PlatformScreensStore where Layout: DesktopDisplayLayout {
    convenience init<Source: DesktopDisplaySource>(source: Source) where Source.Monitor == Layout.Monitor {
        self.init(initial: Layout([]), readLayout: { Layout(source.currentMonitors()) }, readScreens: { $0.screens }, observeChanges: source.observeDisplayChanges)
    }
    convenience init<Source: DesktopDisplaySource, Windows: DesktopWindowSource>(source: Source, windows: Windows?)
        where Source.Monitor == Layout.Monitor, Windows.Details.Layout == Layout {
        self.init(initial: Layout([]), readLayout: { Layout(source.currentMonitors()) }, readScreens: { $0.screens },
                  readWindow: { number, layout in windows?.info(number: number, in: layout) }, observeChanges: source.observeDisplayChanges)
    }
    func screen(for window: Layout.WindowRect) -> PlatformScreen? { currentLayout().screen(for: window) }
    func frame(of window: Layout.WindowRect) -> CGRect? { currentLayout().frame(of: window) }
}

public final class PlatformScreensStore<Layout: Equatable>: PlatformScreens, PlatformWindowInspecting {
    private let readLayout: () -> Layout
    private let readScreens: (Layout) -> [PlatformScreen]
    private let readWindow: ((Int, Layout) -> PlatformWindowInfo?)?
    private let lock = NSLock()
    private var layout: Layout
    private var refreshGeneration: UInt64 = 0
    private var layoutGeneration: UInt64 = 0
    private var observers: [UInt64: () -> Void] = [:]
    private var nextObserverID: UInt64 = 1
    private var sourceObservation: PlatformObservation?

    public init(
        initial: Layout,
        readLayout: @escaping () -> Layout,
        readScreens: @escaping (Layout) -> [PlatformScreen],
        readWindow: ((Int, Layout) -> PlatformWindowInfo?)? = nil,
        observeChanges: (@escaping () -> Void) -> PlatformObservation
    ) {
        self.layout = initial
        self.readLayout = readLayout
        self.readScreens = readScreens
        self.readWindow = readWindow
        self.sourceObservation = observeChanges { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    deinit {
        sourceObservation?.cancel()
    }

    public var main: PlatformScreen? {
        all.first
    }

    public var all: [PlatformScreen] {
        readScreens(currentLayout())
    }

    public func inspectWindow(number: Int) -> PlatformWindowInfo? {
        readWindow?(number, currentLayout())
    }

    public func currentLayout() -> Layout {
        lock.lock()
        defer { lock.unlock() }
        return layout
    }

    public func observeParameters(_ handler: @escaping () -> Void) -> PlatformObservation {
        let id: UInt64
        lock.lock()
        id = nextObserverID
        nextObserverID &+= 1
        if nextObserverID == 0 { nextObserverID = 1 }
        observers[id] = handler
        lock.unlock()
        return PlatformBlockObservation { [weak self] in
            self?.removeObserver(id: id)
        }
    }

    public func refresh() {
        let generation = lock.withLock {
            refreshGeneration &+= 1
            return refreshGeneration
        }
        let updated = readLayout()
        let (delivery, handlers): (UInt64, [UInt64: () -> Void]) = lock.withLock {
            guard generation == refreshGeneration, updated != layout else { return (layoutGeneration, [:]) }
            layout = updated
            layoutGeneration &+= 1
            return (layoutGeneration, observers)
        }
        for (id, handler) in handlers {
            let (isCurrent, isObserved) = lock.withLock { (layoutGeneration == delivery, observers[id] != nil) }
            guard isCurrent else { return }
            if isObserved { handler() }
        }
    }

    private func removeObserver(id: UInt64) {
        lock.lock()
        let removed = observers.removeValue(forKey: id)
        lock.unlock()
        withExtendedLifetime(removed) {}
    }
}
