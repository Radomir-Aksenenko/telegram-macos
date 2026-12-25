import Foundation; import LoomCore
import LoomUI
import SwiftSignalKit
import TelegramTheme
import PlatformServices; import Colors

public final class LoomEmbeddedScreen {
    public let view: LoomView
    public let source: LoomScreenSource
    public private(set) var document: Document
    public weak var account: AnyObject?
    public var externalScroll: ((PlatformInputEvent) -> Bool)?
    public var bindLazyRowResources: ((LoomView) -> Void)?
    public var onEvent: ((String, [Value]) -> Void)?

    public var presentationOverride: TelegramPresentationTheme? {
        didSet {
            guard presentationOverride !== oldValue else { return }
            applyPresentationOverride()
            Self.releaseUnusedOverrideContext()
        }
    }

    public var trust: LoomTrust { source.trust(for: origin, resolver: environment.resolver) }

    private let environment: LoomUIEnvironment
    private let libraries: LoomLibraries?
    private var skinGeneration = LoomSkinHost.generation
    private var origin: LoomScreenOrigin
    private var appliedAppearance: Appearance
    private var appliedThemeAndLanguage: (theme: ObjectIdentifier, language: ObjectIdentifier)
    private let appearanceDisposable = MetaDisposable()
    private var liveReload: LoomScreenSource.LiveReload?
    var overrideSubscription: LoomOverrideWatcher.Subscription? { liveReload?.override }
    static let live = NSHashTable<LoomEmbeddedScreen>.weakObjects()

    public static var visible: [LoomEmbeddedScreen] {
        live.allObjects.filter { $0.view.window?.isVisible == true && !$0.view.isHiddenOrHasHiddenAncestor }
    }

    public var isOverridden: Bool {
        if case .override = origin { return true }
        return false
    }

    public convenience init?(_ source: LoomScreenSource, environment: LoomUIEnvironment, account: AnyObject?, frame: NSRect, state: [String: Value] = [:], libraries: LoomLibraries? = nil, images: LoomImageSource? = nil, media: LoomNativeControlFactory? = nil, mediaMeasure: LoomNativeControlMeasure? = nil, layers: LoomHostedLayerFactory? = nil, automaticallyUpdatesAppearance: Bool = true, prefetchImages: Bool = true, rendersInitially: Bool = true, hostTextRegistry: LoomHostText? = nil, bundledFallback: Document? = nil) {
        self.init(source, environment: environment, account: account, frame: frame, state: state, libraries: libraries, images: images, media: media, mediaMeasure: mediaMeasure, layers: layers, initialAppearance: appAppearance, appearance: automaticallyUpdatesAppearance ? appearanceSignal : .complete(), prefetchImages: prefetchImages, rendersInitially: rendersInitially, hostTextRegistry: hostTextRegistry, bundledFallback: bundledFallback)
    }

    init?(_ source: LoomScreenSource, environment: LoomUIEnvironment, account: AnyObject?, frame: NSRect, state: [String: Value] = [:], libraries: LoomLibraries? = nil, images: LoomImageSource? = nil, media: LoomNativeControlFactory? = nil, mediaMeasure: LoomNativeControlMeasure? = nil, layers: LoomHostedLayerFactory? = nil, initialAppearance: Appearance, appearance: Signal<Appearance, NoError>, prefetchImages: Bool = true, rendersInitially: Bool = true, hostTextRegistry: LoomHostText? = nil, bundledFallback: Document? = nil) {
        let resolver = environment.resolver
        guard let resolved = try? source.resolveInitial(with: resolver, exportAsync: false, bundledFallback: bundledFallback) else { return nil }
        self.source = source
        self.document = resolved.document
        self.origin = resolved.origin
        self.environment = environment
        self.libraries = libraries
        self.appliedAppearance = initialAppearance
        self.appliedThemeAndLanguage = Self.identities(of: initialAppearance)

        let base = environment.currentContext
        if prefetchImages, let prefetch = base.theme.prefetchImages {
            LoomScreenSource.prefetchImages(resolved.origin == .bundled ? source.id : nil, resolved.document, asyncInDebug: false, prefetch: prefetch)
        }
        var initialState = state
        if let slot = resolved.document.meta["widthState"]?.asString { initialState[slot] = .int(Int(frame.width)) }
        if let slot = resolved.document.meta["heightState"]?.asString { initialState[slot] = .int(Int(frame.height)) }

        let accountContext = account as? LoomUIContextProviding
        let view = LoomView(document: resolved.document, context: source.viewContext(base, document: resolved.document, origin: resolved.origin, libraries: libraries, resolver: resolver), initialState: initialState, frame: frame, images: images ?? accountContext?.loomImages, media: LoomScreens.media(media, fallback: accountContext?.loomMedia), layers: layers, trust: source.trust(for: resolved.origin, resolver: resolver), startsSources: false, rendersInitially: false, hostTextRegistry: hostTextRegistry)
        self.view = view
        self.account = account
        Self.live.add(self)
        view.adoptBacking(of: nil)
        if let mediaMeasure { view.mediaMeasure = mediaMeasure }
        view.applyScreenDefaults(from: resolved.document)
        view.hostedViewsFollowScroll = true
        view.shouldScroll = LoomScreenSource.shouldScroll(view) { [weak self] in self?.externalScroll?($0) }
        view.onEmit = { [weak self] in self?.onEvent?($0, $1) }

        appearanceDisposable.set((appearance |> deliverOnMainQueue).start(next: { [weak self] appearance in
            if let self, let refresh = self.prepareAppearance(appearance) { self.applyPreparedAppearance(refresh) }
        }))
        liveReload = source.observeLiveReload(watched: resolved.watched, resolver: resolver) { [weak self] document, origin, id in
            self?.applyOverride(document, origin: origin, id: id)
        }
        view.startSources()
        if rendersInitially { view.updateNow() }
        view.handle("appear")
    }

    deinit {
        appearanceDisposable.dispose()
        if Thread.isMainThread { Self.releaseUnusedOverrideContext() }
        else { DispatchQueue.main.async { Self.releaseUnusedOverrideContext() } }
    }

    @discardableResult
    public func handle(_ name: String, _ arguments: [Value] = []) -> Bool { view.handle(name, arguments) }

    private static func identities(of appearance: Appearance) -> (theme: ObjectIdentifier, language: ObjectIdentifier) {
        (ObjectIdentifier(appearance.presentation), ObjectIdentifier(appearance.language))
    }

    public func performPresentationUpdate(appearance: Appearance, _ changes: (LoomTheme) -> Void) {
        let refresh = prepareAppearance(appearance)
        view.performPresentationUpdate {
            changes(refresh?.context.theme ?? view.theme)
            if let refresh { applyPreparedAppearance(refresh) }
        }
    }

    private func prepareAppearance(_ appearance: Appearance) -> (context: LoomUIContext, refreshesLanguage: Bool)? {
        let identities = Self.identities(of: appearance)
        if appliedAppearance == appearance, appliedThemeAndLanguage == identities { return nil }
        let languageChanged = appliedThemeAndLanguage.language != identities.language
        appliedAppearance = appearance
        appliedThemeAndLanguage = identities
        let base = LoomScreenSource.overriddenContext(presentationOverride, appearance: appearance) { languageChanged ? environment.refresh() : environment.refreshTheme() }
        let context = languageChanged
            ? source.viewContext(base, document: document, origin: origin, libraries: libraries, resolver: environment.resolver)
            : styled(base)
        return (context, languageChanged)
    }

    private func styled(_ context: LoomUIContext) -> LoomUIContext {
        LoomSkinHost.apply(context, id: source.id, document: document, origin: origin)
    }

    private func applyPresentationOverride() {
        view.update(theme: styled(LoomScreenSource.overriddenContext(presentationOverride, appearance: appliedAppearance) { environment.currentContext }))
    }

    private static weak var overridePresentation: TelegramPresentationTheme?
    private static weak var overrideLanguage: AnyObject?
    private(set) static var overrideCache: LoomUIContext?

    static func releaseUnusedOverrideContext() {
        guard overrideCache != nil else { return }
        if let presentation = overridePresentation,
           live.allObjects.contains(where: { $0.presentationOverride === presentation }) || LoomScreenController.live.allObjects.contains(where: { $0.presentationOverride === presentation }) { return }
        overridePresentation = nil
        overrideLanguage = nil
        overrideCache = nil
    }

    static func overrideContext(_ presentation: TelegramPresentationTheme, language: AnyObject) -> LoomUIContext? {
        if overridePresentation === presentation, overrideLanguage === language, let cached = overrideCache { return cached }
        guard let context = InputDataUIHooks.shared.loomEnvironment(presentation)?.context else { return nil }
        overridePresentation = presentation
        overrideLanguage = language
        overrideCache = context
        return context
    }

    private func applyPreparedAppearance(_ refresh: (context: LoomUIContext, refreshesLanguage: Bool)) {
        if refresh.refreshesLanguage { view.update(context: refresh.context) }
        else { view.update(theme: refresh.context) }
    }

    static func reloadDownloadedScreens(_ ids: Set<String>) {
        LoomScreenSource.reloadDownloaded(ids, in: live.allObjects, source: \.source, resolver: \.environment.resolver) { $0.applyOverride($1, origin: $2, id: $3) }
    }

    private func applyOverride(_ document: Document, origin: LoomScreenOrigin, id: String) {
        guard LoomScreenSource.acceptsOverride(origin, id: id) else { return }
        guard LoomScreenSource.takeLiveChange(document, currentDocument: self.document, origin: origin, currentOrigin: self.origin, skinGeneration: &skinGeneration) else { return }
        self.document = document
        self.origin = origin
        view.trust = trust
        #if DEBUG
        view.applyScreenDefaults(from: document, resetBackground: true)
        #endif
        view.reload(context: source.viewContext(environment.currentContext, document: document, origin: origin, libraries: libraries, resolver: environment.resolver), document: document, bindLazyRowResources: bindLazyRowResources)
    }
}

extension LoomScreenController {
    public static func account(of view: PlatformHost) -> AnyObject? {
        owner(of: view)?.account ?? LoomEmbeddedScreen.live.allObjects.first { $0.view === view }?.account
    }
}
