import Foundation
import PlatformLinux
import PlatformServices
import XCTest
#if os(Linux)
#if canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
#endif

final class LinuxX11WindowSourceTests: XCTestCase {
    private final class FakeX11Server: LinuxX11Transport {
        struct WindowState {
            var mapState: UInt8 = 2
            var overrideRedirect: UInt8 = 0
            var x: Int16 = 100
            var y: Int16 = 50
            var width: UInt16 = 800
            var height: UInt16 = 600
            var sameScreen: UInt8 = 1
            var properties: [UInt32: (format: UInt8, type: UInt32, data: [UInt8])] = [:]
        }

        struct OutputState {
            let id: UInt32
            let crtc: UInt32
            let name: String
            let connected: UInt8
            let x: Int16
            let y: Int16
            let width: UInt16
            let height: UInt16
            let mode: UInt32
        }

        let root: UInt32 = 0x100
        var screenWidth: UInt16 = 1920
        var screenHeight: UInt16 = 1080
        var randrPresent: UInt8 = 1
        let randrOpcode: UInt8 = 140
        var primaryOutput: UInt32 = 0x20
        var outputs: [OutputState] = []
        var modes: [(id: UInt32, dotClock: UInt32, htotal: UInt16, vtotal: UInt16, flags: UInt32)] = []
        var rootProperties: [UInt32: (format: UInt8, type: UInt32, data: [UInt8])] = [:]
        var treeChildren: [UInt32] = []
        let atoms: [String: UInt32] = [
            "_NET_WM_PID": 300,
            "_NET_FRAME_EXTENTS": 301,
            "_NET_WM_STATE": 302,
            "_NET_WM_STATE_HIDDEN": 303,
            "_NET_WM_STATE_ABOVE": 304,
            "_NET_WM_WINDOW_TYPE": 305,
            "_NET_WM_WINDOW_TYPE_UTILITY": 306,
            "_NET_WM_WINDOW_TYPE_DOCK": 307,
            "_NET_WM_NAME": 308,
            "UTF8_STRING": 309,
            "_NET_CLIENT_LIST_STACKING": 310,
            "_NET_WORKAREA": 311,
        ]
        var windows: [UInt32: WindowState] = [:]
        var injectEventsBeforeReply = 0
        var errorWindows: Set<UInt32> = []
        var failAfterOpen = false
        var openCount = 0
        var closeCount = 0
        var lastSetupAuth: (name: String, cookie: [UInt8])?
        private var handshakeDone = false
        private var sequence: UInt16 = 0
        private var output: [UInt8] = []
        private var readOffset = 0

        func open() -> Bool {
            openCount += 1
            handshakeDone = false
            sequence = 0
            output = []
            readOffset = 0
            return true
        }

        func close() {
            closeCount += 1
        }

        func write(_ bytes: [UInt8]) -> Bool {
            if !handshakeDone {
                handshakeDone = true
                guard bytes.count >= 12, bytes[0] == 0x6c else { return false }
                let nameLen = Int(Self.u16le(bytes, 6))
                let dataLen = Int(Self.u16le(bytes, 8))
                let nameStart = 12
                let namePad = (nameLen + 3) & ~3
                let dataStart = nameStart + namePad
                let name = String(decoding: bytes[nameStart..<(nameStart + nameLen)], as: UTF8.self)
                let cookie = Array(bytes[dataStart..<(dataStart + dataLen)])
                lastSetupAuth = (name, cookie)
                var body = [UInt8](repeating: 0, count: 32)
                body += Self.u32le(root)
                body += [UInt8](repeating: 0, count: 16)
                body += [UInt8(truncatingIfNeeded: screenWidth), UInt8(truncatingIfNeeded: screenWidth >> 8)]
                body += [UInt8(truncatingIfNeeded: screenHeight), UInt8(truncatingIfNeeded: screenHeight >> 8)]
                body += [UInt8](repeating: 0, count: 16)
                var head = [UInt8](repeating: 0, count: 8)
                head[0] = 1
                let words = UInt16(body.count / 4)
                head[6] = UInt8(truncatingIfNeeded: words)
                head[7] = UInt8(truncatingIfNeeded: words >> 8)
                enqueue(head + body)
                return true
            }
            if failAfterOpen {
                return false
            }
            guard bytes.count >= 4 else { return false }
            sequence = sequence &+ 1
            let opcode = bytes[0]
            if injectEventsBeforeReply > 0 {
                for _ in 0..<injectEventsBeforeReply {
                    var event = [UInt8](repeating: 0, count: 32)
                    event[0] = 12
                    enqueue(event)
                }
                injectEventsBeforeReply = 0
            }
            switch opcode {
            case 98:
                var reply = Self.replyHead(sequence: sequence, extraWords: 0)
                let nameLen = Int(Self.u16le(bytes, 4))
                let extName = String(decoding: bytes[8..<(8 + nameLen)], as: UTF8.self)
                if extName == "RANDR" && randrPresent != 0 {
                    reply[8] = 1
                    reply[9] = randrOpcode
                }
                enqueue(reply)
            case randrOpcode:
                handleRandr(minor: bytes[1], bytes: bytes)
            case 15:
                let extra = treeChildren.flatMap { Self.u32le($0) }
                var reply = Self.replyHead(sequence: sequence, extraWords: UInt32(extra.count / 4))
                Self.writeU32le(&reply, 8, root)
                Self.writeU16le(&reply, 16, UInt16(treeChildren.count))
                enqueue(reply + extra)
            case 16:
                let nameLen = Int(Self.u16le(bytes, 4))
                let name = String(decoding: bytes[8..<(8 + nameLen)], as: UTF8.self)
                var reply = Self.replyHead(sequence: sequence, extraWords: 0)
                Self.writeU32le(&reply, 8, atoms[name] ?? 0)
                enqueue(reply)
            case 3:
                let win = Self.u32le(bytes, 4)
                guard !errorWindows.contains(win), let state = windows[win] else {
                    enqueue(Self.errorPacket(sequence: sequence, code: 3))
                    return true
                }
                var reply = Self.replyHead(sequence: sequence, extraWords: 3)
                reply[26] = state.mapState
                reply[27] = state.overrideRedirect
                enqueue(reply + [UInt8](repeating: 0, count: 12))
            case 14:
                let win = Self.u32le(bytes, 4)
                guard !errorWindows.contains(win), let state = windows[win] else {
                    enqueue(Self.errorPacket(sequence: sequence, code: 3))
                    return true
                }
                var reply = Self.replyHead(sequence: sequence, extraWords: 0)
                Self.writeU32le(&reply, 8, root)
                Self.writeU16le(&reply, 12, UInt16(bitPattern: state.x))
                Self.writeU16le(&reply, 14, UInt16(bitPattern: state.y))
                Self.writeU16le(&reply, 16, state.width)
                Self.writeU16le(&reply, 18, state.height)
                enqueue(reply)
            case 40:
                let win = Self.u32le(bytes, 4)
                guard !errorWindows.contains(win), let state = windows[win] else {
                    enqueue(Self.errorPacket(sequence: sequence, code: 3))
                    return true
                }
                var reply = Self.replyHead(sequence: sequence, extraWords: 0)
                reply[1] = state.sameScreen
                Self.writeU16le(&reply, 12, UInt16(bitPattern: state.x))
                Self.writeU16le(&reply, 14, UInt16(bitPattern: state.y))
                enqueue(reply)
            case 20:
                let win = Self.u32le(bytes, 4)
                let prop = Self.u32le(bytes, 8)
                let entry: (format: UInt8, type: UInt32, data: [UInt8])?
                if win == root {
                    entry = rootProperties[prop]
                } else {
                    guard !errorWindows.contains(win), let state = windows[win] else {
                        enqueue(Self.errorPacket(sequence: sequence, code: 3))
                        return true
                    }
                    entry = state.properties[prop]
                }
                guard let entry = entry else {
                    enqueue(Self.replyHead(sequence: sequence, extraWords: 0))
                    return true
                }
                let unitSize = max(1, Int(entry.format) / 8)
                let valueLen = UInt32(entry.data.count / unitSize)
                let paddedLen = (entry.data.count + 3) & ~3
                let extra = entry.data + [UInt8](repeating: 0, count: paddedLen - entry.data.count)
                var reply = Self.replyHead(sequence: sequence, extraWords: UInt32(paddedLen / 4))
                reply[1] = entry.format
                Self.writeU32le(&reply, 8, entry.type)
                Self.writeU32le(&reply, 16, valueLen)
                enqueue(reply + extra)
            default:
                enqueue(Self.errorPacket(sequence: sequence, code: 1))
            }
            return true
        }

        private func handleRandr(minor: UInt8, bytes: [UInt8]) {
            switch minor {
            case 0:
                var reply = Self.replyHead(sequence: sequence, extraWords: 0)
                Self.writeU32le(&reply, 8, 1)
                Self.writeU32le(&reply, 12, 5)
                enqueue(reply)
            case 25:
                let crtcs = outputs.map(\.crtc)
                var extra: [UInt8] = []
                extra += crtcs.flatMap { Self.u32le($0) }
                extra += outputs.flatMap { Self.u32le($0.id) }
                for mode in modes {
                    var info = [UInt8](repeating: 0, count: 32)
                    Self.writeU32le(&info, 0, mode.id)
                    Self.writeU32le(&info, 8, mode.dotClock)
                    Self.writeU16le(&info, 16, mode.htotal)
                    Self.writeU16le(&info, 24, mode.vtotal)
                    Self.writeU32le(&info, 28, mode.flags)
                    extra += info
                }
                var reply = Self.replyHead(sequence: sequence, extraWords: UInt32(extra.count / 4))
                Self.writeU16le(&reply, 16, UInt16(crtcs.count))
                Self.writeU16le(&reply, 18, UInt16(outputs.count))
                Self.writeU16le(&reply, 20, UInt16(modes.count))
                enqueue(reply + extra)
            case 31:
                var reply = Self.replyHead(sequence: sequence, extraWords: 0)
                Self.writeU32le(&reply, 8, primaryOutput)
                enqueue(reply)
            case 9:
                let outID = Self.u32le(bytes, 4)
                guard let output = outputs.first(where: { $0.id == outID }) else {
                    enqueue(Self.errorPacket(sequence: sequence, code: 1))
                    return
                }
                let nameBytes = [UInt8](output.name.utf8)
                let paddedName = nameBytes + [UInt8](repeating: 0, count: (4 - (nameBytes.count & 3)) & 3)
                var extra: [UInt8] = [0, 0]
                extra += [UInt8(truncatingIfNeeded: nameBytes.count), UInt8(truncatingIfNeeded: nameBytes.count >> 8)]
                extra += paddedName
                var reply = Self.replyHead(sequence: sequence, extraWords: UInt32(extra.count / 4))
                Self.writeU32le(&reply, 12, output.crtc)
                reply[24] = output.connected
                enqueue(reply + extra)
            case 20:
                let crtcID = Self.u32le(bytes, 4)
                guard let output = outputs.first(where: { $0.crtc == crtcID }) else {
                    enqueue(Self.errorPacket(sequence: sequence, code: 1))
                    return
                }
                var reply = Self.replyHead(sequence: sequence, extraWords: 0)
                Self.writeU16le(&reply, 12, UInt16(bitPattern: output.x))
                Self.writeU16le(&reply, 14, UInt16(bitPattern: output.y))
                Self.writeU16le(&reply, 16, output.width)
                Self.writeU16le(&reply, 18, output.height)
                Self.writeU32le(&reply, 20, output.mode)
                enqueue(reply)
            default:
                enqueue(Self.errorPacket(sequence: sequence, code: 1))
            }
        }

        func read(_ count: Int) -> [UInt8]? {
            guard readOffset + count <= output.count else { return nil }
            let slice = Array(output[readOffset..<(readOffset + count)])
            readOffset += count
            return slice
        }

        private func enqueue(_ bytes: [UInt8]) {
            output.append(contentsOf: bytes)
        }

        static func replyHead(sequence: UInt16, extraWords: UInt32) -> [UInt8] {
            var head = [UInt8](repeating: 0, count: 32)
            head[0] = 1
            writeU16le(&head, 2, sequence)
            writeU32le(&head, 4, extraWords)
            return head
        }

        static func errorPacket(sequence: UInt16, code: UInt8) -> [UInt8] {
            var packet = [UInt8](repeating: 0, count: 32)
            packet[0] = 0
            packet[1] = code
            writeU16le(&packet, 2, sequence)
            return packet
        }

        static func u16le(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
            UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }

        static func writeU16le(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
            bytes[offset] = UInt8(truncatingIfNeeded: value)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }

        static func u32le(_ value: UInt32) -> [UInt8] {
            [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)]
        }

        static func u32le(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
            UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }

        static func writeU32le(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
            bytes[offset] = UInt8(truncatingIfNeeded: value)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
            bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
            bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
        }

        static func cardinals(_ values: [UInt32]) -> (format: UInt8, type: UInt32, data: [UInt8]) {
            (32, 6, values.flatMap { u32le($0) })
        }

        static func utf8(_ text: String, type: UInt32) -> (format: UInt8, type: UInt32, data: [UInt8]) {
            (8, type, [UInt8](text.utf8))
        }
    }

    private func authorityRecord(family: UInt16, host: String, display: String, name: String, cookie: [UInt8]) -> Data {
        func appendCounted(_ out: inout [UInt8], _ bytes: [UInt8]) {
            out.append(UInt8(truncatingIfNeeded: bytes.count >> 8))
            out.append(UInt8(truncatingIfNeeded: bytes.count))
            out.append(contentsOf: bytes)
        }
        var out: [UInt8] = [UInt8(truncatingIfNeeded: family >> 8), UInt8(truncatingIfNeeded: family)]
        appendCounted(&out, [UInt8](host.utf8))
        appendCounted(&out, [UInt8](display.utf8))
        appendCounted(&out, [UInt8](name.utf8))
        appendCounted(&out, cookie)
        return Data(out)
    }

    func testDisplayNumberParsing() {
        XCTAssertEqual(LinuxX11WindowSource.displayNumber(from: ":0"), 0)
        XCTAssertEqual(LinuxX11WindowSource.displayNumber(from: ":1.0"), 1)
        XCTAssertEqual(LinuxX11WindowSource.displayNumber(from: "unix/:42"), 42)
        XCTAssertEqual(LinuxX11WindowSource.displayNumber(from: "unix:7.2"), 7)
        XCTAssertEqual(LinuxX11WindowSource.displayNumber(from: "localhost:9"), 9)
        XCTAssertNil(LinuxX11WindowSource.displayNumber(from: nil))
        XCTAssertNil(LinuxX11WindowSource.displayNumber(from: ""))
        XCTAssertNil(LinuxX11WindowSource.displayNumber(from: "example.com:0"))
        XCTAssertNil(LinuxX11WindowSource.displayNumber(from: ":abc"))
        XCTAssertNil(LinuxX11WindowSource.displayNumber(from: ":0."))
        XCTAssertNil(LinuxX11WindowSource.system(environment: ["WAYLAND_DISPLAY": "wayland-0"]))
    }

    func testAuthorityCookieMatching() {
        let wrongHost = authorityRecord(family: 0x0100, host: "other", display: "1", name: "MIT-MAGIC-COOKIE-1", cookie: [1, 2])
        let wrongDisplay = authorityRecord(family: 0x0100, host: "box", display: "2", name: "MIT-MAGIC-COOKIE-1", cookie: [3, 4])
        let matching = authorityRecord(family: 0x0100, host: "box", display: "1", name: "MIT-MAGIC-COOKIE-1", cookie: [9, 8, 7, 6])
        let wild = authorityRecord(family: 0xffff, host: "", display: "5", name: "MIT-MAGIC-COOKIE-1", cookie: [5, 5])
        let data = wrongHost + wrongDisplay + matching + wild

        let found = LinuxX11WindowSource.parseAuthorityCookie(data: data, display: "1", localHost: "box")
        XCTAssertEqual(found?.name, [UInt8]("MIT-MAGIC-COOKIE-1".utf8))
        XCTAssertEqual(found?.data, [9, 8, 7, 6])
        XCTAssertEqual(LinuxX11WindowSource.parseAuthorityCookie(data: data, display: "5", localHost: "anywhere")?.data, [5, 5])
        XCTAssertNil(LinuxX11WindowSource.parseAuthorityCookie(data: data, display: "9", localHost: "box"))
    }

    func testReadsPropertiesExtentsAndAuthCookie() {
        let server = FakeX11Server()
        server.windows[0x200] = FakeX11Server.WindowState(
            mapState: 2,
            overrideRedirect: 0,
            x: 120,
            y: 80,
            width: 500,
            height: 400,
            properties: [
                300: FakeX11Server.cardinals([4321]),
                301: FakeX11Server.cardinals([4, 6, 24, 8]),
                302: FakeX11Server.cardinals([304]),
                308: FakeX11Server.utf8("Chat — Notes", type: 309),
                67: (8, 31, [UInt8]("telegram\0Telegram\0".utf8)),
            ]
        )
        let source = LinuxX11WindowSource(transport: server, authCookie: ([UInt8]("MIT-MAGIC-COOKIE-1".utf8), [1, 2, 3, 4]))
        let details = source.window(0x200)
        XCTAssertEqual(server.lastSetupAuth?.name, "MIT-MAGIC-COOKIE-1")
        XCTAssertEqual(server.lastSetupAuth?.cookie, [1, 2, 3, 4])
        XCTAssertEqual(details, LinuxWindowDetails(
            window: LinuxWindowRecord(handle: 0x200, processIdentifier: 4321, applicationName: "Telegram", isVisible: true, isMinimized: false, isHidden: false, isTopLevel: true, isUtility: false),
            title: "Chat — Notes",
            frameBounds: LinuxRect(x: 116, y: 56, width: 510, height: 432),
            isAbove: true
        ))
    }

    func testStateUtilityTransientFallbackAndUnmapped() {
        let server = FakeX11Server()
        server.windows[0x201] = FakeX11Server.WindowState(properties: [
            300: FakeX11Server.cardinals([10]),
            302: FakeX11Server.cardinals([303]),
            305: FakeX11Server.cardinals([306]),
            39: FakeX11Server.utf8("Legacy", type: 31),
            67: (8, 31, [UInt8]("tool\0".utf8)),
        ])
        server.windows[0x202] = FakeX11Server.WindowState(properties: [
            300: FakeX11Server.cardinals([11]),
            68: FakeX11Server.cardinals([0x201]),
        ])
        server.windows[0x203] = FakeX11Server.WindowState(mapState: 0)
        let source = LinuxX11WindowSource(transport: server)

        let utility = source.window(0x201)
        XCTAssertEqual(utility?.window.isHidden, true)
        XCTAssertEqual(utility?.window.isUtility, true)
        XCTAssertEqual(utility?.window.applicationName, "tool")
        XCTAssertEqual(utility?.title, "Legacy")
        XCTAssertEqual(source.window(0x202)?.window.isTopLevel, false)
        XCTAssertEqual(source.window(0x203)?.window.isVisible, false)
    }

    func testInterleavedEventsAndBadWindowKeepSessionOpen() {
        let server = FakeX11Server()
        server.windows[0x204] = FakeX11Server.WindowState(properties: [300: FakeX11Server.cardinals([77])])
        server.errorWindows.insert(0xdead)
        let source = LinuxX11WindowSource(transport: server)

        server.injectEventsBeforeReply = 3
        XCTAssertEqual(source.window(0x204)?.window.processIdentifier, 77)
        XCTAssertNil(source.window(0xdead))
        XCTAssertEqual(source.window(0x204)?.window.processIdentifier, 77)
        XCTAssertEqual(server.openCount, 1)
        XCTAssertEqual(server.closeCount, 0)
    }

    func testFailedTransportDisconnectsAndReconnects() {
        let server = FakeX11Server()
        server.windows[0x205] = FakeX11Server.WindowState(properties: [300: FakeX11Server.cardinals([88])])
        let source = LinuxX11WindowSource(transport: server)
        XCTAssertEqual(source.window(0x205)?.window.processIdentifier, 88)
        server.failAfterOpen = true
        XCTAssertNil(source.window(0x205))
        XCTAssertEqual(server.closeCount, 1)
        server.failAfterOpen = false
        XCTAssertEqual(source.window(0x205)?.window.processIdentifier, 88)
        XCTAssertEqual(server.openCount, 2)
    }

    func testRandrDisplaysWorkAreaScaleAndRootFallback() {
        let server = FakeX11Server()
        server.modes = [(id: 1, dotClock: 241_500_000, htotal: 2720, vtotal: 1481, flags: 0)]
        server.outputs = [
            .init(id: 0x20, crtc: 0x10, name: "DP-1", connected: 0, x: 0, y: 0, width: 2560, height: 1440, mode: 1),
            .init(id: 0x21, crtc: 0x11, name: "HDMI-1", connected: 0, x: 2560, y: 0, width: 1920, height: 1080, mode: 1),
            .init(id: 0x22, crtc: 0, name: "DP-2", connected: 1, x: 0, y: 0, width: 0, height: 0, mode: 0),
        ]
        server.primaryOutput = 0x20
        server.rootProperties[311] = FakeX11Server.cardinals([0, 32, 2560, 1368])
        server.rootProperties[23] = FakeX11Server.utf8("Xft.dpi:\t144\n", type: 31)
        let source = LinuxX11WindowSource(transport: server)
        let monitors = source.currentMonitors()
        XCTAssertEqual(monitors.count, 2)
        XCTAssertEqual(monitors[0].name, "DP-1")
        XCTAssertEqual(monitors[0].isPrimary, true)
        XCTAssertEqual(monitors[0].geometry, LinuxRect(x: 0, y: 0, width: 2560, height: 1440))
        XCTAssertEqual(monitors[0].workArea, LinuxRect(x: 0, y: 32, width: 2560, height: 1368))
        XCTAssertEqual(monitors[0].scale, 1.5)
        XCTAssertEqual(monitors[0].framesPerSecond, 60)
        XCTAssertEqual(monitors[1].name, "HDMI-1")
        XCTAssertEqual(monitors[1].isPrimary, false)

        server.randrPresent = 0
        server.screenWidth = 1280
        server.screenHeight = 720
        let fallbackServer = FakeX11Server()
        fallbackServer.randrPresent = 0
        fallbackServer.screenWidth = 1280
        fallbackServer.screenHeight = 720
        let fallback = LinuxX11WindowSource(transport: fallbackServer).currentMonitors()
        XCTAssertEqual(fallback.count, 1)
        XCTAssertEqual(fallback[0].name, "X11-0")
        XCTAssertEqual(fallback[0].geometry, LinuxRect(x: 0, y: 0, width: 1280, height: 720))
    }

    func testStackingHitTestAndQueryTreeFallback() {
        let server = FakeX11Server()
        server.outputs = [.init(id: 0x20, crtc: 0x10, name: "DP-1", connected: 0, x: 0, y: 0, width: 1920, height: 1080, mode: 0)]
        server.windows[0x301] = FakeX11Server.WindowState(x: 100, y: 100, width: 400, height: 300)
        server.windows[0x302] = FakeX11Server.WindowState(x: 120, y: 120, width: 300, height: 200, properties: [302: FakeX11Server.cardinals([303])])
        server.windows[0x303] = FakeX11Server.WindowState(x: 150, y: 150, width: 200, height: 150)
        server.rootProperties[310] = FakeX11Server.cardinals([0x301, 0x302, 0x303])
        server.treeChildren = [0x301, 0x302, 0x303, 0x304]
        server.windows[0x304] = FakeX11Server.WindowState(x: 160, y: 160, width: 100, height: 100)

        let source = LinuxX11WindowSource(transport: server)
        let screens = LinuxScreens(source: source, windows: source)
        let point = CGPoint(x: 200, y: 880)
        XCTAssertEqual(screens.windowNumber(at: point, below: 0), 0x303)
        XCTAssertEqual(screens.windowNumber(at: point, below: 0x303), 0x301)
        XCTAssertEqual(screens.windowNumber(at: point, below: 0x301), 0)
        XCTAssertEqual(screens.windowNumber(at: point, below: 0x304), 0x303)
        XCTAssertEqual(screens.windowNumber(at: CGPoint(x: 1800, y: 50), below: 0), 0)
    }

    #if os(Linux)
    func testLiveX11ServerDisplaysWindowInfoAndStacking() throws {
        guard let display = ProcessInfo.processInfo.environment["DISPLAY"],
              let displayNumber = LinuxX11WindowSource.displayNumber(from: display) else {
            throw XCTSkip("DISPLAY not set")
        }
        guard let client = X11TestClient.connect(display: displayNumber) else {
            throw XCTSkip("No reachable X11 server on DISPLAY=\(display)")
        }
        defer { client.close() }
        guard let source = LinuxX11WindowSource.system() else {
            throw XCTSkip("LinuxX11WindowSource.system() unavailable")
        }
        let monitors = source.currentMonitors()
        XCTAssertFalse(monitors.isEmpty)
        let primary = monitors[0]
        XCTAssertGreaterThan(primary.geometry.width, 0)
        XCTAssertGreaterThan(primary.geometry.height, 0)

        let originX = Int16(primary.geometry.x + 80)
        let originY = Int16(primary.geometry.y + 80)
        let bottom = client.createWindow(x: originX, y: originY, width: 320, height: 240, pid: 12345, title: "BottomWin", wmClass: "bot\0Bottom\0", extents: [2, 2, 10, 4], above: false)
        let top = client.createWindow(x: originX + 20, y: originY + 20, width: 220, height: 160, pid: 23456, title: "TopWin", wmClass: "top\0Top\0", extents: [0, 0, 0, 0], above: false)
        defer {
            client.destroyWindow(top)
            client.destroyWindow(bottom)
        }
        client.mapWindow(bottom)
        client.sync()
        XCTAssertTrue(client.waitUntilMapped(bottom))
        client.mapWindow(top)
        client.sync()
        XCTAssertTrue(client.waitUntilMapped(top))

        let screens = LinuxScreens(source: source, windows: source)
        let bottomInfo = try XCTUnwrap(screens.windowInfo(number: Int(bottom)))
        XCTAssertEqual(bottomInfo.processIdentifier, 12345)
        XCTAssertEqual(bottomInfo.title, "BottomWin")
        XCTAssertEqual(bottomInfo.ownerName, "Bottom")
        XCTAssertEqual(bottomInfo.layer, 0)
        XCTAssertGreaterThanOrEqual(bottomInfo.frame.width, 320)
        XCTAssertGreaterThanOrEqual(bottomInfo.frame.height, 240)

        let topInfo = try XCTUnwrap(screens.windowInfo(number: Int(top)))
        XCTAssertEqual(topInfo.processIdentifier, 23456)
        XCTAssertEqual(topInfo.title, "TopWin")
        XCTAssertEqual(topInfo.ownerName, "Top")
        XCTAssertEqual(topInfo.layer, 0)

        let testPoint = CGPoint(x: topInfo.frame.midX, y: topInfo.frame.midY)
        XCTAssertEqual(screens.windowNumber(at: testPoint, below: 0), Int(top))
        XCTAssertEqual(screens.windowNumber(at: testPoint, below: Int(top)), Int(bottom))
    }

    private final class X11TestClient {
        private let fd: Int32
        private let root: UInt32
        private let idBase: UInt32
        private var nextID: UInt32 = 1
        private var atomPID: UInt32 = 0
        private var atomExtents: UInt32 = 0
        private var atomState: UInt32 = 0
        private var atomAbove: UInt32 = 0
        private var atomName: UInt32 = 0
        private var atomUTF8: UInt32 = 0

        private init(fd: Int32, root: UInt32, idBase: UInt32) {
            self.fd = fd
            self.root = root
            self.idBase = idBase
        }

        static func connect(display: Int) -> X11TestClient? {
            let pathBytes = [UInt8]("/tmp/.X11-unix/X\(display)".utf8)
            guard pathBytes.count < 108 else { return nil }
            let fd = Foundation.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0)
            guard fd >= 0 else { return nil }
            let padded = pathBytes + [UInt8](repeating: 0, count: 110 - pathBytes.count)
            func part(_ family: sa_family_t, _ bytes: ArraySlice<UInt8>) -> sockaddr {
                let c = bytes.map { CChar(truncatingIfNeeded: $0) }
                return sockaddr(sa_family: family, sa_data: (c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12], c[13]))
            }
            let address = [part(sa_family_t(AF_UNIX), padded[..<14])] + stride(from: 14, to: 110, by: 16).map {
                part(sa_family_t(littleEndian: sa_family_t(padded[$0]) | sa_family_t(padded[$0 + 1]) << 8), padded[($0 + 2)..<($0 + 16)])
            }
            guard Foundation.connect(fd, address, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 else {
                Foundation.close(fd)
                return nil
            }
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let setup: [UInt8] = [0x6c, 0, 11, 0, 0, 0, 0, 0, 0, 0, 0, 0]
            guard sendAll(fd, setup), let head = readAll(fd, 8), head[0] == 1 else {
                Foundation.close(fd)
                return nil
            }
            let addWords = Int(FakeX11Server.u16le(head, 6))
            guard let body = readAll(fd, addWords * 4), body.count >= 24 else {
                Foundation.close(fd)
                return nil
            }
            let idBase = FakeX11Server.u32le(body, 4)
            let vlen = Int(FakeX11Server.u16le(body, 16))
            let nfmt = Int(body[21])
            let screenOff = 32 + ((vlen + 3) & ~3) + nfmt * 8
            guard screenOff + 4 <= body.count else {
                Foundation.close(fd)
                return nil
            }
            let client = X11TestClient(fd: fd, root: FakeX11Server.u32le(body, screenOff), idBase: idBase)
            client.atomPID = client.intern("_NET_WM_PID")
            client.atomExtents = client.intern("_NET_FRAME_EXTENTS")
            client.atomState = client.intern("_NET_WM_STATE")
            client.atomAbove = client.intern("_NET_WM_STATE_ABOVE")
            client.atomName = client.intern("_NET_WM_NAME")
            client.atomUTF8 = client.intern("UTF8_STRING")
            return client
        }

        func close() { Foundation.close(fd) }

        func createWindow(x: Int16, y: Int16, width: UInt16, height: UInt16, pid: UInt32, title: String, wmClass: String, extents: [UInt32], above: Bool) -> UInt32 {
            let wid = idBase | nextID
            nextID += 1
            var payload = FakeX11Server.u32le(wid) + FakeX11Server.u32le(root)
            payload += [UInt8(truncatingIfNeeded: UInt16(bitPattern: x)), UInt8(truncatingIfNeeded: UInt16(bitPattern: x) >> 8)]
            payload += [UInt8(truncatingIfNeeded: UInt16(bitPattern: y)), UInt8(truncatingIfNeeded: UInt16(bitPattern: y) >> 8)]
            payload += [UInt8(truncatingIfNeeded: width), UInt8(truncatingIfNeeded: width >> 8)]
            payload += [UInt8(truncatingIfNeeded: height), UInt8(truncatingIfNeeded: height >> 8)]
            payload += [0, 0, 1, 0] + FakeX11Server.u32le(0) + FakeX11Server.u32le(0)
            sendReq(opcode: 1, dataByte: 0, payload: payload)
            changeProp(wid, atom: atomPID, type: 6, format: 32, data: FakeX11Server.u32le(pid))
            changeProp(wid, atom: atomExtents, type: 6, format: 32, data: extents.flatMap { FakeX11Server.u32le($0) })
            if above {
                let typeAtom = intern("_NET_WM_WINDOW_TYPE")
                let utilityAtom = intern("_NET_WM_WINDOW_TYPE_UTILITY")
                changeProp(wid, atom: typeAtom, type: 4, format: 32, data: FakeX11Server.u32le(utilityAtom))
                changeProp(wid, atom: atomState, type: 4, format: 32, data: FakeX11Server.u32le(atomAbove))
            }
            changeProp(wid, atom: atomName, type: atomUTF8, format: 8, data: [UInt8](title.utf8))
            changeProp(wid, atom: 67, type: 31, format: 8, data: [UInt8](wmClass.utf8))
            return wid
        }

        func mapWindow(_ wid: UInt32) { sendReq(opcode: 8, dataByte: 0, payload: FakeX11Server.u32le(wid)) }
        func destroyWindow(_ wid: UInt32) { sendReq(opcode: 4, dataByte: 0, payload: FakeX11Server.u32le(wid)) }
        func raiseWindow(_ wid: UInt32) {
            sendReq(opcode: 12, dataByte: 0, payload: FakeX11Server.u32le(wid) + [0x40, 0, 0, 0] + FakeX11Server.u32le(0))
        }

        func waitUntilMapped(_ wid: UInt32) -> Bool {
            for _ in 0..<40 {
                sendReq(opcode: 3, dataByte: 0, payload: FakeX11Server.u32le(wid))
                if let reply = readReply(), reply[26] == 2 { return true }
                usleep(25_000)
            }
            return false
        }

        func sync() {
            sendReq(opcode: 43, dataByte: 0, payload: [])
            _ = readReply()
        }

        private func intern(_ name: String) -> UInt32 {
            let bytes = [UInt8](name.utf8)
            var payload = [UInt8(truncatingIfNeeded: bytes.count), UInt8(truncatingIfNeeded: bytes.count >> 8), 0, 0]
            payload += bytes
            sendReq(opcode: 16, dataByte: 0, payload: payload)
            guard let reply = readReply() else { return 0 }
            return FakeX11Server.u32le(reply, 8)
        }

        private func changeProp(_ wid: UInt32, atom: UInt32, type: UInt32, format: UInt8, data: [UInt8]) {
            let unit = max(1, Int(format) / 8)
            var payload = FakeX11Server.u32le(wid) + FakeX11Server.u32le(atom) + FakeX11Server.u32le(type)
            payload += [format, 0, 0, 0] + FakeX11Server.u32le(UInt32(data.count / unit)) + data
            sendReq(opcode: 18, dataByte: 0, payload: payload)
        }

        private func sendReq(opcode: UInt8, dataByte: UInt8, payload: [UInt8]) {
            let pad = (4 - (payload.count & 3)) & 3
            let padded = payload + [UInt8](repeating: 0, count: pad)
            let words = UInt16(1 + padded.count / 4)
            let packet: [UInt8] = [opcode, dataByte, UInt8(truncatingIfNeeded: words), UInt8(truncatingIfNeeded: words >> 8)] + padded
            _ = Self.sendAll(fd, packet)
        }

        private func readReply() -> [UInt8]? {
            for _ in 0..<32 {
                guard let head = Self.readAll(fd, 32) else { return nil }
                if head[0] == 1 {
                    let exw = Int(FakeX11Server.u32le(head, 4))
                    if exw > 0 { _ = Self.readAll(fd, exw * 4) }
                    return head
                }
                if head[0] == 0 { return nil }
            }
            return nil
        }

        private static func sendAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
            var sent = 0
            while sent < bytes.count {
                let chunk = sent == 0 ? bytes : Array(bytes[sent...])
                let count = send(fd, chunk, chunk.count, Int32(MSG_NOSIGNAL))
                if count > 0 { sent += count } else if count < 0 && errno == EINTR { continue } else { return false }
            }
            return true
        }

        private static func readAll(_ fd: Int32, _ count: Int) -> [UInt8]? {
            var out: [UInt8] = []
            while out.count < count {
                var buf = [UInt8](repeating: 0, count: count - out.count)
                let n = recvBuf(&buf, from: fd)
                if n > 0 { out.append(contentsOf: buf[0..<n]) } else if n < 0 && errno == EINTR { continue } else { return nil }
            }
            return out
        }

        private static func recvBuf(_ buf: inout [UInt8], from fd: Int32) -> Int {
            recv(fd, &buf, buf.count, 0)
        }
    }
    #endif
}
