import Foundation
import PlatformLinux
import PlatformServices
import XCTest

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

        let root: UInt32 = 0x100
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
                body += [UInt8](repeating: 0, count: 36)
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
            case 16:
                let nameLen = Int(Self.u16le(bytes, 4))
                let name = String(decoding: bytes[8..<(8 + nameLen)], as: UTF8.self)
                var reply = Self.replyHead(sequence: sequence, extraWords: 0)
                let atom = atoms[name] ?? 0
                Self.writeU32le(&reply, 8, atom)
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
                guard !errorWindows.contains(win), let state = windows[win] else {
                    enqueue(Self.errorPacket(sequence: sequence, code: 3))
                    return true
                }
                guard let entry = state.properties[prop] else {
                    enqueue(Self.replyHead(sequence: sequence, extraWords: 0))
                    return true
                }
                let unitSize = max(1, Int(entry.format) / 8)
                let valueLen = UInt32(entry.data.count / unitSize)
                let paddedLen = (entry.data.count + 3) & ~3
                var extra = entry.data + [UInt8](repeating: 0, count: paddedLen - entry.data.count)
                if extra.count < paddedLen { extra = [] }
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

        static func u32le(_ value: UInt32) -> [UInt8] { [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)] }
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

        let wildFound = LinuxX11WindowSource.parseAuthorityCookie(data: data, display: "5", localHost: "anywhere")
        XCTAssertEqual(wildFound?.data, [5, 5])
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
            window: LinuxWindowRecord(
                handle: 0x200,
                processIdentifier: 4321,
                applicationName: "Telegram",
                isVisible: true,
                isMinimized: false,
                isHidden: false,
                isTopLevel: true,
                isUtility: false
            ),
            title: "Chat — Notes",
            frameBounds: LinuxRect(x: 116, y: 56, width: 510, height: 432),
            isAbove: true
        ))
    }

    func testStateUtilityTransientFallbackAndUnmapped() {
        let server = FakeX11Server()
        server.windows[0x201] = FakeX11Server.WindowState(
            properties: [
                300: FakeX11Server.cardinals([10]),
                302: FakeX11Server.cardinals([303]),
                305: FakeX11Server.cardinals([306]),
                39: FakeX11Server.utf8("Legacy", type: 31),
                67: (8, 31, [UInt8]("tool\0".utf8)),
            ]
        )
        server.windows[0x202] = FakeX11Server.WindowState(
            properties: [
                300: FakeX11Server.cardinals([11]),
                68: FakeX11Server.cardinals([0x201]),
            ]
        )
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
}
