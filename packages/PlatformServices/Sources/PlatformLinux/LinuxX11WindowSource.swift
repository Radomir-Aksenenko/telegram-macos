import Foundation
import PlatformServices
#if os(Linux)
#if canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
#endif

public protocol LinuxX11Transport: AnyObject {
    func open() -> Bool
    func write(_ bytes: [UInt8]) -> Bool
    func read(_ count: Int) -> [UInt8]?
    func close()
}

public final class LinuxX11WindowSource: LinuxWindowSource, LinuxDisplaySource, LinuxWindowStacking {
    private enum Reply {
        case reply(head: [UInt8], extra: [UInt8])
        case error
        case failed
    }

    private struct Atoms {
        let pid: UInt32
        let frameExtents: UInt32
        let state: UInt32
        let stateHidden: UInt32
        let stateAbove: UInt32
        let windowType: UInt32
        let windowTypeUtility: UInt32
        let windowTypeDock: UInt32
        let netName: UInt32
        let utf8String: UInt32
        let clientListStacking: UInt32
        let workArea: UInt32
        static let resourceManager: UInt32 = 23
        static let wmName: UInt32 = 39
        static let wmClass: UInt32 = 67
        static let wmTransientFor: UInt32 = 68
    }

    private let lock = NSLock()
    private let transport: LinuxX11Transport
    private let authCookie: (name: [UInt8], data: [UInt8])?
    private let displayNumberValue: Int?
    private var connected = false
    private var rootWindow: UInt32 = 0
    private var screenWidth: UInt16 = 0
    private var screenHeight: UInt16 = 0
    private var randrOpcode: UInt8 = 0
    private var nextSequence: UInt16 = 1
    private var atoms: Atoms?

    public init(transport: LinuxX11Transport, authCookie: (name: [UInt8], data: [UInt8])? = nil, displayNumber: Int? = nil) {
        self.transport = transport
        self.authCookie = authCookie
        self.displayNumberValue = displayNumber
    }

    deinit {
        if connected {
            transport.close()
        }
    }

    public static func system(environment: [String: String] = ProcessInfo.processInfo.environment) -> LinuxX11WindowSource? {
        #if os(Linux)
        guard let rawDisplay = environment["DISPLAY"], let display = displayNumber(from: rawDisplay) else {
            return nil
        }
        let authorityPath = environment["XAUTHORITY"].flatMap { $0.isEmpty ? nil : $0 }
            ?? environment["HOME"].flatMap { $0.isEmpty ? nil : $0 + "/.Xauthority" }
        let cookie = authorityPath.flatMap { path -> (name: [UInt8], data: [UInt8])? in
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
            return parseAuthorityCookie(data: data, display: String(display), localHost: ProcessInfo.processInfo.hostName)
        }
        return LinuxX11WindowSource(transport: LinuxX11UnixTransport(display: display), authCookie: cookie, displayNumber: display)
        #else
        return nil
        #endif
    }

    public static func displayNumber(from display: String?) -> Int? {
        guard let display = display, !display.isEmpty else { return nil }
        let remainder: Substring
        if display.hasPrefix(":") {
            remainder = display.dropFirst()
        } else if display.hasPrefix("unix/:") {
            remainder = display.dropFirst(6)
        } else if display.hasPrefix("unix:") {
            remainder = display.dropFirst(5)
        } else if display.hasPrefix("localhost:") {
            remainder = display.dropFirst(10)
        } else {
            return nil
        }
        guard !remainder.isEmpty else { return nil }
        let parts = remainder.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let numberPart = parts.first, !numberPart.isEmpty, numberPart.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        if parts.count == 2 {
            let screenPart = parts[1]
            guard !screenPart.isEmpty, screenPart.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        }
        return Int(numberPart)
    }

    public static func parseAuthorityCookie(data: Data, display: String, localHost: String? = nil) -> (name: [UInt8], data: [UInt8])? {
        let bytes = [UInt8](data)
        let targetNumber = [UInt8](display.utf8)
        let targetName = [UInt8]("MIT-MAGIC-COOKIE-1".utf8)
        let targetHost = localHost.map { [UInt8]($0.utf8) }
        var index = 0
        while index + 2 <= bytes.count {
            let family = u16be(bytes, index)
            index += 2
            guard let address = readCounted(bytes, &index),
                  let number = readCounted(bytes, &index),
                  let name = readCounted(bytes, &index),
                  let cookie = readCounted(bytes, &index) else {
                return nil
            }
            guard name == targetName else { continue }
            guard number.isEmpty || number == targetNumber else { continue }
            if family == 0xffff {
                return (name, cookie)
            }
            if family == 0x0100 {
                if let targetHost = targetHost, !address.isEmpty, address != targetHost {
                    continue
                }
                return (name, cookie)
            }
        }
        return nil
    }

    public static func scaleFromResources(_ text: String?) -> Double {
        guard let text = text else { return 1 }
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            guard trimmed.hasPrefix("Xft.dpi:") else { continue }
            let raw = trimmed.dropFirst("Xft.dpi:".count).trimmingCharacters(in: .whitespaces)
            guard let dpi = Double(raw), dpi.isFinite, dpi > 0 else { continue }
            let scale = dpi / 96.0
            if scale >= 0.5 && scale <= 4.0 {
                return scale
            }
        }
        return 1
    }

    public func currentMonitors() -> [LinuxMonitor] {
        lock.withLock { () -> [LinuxMonitor] in
            guard ensureConnected(), let atoms = self.atoms else { return [] }
            guard let workAreaValues = readCardinalList(window: rootWindow, atom: atoms.workArea) else { return [] }
            let workArea: LinuxRect? = workAreaValues.count >= 4
                ? LinuxRect(x: Double(workAreaValues[0]), y: Double(workAreaValues[1]), width: Double(workAreaValues[2]), height: Double(workAreaValues[3]))
                : nil
            guard let resources = readString(window: rootWindow, atom: Atoms.resourceManager, utf8Atom: atoms.utf8String) else { return [] }
            let scale = Self.scaleFromResources(resources)
            if randrOpcode != 0, let monitors = readRandrMonitors(workArea: workArea, scale: scale), !monitors.isEmpty {
                return monitors
            }
            guard connected, screenWidth > 0, screenHeight > 0 else { return [] }
            return [LinuxMonitor(
                name: "X11-0",
                geometry: LinuxRect(x: 0, y: 0, width: Double(screenWidth), height: Double(screenHeight)),
                workArea: workArea,
                scale: scale,
                refreshRate: 60,
                isPrimary: true
            )]
        }
    }

    public func observeDisplayChanges(_ handler: @escaping () -> Void) -> PlatformObservation {
        #if os(Linux)
        guard let display = displayNumberValue else {
            return PlatformBlockObservation {}
        }
        return LinuxX11DisplayObserver.start(display: display, authCookie: authCookie, handler: handler) ?? PlatformBlockObservation {}
        #else
        return PlatformBlockObservation {}
        #endif
    }

    public func windowNumber(at screenPoint: CGPoint, below number: Int, in layout: LinuxDisplayLayout) -> Int {
        lock.withLock { () -> Int in
            guard ensureConnected(), let atoms = self.atoms else { return 0 }
            let target: UInt32? = number > 0 && number <= Int(UInt32.max) ? UInt32(number) : nil
            if number > 0 && target == nil { return 0 }
            guard let candidates = stackingCandidates(below: target, stackingAtom: atoms.clientListStacking) else { return 0 }
            for id in candidates {
                guard let attributes = getWindowAttributes(id) else {
                    if !connected { return 0 }
                    continue
                }
                guard attributes.isViewable else { continue }
                guard let geometry = getGeometry(id) else {
                    if !connected { return 0 }
                    continue
                }
                guard let origin = translateOrigin(of: id, to: rootWindow) else {
                    if !connected { return 0 }
                    continue
                }
                guard let state = readCardinalList(window: id, atom: atoms.state) else { return 0 }
                if atoms.stateHidden != 0 && state.contains(atoms.stateHidden) { continue }
                guard let extents = readCardinalList(window: id, atom: atoms.frameExtents) else { return 0 }
                let left = extents.count == 4 ? Double(extents[0]) : 0
                let right = extents.count == 4 ? Double(extents[1]) : 0
                let top = extents.count == 4 ? Double(extents[2]) : 0
                let bottom = extents.count == 4 ? Double(extents[3]) : 0
                let bounds = LinuxRect(
                    x: Double(origin.x) - left,
                    y: Double(origin.y) - top,
                    width: Double(geometry.width) + left + right,
                    height: Double(geometry.height) + top + bottom
                )
                guard !bounds.isEmpty, let frame = layout.frame(of: bounds) else { continue }
                let logical = PlatformWindowBounds(left: Double(frame.minX), top: Double(frame.minY), right: Double(frame.maxX), bottom: Double(frame.maxY))
                if logical.contains(x: Double(screenPoint.x), y: Double(screenPoint.y)) {
                    return Int(id)
                }
            }
            return 0
        }
    }

    public func window(_ handle: UInt) -> LinuxWindowDetails? {
        guard handle > 0, handle <= UInt(UInt32.max) else { return nil }
        let id = UInt32(handle)
        return lock.withLock { () -> LinuxWindowDetails? in
            guard ensureConnected(), let atoms = self.atoms else { return nil }
            guard let attributes = getWindowAttributes(id) else { return nil }
            guard let geometry = getGeometry(id) else { return nil }
            guard let origin = translateOrigin(of: id, to: rootWindow) else { return nil }
            guard let pidValue = readCardinal(window: id, atom: atoms.pid) else { return nil }
            let pid = pidValue.flatMap { $0 <= UInt32(Int32.max) ? Int32($0) : nil } ?? 0
            guard let extents = readCardinalList(window: id, atom: atoms.frameExtents) else { return nil }
            guard let state = readCardinalList(window: id, atom: atoms.state) else { return nil }
            guard let windowTypes = readCardinalList(window: id, atom: atoms.windowType) else { return nil }
            guard let transientFor = readCardinal(window: id, atom: Atoms.wmTransientFor) else { return nil }
            guard let netTitle = readString(window: id, atom: atoms.netName, utf8Atom: atoms.utf8String) else { return nil }
            let title: String?
            if let value = netTitle, !value.isEmpty {
                title = value
            } else {
                guard let legacyTitle = readString(window: id, atom: Atoms.wmName, utf8Atom: atoms.utf8String) else { return nil }
                title = legacyTitle
            }
            guard let appName = readClass(window: id) else { return nil }

            let left = extents.count == 4 ? Double(extents[0]) : 0
            let right = extents.count == 4 ? Double(extents[1]) : 0
            let top = extents.count == 4 ? Double(extents[2]) : 0
            let bottom = extents.count == 4 ? Double(extents[3]) : 0
            let bounds = LinuxRect(
                x: Double(origin.x) - left,
                y: Double(origin.y) - top,
                width: Double(geometry.width) + left + right,
                height: Double(geometry.height) + top + bottom
            )
            let isHidden = atoms.stateHidden != 0 && state.contains(atoms.stateHidden)
            let isAbove = atoms.stateAbove != 0 && state.contains(atoms.stateAbove)
            let isUtility = (atoms.windowTypeUtility != 0 && windowTypes.contains(atoms.windowTypeUtility))
                || (atoms.windowTypeDock != 0 && windowTypes.contains(atoms.windowTypeDock))
            let isTopLevel = !attributes.overrideRedirect && (transientFor == nil || transientFor == 0)
            let record = LinuxWindowRecord(
                handle: handle,
                processIdentifier: pid,
                applicationName: appName,
                isVisible: attributes.isViewable,
                isMinimized: false,
                isHidden: isHidden,
                isTopLevel: isTopLevel,
                isUtility: isUtility
            )
            return LinuxWindowDetails(window: record, title: title, frameBounds: bounds, isAbove: isAbove)
        }
    }

    private func stackingCandidates(below target: UInt32?, stackingAtom: UInt32) -> [UInt32]? {
        if stackingAtom != 0 {
            guard let list = readCardinalList(window: rootWindow, atom: stackingAtom) else { return nil }
            if !list.isEmpty {
                let topDown = Array(list.reversed())
                if let target = target {
                    if let index = topDown.firstIndex(of: target) {
                        return Array(topDown[(index + 1)...])
                    }
                } else {
                    return topDown
                }
            }
        }
        guard let children = queryTree(rootWindow) else { return nil }
        let resolved = Array(children.reversed()).map { unwrapClientWindow($0) }
        guard let target = target else { return resolved }
        guard let index = resolved.firstIndex(of: target) else { return [] }
        return Array(resolved[(index + 1)...])
    }

    private func readRandrMonitors(workArea: LinuxRect?, scale: Double) -> [LinuxMonitor]? {
        switch sendRequest(opcode: randrOpcode, dataByte: 0, payload: u32le(1) + u32le(5)) {
        case .reply:
            break
        case .error:
            return []
        case .failed:
            return nil
        }
        guard case let .reply(resHead, resExtra) = sendRequest(opcode: randrOpcode, dataByte: 25, payload: u32le(rootWindow)) else {
            return connected ? [] : nil
        }
        let configTimestamp = u32le(resHead, 12)
        let ncrtc = Int(u16le(resHead, 16))
        let nout = Int(u16le(resHead, 18))
        let nmode = Int(u16le(resHead, 20))
        let modesStart = (ncrtc + nout) * 4
        guard modesStart + nmode * 32 <= resExtra.count else { return [] }
        var outputs: [UInt32] = []
        outputs.reserveCapacity(nout)
        for index in 0..<nout {
            outputs.append(u32le(resExtra, (ncrtc + index) * 4))
        }
        var modes: [UInt32: Double] = [:]
        for index in 0..<nmode {
            let base = modesStart + index * 32
            let id = u32le(resExtra, base)
            let dotClock = Double(u32le(resExtra, base + 8))
            let htotal = Double(u16le(resExtra, base + 16))
            let vtotal = Double(u16le(resExtra, base + 24))
            let flags = u32le(resExtra, base + 28)
            let divisor = htotal * vtotal
            if dotClock > 0 && divisor > 0 {
                modes[id] = (dotClock / divisor) * ((flags & 0x10) != 0 ? 2 : 1)
            }
        }
        var primaryOutput: UInt32 = 0
        switch sendRequest(opcode: randrOpcode, dataByte: 31, payload: u32le(rootWindow)) {
        case .reply(let head, _):
            primaryOutput = u32le(head, 8)
        case .error:
            break
        case .failed:
            return nil
        }
        var monitors: [LinuxMonitor] = []
        for output in outputs {
            switch sendRequest(opcode: randrOpcode, dataByte: 9, payload: u32le(output) + u32le(configTimestamp)) {
            case .reply(let outHead, let outExtra):
                guard outHead[1] == 0, outHead[24] == 0, outExtra.count >= 4 else { continue }
                let crtc = u32le(outHead, 12)
                guard crtc != 0 else { continue }
                let ncr = Int(u16le(outHead, 26))
                let nmo = Int(u16le(outHead, 28))
                let ncl = Int(u16le(outExtra, 0))
                let nameLen = Int(u16le(outExtra, 2))
                let nameStart = 4 + (ncr + nmo + ncl) * 4
                let name: String
                if nameLen > 0 && nameStart + nameLen <= outExtra.count {
                    name = String(decoding: outExtra[nameStart..<(nameStart + nameLen)], as: UTF8.self)
                } else {
                    name = "X11-\(output)"
                }
                switch sendRequest(opcode: randrOpcode, dataByte: 20, payload: u32le(crtc) + u32le(configTimestamp)) {
                case .reply(let crtcHead, _):
                    guard crtcHead[1] == 0 else { continue }
                    let x = Double(i16le(crtcHead, 12))
                    let y = Double(i16le(crtcHead, 14))
                    let width = Double(u16le(crtcHead, 16))
                    let height = Double(u16le(crtcHead, 18))
                    let mode = u32le(crtcHead, 20)
                    guard width > 0 && height > 0 else { continue }
                    let refreshRate = modes[mode] ?? 60
                    monitors.append(LinuxMonitor(
                        name: name,
                        geometry: LinuxRect(x: x, y: y, width: width, height: height),
                        workArea: workArea,
                        scale: scale,
                        refreshRate: refreshRate,
                        isPrimary: output == primaryOutput
                    ))
                case .error:
                    continue
                case .failed:
                    return nil
                }
            case .error:
                continue
            case .failed:
                return nil
            }
        }
        return monitors
    }

    private func ensureConnected() -> Bool {
        if connected { return true }
        guard transport.open() else { return false }
        let name = authCookie?.name ?? []
        let cookie = authCookie?.data ?? []
        var setup: [UInt8] = [0x6c, 0, 11, 0, 0, 0]
        setup += u16le(UInt16(truncatingIfNeeded: name.count))
        setup += u16le(UInt16(truncatingIfNeeded: cookie.count))
        setup += [0, 0]
        setup += padded4(name)
        setup += padded4(cookie)
        guard transport.write(setup), let head = transport.read(8), head[0] == 1 else {
            transport.close()
            return false
        }
        let additionalWords = Int(u16le(head, 6))
        guard additionalWords <= 16384, let body = readExact(additionalWords * 4), body.count >= 24 else {
            transport.close()
            return false
        }
        let vendorLength = Int(u16le(body, 16))
        let formatCount = Int(body[21])
        let screenOffset = 32 + ((vendorLength + 3) & ~3) + formatCount * 8
        guard screenOffset + 24 <= body.count else {
            transport.close()
            return false
        }
        rootWindow = u32le(body, screenOffset)
        screenWidth = u16le(body, screenOffset + 20)
        screenHeight = u16le(body, screenOffset + 22)
        nextSequence = 1
        connected = true

        guard let pid = internAtom("_NET_WM_PID"),
              let frameExtents = internAtom("_NET_FRAME_EXTENTS"),
              let state = internAtom("_NET_WM_STATE"),
              let stateHidden = internAtom("_NET_WM_STATE_HIDDEN"),
              let stateAbove = internAtom("_NET_WM_STATE_ABOVE"),
              let windowType = internAtom("_NET_WM_WINDOW_TYPE"),
              let windowTypeUtility = internAtom("_NET_WM_WINDOW_TYPE_UTILITY"),
              let windowTypeDock = internAtom("_NET_WM_WINDOW_TYPE_DOCK"),
              let netName = internAtom("_NET_WM_NAME"),
              let utf8String = internAtom("UTF8_STRING"),
              let clientListStacking = internAtom("_NET_CLIENT_LIST_STACKING"),
              let workArea = internAtom("_NET_WORKAREA") else {
            disconnect()
            return false
        }
        guard let randr = queryExtension("RANDR") else {
            disconnect()
            return false
        }
        randrOpcode = randr
        atoms = Atoms(
            pid: pid,
            frameExtents: frameExtents,
            state: state,
            stateHidden: stateHidden,
            stateAbove: stateAbove,
            windowType: windowType,
            windowTypeUtility: windowTypeUtility,
            windowTypeDock: windowTypeDock,
            netName: netName,
            utf8String: utf8String,
            clientListStacking: clientListStacking,
            workArea: workArea
        )
        return true
    }

    private func disconnect() {
        if connected {
            transport.close()
            connected = false
        }
        rootWindow = 0
        screenWidth = 0
        screenHeight = 0
        randrOpcode = 0
        atoms = nil
        nextSequence = 1
    }

    private func readExact(_ count: Int) -> [UInt8]? {
        count == 0 ? [] : transport.read(count)
    }

    private func sendRequest(opcode: UInt8, dataByte: UInt8 = 0, payload: [UInt8]) -> Reply {
        let padded = padded4(payload)
        let totalWords = 1 + padded.count / 4
        guard totalWords <= 65535 else { return .failed }
        var packet: [UInt8] = [opcode, dataByte]
        packet += u16le(UInt16(totalWords))
        packet += padded
        let seq = nextSequence
        nextSequence = seq &+ 1
        guard transport.write(packet) else {
            disconnect()
            return .failed
        }
        for _ in 0..<64 {
            guard let head = transport.read(32) else {
                disconnect()
                return .failed
            }
            let type = head[0]
            if type == 0 {
                if u16le(head, 2) == seq {
                    return .error
                }
                continue
            }
            if type == 1 {
                let extraWords = Int(u32le(head, 4))
                guard extraWords <= 16384, let extra = readExact(extraWords * 4) else {
                    disconnect()
                    return .failed
                }
                if u16le(head, 2) == seq {
                    return .reply(head: head, extra: extra)
                }
                continue
            }
        }
        disconnect()
        return .failed
    }

    private func queryExtension(_ name: String) -> UInt8? {
        let nameBytes = [UInt8](name.utf8)
        var payload = u16le(UInt16(nameBytes.count))
        payload += [0, 0]
        payload += nameBytes
        switch sendRequest(opcode: 98, payload: payload) {
        case .reply(let head, _):
            return head[8] != 0 ? head[9] : 0
        case .error:
            return 0
        case .failed:
            return nil
        }
    }

    private func unwrapClientWindow(_ candidate: UInt32) -> UInt32 {
        guard let atoms = self.atoms else { return candidate }
        if case let .some(pid) = readCardinal(window: candidate, atom: atoms.pid), pid != nil {
            return candidate
        }
        if case let .some(cls) = readClass(window: candidate), cls != nil {
            return candidate
        }
        var current = candidate
        for _ in 0..<2 {
            guard let children = queryTree(current), !children.isEmpty else { return candidate }
            for child in children.reversed() {
                if case let .some(pid) = readCardinal(window: child, atom: atoms.pid), pid != nil {
                    return child
                }
                if case let .some(cls) = readClass(window: child), cls != nil {
                    return child
                }
            }
            guard children.count == 1 else { return candidate }
            current = children[0]
        }
        return candidate
    }

    private func queryTree(_ window: UInt32) -> [UInt32]? {
        switch sendRequest(opcode: 15, payload: u32le(window)) {
        case .reply(let head, let extra):
            let count = Int(u16le(head, 16))
            guard count * 4 <= extra.count else { return [] }
            return (0..<count).map { u32le(extra, $0 * 4) }
        case .error:
            return []
        case .failed:
            return nil
        }
    }

    private func internAtom(_ name: String) -> UInt32? {
        let nameBytes = [UInt8](name.utf8)
        var payload = u16le(UInt16(nameBytes.count))
        payload += [0, 0]
        payload += nameBytes
        switch sendRequest(opcode: 16, dataByte: 1, payload: payload) {
        case .reply(let head, _):
            return u32le(head, 8)
        case .error:
            return 0
        case .failed:
            return nil
        }
    }

    private func getWindowAttributes(_ window: UInt32) -> (isViewable: Bool, overrideRedirect: Bool)? {
        switch sendRequest(opcode: 3, payload: u32le(window)) {
        case .reply(let head, _):
            return (head[26] == 2, head[27] != 0)
        case .error, .failed:
            return nil
        }
    }

    private func getGeometry(_ window: UInt32) -> (width: UInt16, height: UInt16)? {
        switch sendRequest(opcode: 14, payload: u32le(window)) {
        case .reply(let head, _):
            return (u16le(head, 16), u16le(head, 18))
        case .error, .failed:
            return nil
        }
    }

    private func translateOrigin(of window: UInt32, to root: UInt32) -> (x: Int16, y: Int16)? {
        let payload = u32le(window) + u32le(root) + [0, 0, 0, 0]
        switch sendRequest(opcode: 40, payload: payload) {
        case .reply(let head, _):
            guard head[1] != 0 else { return nil }
            return (i16le(head, 12), i16le(head, 14))
        case .error, .failed:
            return nil
        }
    }

    private func getProperty(window: UInt32, atom: UInt32) -> (format: UInt8, type: UInt32, data: [UInt8])?? {
        guard atom != 0 else { return .some(nil) }
        let payload = u32le(window) + u32le(atom) + u32le(0) + u32le(0) + u32le(1024)
        switch sendRequest(opcode: 20, dataByte: 0, payload: payload) {
        case .reply(let head, let extra):
            let format = head[1]
            let type = u32le(head, 8)
            let count = Int(u32le(head, 16))
            let unitSize = Int(format) / 8
            guard format > 0, unitSize > 0, type != 0 else { return .some(nil) }
            let byteCount = count * unitSize
            guard byteCount >= 0, byteCount <= extra.count else { return .some(nil) }
            return .some((format, type, Array(extra[0..<byteCount])))
        case .error:
            return .some(nil)
        case .failed:
            return nil
        }
    }

    private func readCardinal(window: UInt32, atom: UInt32) -> UInt32?? {
        guard let result = getProperty(window: window, atom: atom) else { return nil }
        guard let property = result, property.format == 32, property.data.count >= 4 else { return .some(nil) }
        return .some(u32le(property.data, 0))
    }

    private func readCardinalList(window: UInt32, atom: UInt32) -> [UInt32]? {
        guard let result = getProperty(window: window, atom: atom) else { return nil }
        guard let property = result, property.format == 32 else { return [] }
        return stride(from: 0, to: property.data.count - (property.data.count % 4), by: 4).map { u32le(property.data, $0) }
    }

    private func readString(window: UInt32, atom: UInt32, utf8Atom: UInt32) -> String?? {
        guard let result = getProperty(window: window, atom: atom) else { return nil }
        guard let property = result, property.format == 8 else { return .some(nil) }
        var bytes = property.data
        while bytes.last == 0 { bytes.removeLast() }
        guard !bytes.isEmpty else { return .some(nil) }
        if utf8Atom != 0 && property.type == utf8Atom {
            return .some(String(decoding: bytes, as: UTF8.self))
        }
        return .some(String(bytes.map { Character(UnicodeScalar($0)) }))
    }

    private func readClass(window: UInt32) -> String?? {
        guard let result = getProperty(window: window, atom: Atoms.wmClass) else { return nil }
        guard let property = result, property.format == 8, !property.data.isEmpty else { return .some(nil) }
        let parts = property.data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        if parts.count >= 2 && !parts[1].isEmpty { return .some(parts[1]) }
        return .some(parts.first.flatMap { $0.isEmpty ? nil : $0 })
    }
}

private func readCounted(_ bytes: [UInt8], _ index: inout Int) -> [UInt8]? {
    guard index + 2 <= bytes.count else { return nil }
    let count = Int(u16be(bytes, index))
    index += 2
    guard index + count <= bytes.count else { return nil }
    let slice = Array(bytes[index..<(index + count)])
    index += count
    return slice
}

private func padded4(_ bytes: [UInt8]) -> [UInt8] {
    let remainder = bytes.count & 3
    return remainder == 0 ? bytes : bytes + [UInt8](repeating: 0, count: 4 - remainder)
}

private func u16be(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
}

private func u16le(_ value: UInt16) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
}

private func u16le(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
}

private func i16le(_ bytes: [UInt8], _ offset: Int) -> Int16 {
    Int16(bitPattern: u16le(bytes, offset))
}

private func u32le(_ value: UInt32) -> [UInt8] {
    [
        UInt8(truncatingIfNeeded: value),
        UInt8(truncatingIfNeeded: value >> 8),
        UInt8(truncatingIfNeeded: value >> 16),
        UInt8(truncatingIfNeeded: value >> 24),
    ]
}

private func u32le(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset])
        | (UInt32(bytes[offset + 1]) << 8)
        | (UInt32(bytes[offset + 2]) << 16)
        | (UInt32(bytes[offset + 3]) << 24)
}

#if os(Linux)
#if canImport(Musl)
private let x11StreamSocket = SOCK_STREAM | SOCK_CLOEXEC
#else
private let x11StreamSocket = Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue)
#endif

private final class LinuxX11UnixTransport: LinuxX11Transport {
    private let socketPath: String
    private var descriptor: LinuxDescriptor?

    init(display: Int) {
        socketPath = "/tmp/.X11-unix/X\(display)"
    }

    var fileDescriptor: Int32? {
        descriptor?.number
    }

    func open() -> Bool {
        close()
        let pathBytes = [UInt8](socketPath.utf8)
        guard pathBytes.count < 108 else { return false }
        let fd = Foundation.socket(AF_UNIX, x11StreamSocket, 0)
        guard fd >= 0 else { return false }
        let handle = LinuxDescriptor(fd)
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        _ = setsockopt(handle.number, SOL_SOCKET, SO_RCVTIMEO, &timeout, size)
        _ = setsockopt(handle.number, SOL_SOCKET, SO_SNDTIMEO, &timeout, size)
        let address = unixAddress(pathBytes)
        guard connect(handle.number, address, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 else {
            return false
        }
        descriptor = handle
        return true
    }

    func write(_ bytes: [UInt8]) -> Bool {
        guard let descriptor = descriptor else { return false }
        var sent = 0
        while sent < bytes.count {
            let chunk = sent == 0 ? bytes : Array(bytes[sent...])
            let count = send(descriptor.number, chunk, chunk.count, Int32(MSG_NOSIGNAL))
            if count > 0 {
                sent += count
            } else if count < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }

    func read(_ count: Int) -> [UInt8]? {
        guard let descriptor = descriptor else { return nil }
        guard count > 0 else { return [] }
        var result: [UInt8] = []
        result.reserveCapacity(count)
        while result.count < count {
            var buffer = [UInt8](repeating: 0, count: count - result.count)
            let received = recvInto(&buffer, from: descriptor.number)
            if received > 0 {
                result.append(contentsOf: buffer[0..<received])
            } else if received < 0 && errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return result
    }

    func close() {
        if let descriptor = descriptor {
            _ = shutdown(descriptor.number, Int32(SHUT_RDWR))
        }
        descriptor = nil
    }

    private func recvInto(_ bytes: inout [UInt8], from fd: Int32) -> Int {
        recv(fd, &bytes, bytes.count, 0)
    }

    private func unixAddress(_ pathBytes: [UInt8]) -> [sockaddr] {
        let bytes = pathBytes + [UInt8](repeating: 0, count: 110 - pathBytes.count)
        let first = part(sa_family_t(AF_UNIX), bytes[..<14])
        return [first] + stride(from: 14, to: 110, by: 16).map {
            part(sa_family_t(littleEndian: sa_family_t(bytes[$0]) | sa_family_t(bytes[$0 + 1]) << 8), bytes[($0 + 2)..<($0 + 16)])
        }
    }

    private func part(_ family: sa_family_t, _ bytes: ArraySlice<UInt8>) -> sockaddr {
        let c = bytes.map { CChar(truncatingIfNeeded: $0) }
        return sockaddr(sa_family: family, sa_data: (c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12], c[13]))
    }
}

private enum LinuxX11DisplayObserver {
    static func start(display: Int, authCookie: (name: [UInt8], data: [UInt8])?, handler: @escaping () -> Void) -> PlatformObservation? {
        let transport = LinuxX11UnixTransport(display: display)
        guard transport.open(), let fd = transport.fileDescriptor else { return nil }
        let name = authCookie?.name ?? []
        let cookie = authCookie?.data ?? []
        var setup: [UInt8] = [0x6c, 0, 11, 0, 0, 0]
        setup += u16le(UInt16(truncatingIfNeeded: name.count))
        setup += u16le(UInt16(truncatingIfNeeded: cookie.count))
        setup += [0, 0]
        setup += padded4(name)
        setup += padded4(cookie)
        guard transport.write(setup), let head = transport.read(8), head[0] == 1 else {
            transport.close()
            return nil
        }
        let additionalWords = Int(u16le(head, 6))
        guard additionalWords <= 16384, let body = transport.read(additionalWords * 4), body.count >= 24 else {
            transport.close()
            return nil
        }
        let vendorLength = Int(u16le(body, 16))
        let formatCount = Int(body[21])
        let screenOffset = 32 + ((vendorLength + 3) & ~3) + formatCount * 8
        guard screenOffset + 4 <= body.count else {
            transport.close()
            return nil
        }
        let root = u32le(body, screenOffset)
        let extName = [UInt8]("RANDR".utf8)
        let extPayload = padded4(u16le(UInt16(extName.count)) + [0, 0] + extName)
        var extReq: [UInt8] = [98, 0]
        extReq += u16le(UInt16(1 + extPayload.count / 4))
        extReq += extPayload
        guard transport.write(extReq), let extReply = transport.read(32), extReply[0] == 1, extReply[8] != 0 else {
            transport.close()
            return nil
        }
        let randrOp = extReply[9]
        let selectPayload = u32le(root) + u16le(7) + [0, 0]
        var selectReq: [UInt8] = [randrOp, 4]
        selectReq += u16le(UInt16(1 + selectPayload.count / 4))
        selectReq += selectPayload
        guard transport.write(selectReq) else {
            transport.close()
            return nil
        }
        let queue = DispatchQueue(label: "LinuxX11DisplayObserver")
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = drain(&buffer, from: fd)
            if count > 0 {
                handler()
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                source.cancel()
            }
        }
        source.setCancelHandler {
            transport.close()
        }
        source.resume()
        return PlatformBlockObservation {
            source.cancel()
        }
    }

    private static func drain(_ bytes: inout [UInt8], from fd: Int32) -> Int {
        recv(fd, &bytes, bytes.count, Int32(MSG_DONTWAIT))
    }
}
#endif
