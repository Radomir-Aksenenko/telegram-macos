import Foundation
import XCTest
import LiveCaptionsContract
import LiveCaptionsStreams

private final class LockedList<Value> {
    private let lock = NSLock()
    private var values: [Value] = []

    func append(_ value: Value) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    var all: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

private final class WireFakeDecoder: CaptionStreamDecoder {
    let started = DispatchSemaphore(value: 0)
    var hold: DispatchSemaphore?
    private(set) var received: [[Float]] = []

    func pushRaw(_ samples: [Float]) -> Data {
        started.signal()
        hold?.wait()
        received.append(samples)
        return Data("[{\"type\":\"partial\",\"open\":[{\"text\":\"p\(received.count)\"}],\"tail\":[]}]".utf8)
    }

    func finishRaw() -> Data {
        return Data("[{\"type\":\"commit\",\"words\":[{\"text\":\"c\(received.count)\"}]}]".utf8)
    }
}

private final class WireFakeModels: CaptionStreamModels {
    let languages = ["en", "ru"]
    var decoders: [WireFakeDecoder] = []

    func openDecoder(languages: [String]) -> CaptionStreamDecoder? {
        let decoder = WireFakeDecoder()
        decoders.append(decoder)
        return decoder
    }
}

final class LiveCaptionsMessagesTests: XCTestCase {
    private let models = WireFakeModels()
    private lazy var streams = CaptionStreams { [unowned self] recognizer, voiceDetector, _ in
        if recognizer.count < 4 {
            throw CaptionRecognizerError.loadFailed("truncated model")
        }
        if voiceDetector.count < 2 {
            throw CaptionRecognizerError.loadFailed("truncated vad")
        }
        return self.models
    }
    private lazy var adapter = CaptionStreamsWireAdapter(streams: streams)

    private func send(_ request: LiveCaptionsRequest, id: UInt64 = 1, emitEvent: @escaping (Data) -> Void = { _ in }) -> LiveCaptionsReply? {
        guard let packet = LiveCaptionsWire.encodeRequest(request, id: id) else { return nil }
        let done = expectation(description: "reply \(id)")
        var decoded: LiveCaptionsReply?
        adapter.handle(packet, emitEvent: emitEvent) { response in
            decoded = LiveCaptionsWire.decodeReply(response, for: request, id: id)
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return decoded
    }

    func testAllOperationsRoundTripAndRejectMalformedPackets() throws {
        let samples = LiveCaptionsXPCInterface.encode([0.25, 2, -2, .nan, .infinity])
        let requests: [LiveCaptionsRequest] = [
            .load(recognizer: Data([1, 2, 3, 4]), voiceDetector: Data([5, 6]), threads: 4),
            .open(stream: 7, languages: "en,ru"),
            .append(stream: 7, samples: samples),
            .decodeOrdered(stream: 7, samples: samples),
            .finishOrdered(stream: 7),
            .close(stream: 7),
        ]
        for (index, request) in requests.enumerated() {
            let id = UInt64(10 + index)
            let packet = try XCTUnwrap(LiveCaptionsWire.encodeRequest(request, id: id))
            let decoded = try XCTUnwrap(LiveCaptionsWire.decodeRequest(packet))
            XCTAssertEqual(decoded.id, id)
            XCTAssertEqual(decoded.request, request)
            XCTAssertNil(LiveCaptionsWire.decodeRequest(packet + Data([0])))
            for length in 0 ..< packet.count {
                XCTAssertNil(LiveCaptionsWire.decodeRequest(packet.prefix(length)), "\(request.operation) prefix \(length)")
            }
            var badMagic = packet
            badMagic[0] ^= 1
            XCTAssertNil(LiveCaptionsWire.decodeRequest(badMagic))
            var badVersion = packet
            badVersion[4] = 2
            XCTAssertNil(LiveCaptionsWire.decodeRequest(badVersion))
        }

        let openRequest = LiveCaptionsRequest.open(stream: 1, languages: "en")
        let loadReply = try XCTUnwrap(LiveCaptionsWire.encodeReply(.loaded(error: nil, languages: ["en", "ru"]), operation: .load, id: 1))
        XCTAssertNotNil(LiveCaptionsWire.decodeReply(loadReply, for: requests[0], id: 1))
        XCTAssertNil(LiveCaptionsWire.decodeReply(loadReply, for: requests[0], id: 2))
        XCTAssertNil(LiveCaptionsWire.decodeReply(loadReply, for: openRequest, id: 1))
        XCTAssertNil(LiveCaptionsWire.encodeReply(.loaded(error: "failed", languages: ["en"]), operation: .load, id: 1))
        XCTAssertNil(LiveCaptionsWire.encodeReply(.loaded(error: String(repeating: "x", count: LiveCaptionsXPCInterface.maximumErrorLength + 1), languages: []), operation: .load, id: 1))

        let rejected = LiveCaptionsWire.encodeRejected(operation: .open, id: 1)
        XCTAssertNil(LiveCaptionsWire.decodeReply(rejected, for: openRequest, id: 1))

        let limit = LiveCaptionsXPCInterface.maximumAppendSamples
        XCTAssertNil(LiveCaptionsWire.encodeRequest(.append(stream: 1, samples: Data(count: 4 * (limit + 1)))))
        XCTAssertNil(LiveCaptionsWire.encodeRequest(.append(stream: 1, samples: Data(count: 5))))
        XCTAssertNil(LiveCaptionsWire.encodeRequest(.append(stream: 1, samples: Data())))
        XCTAssertNil(LiveCaptionsWire.encodeRequest(.open(stream: 0, languages: "en")))
        XCTAssertNil(LiveCaptionsWire.encodeRequest(.open(stream: -1, languages: "en")))
        XCTAssertNil(LiveCaptionsWire.encodeRequest(.open(stream: 1, languages: String(repeating: "a", count: LiveCaptionsXPCInterface.maximumLanguagesLength + 1))))
        XCTAssertNil(LiveCaptionsWire.encodeRequest(.finishOrdered(stream: 0)))
        XCTAssertNil(LiveCaptionsWire.encodeRequest(.close(stream: -5)))

        let event = try XCTUnwrap(LiveCaptionsTranscriptEvent(stream: 3, sequence: 9, payload: Data("{\"ok\":true}".utf8)))
        let eventPacket = try XCTUnwrap(LiveCaptionsWire.encodeEvent(event))
        XCTAssertEqual(LiveCaptionsWire.decodeEvent(eventPacket), event)
        for length in 0 ..< eventPacket.count {
            XCTAssertNil(LiveCaptionsWire.decodeEvent(eventPacket.prefix(length)), "event prefix \(length)")
        }
        XCTAssertNil(LiveCaptionsTranscriptEvent(stream: 0, sequence: 1, payload: Data([1])))
        XCTAssertNil(LiveCaptionsTranscriptEvent(stream: 1, sequence: 0, payload: Data([1])))
        XCTAssertNil(LiveCaptionsTranscriptEvent(stream: 1, sequence: 1, payload: Data()))
        XCTAssertNil(LiveCaptionsTranscriptEvent(stream: 1, sequence: 1, payload: Data(count: LiveCaptionsXPCInterface.maximumEventBytes + 1)))
    }

    func testKnownAnswerSequenceTruncatedModelAndOrderedEventTracking() throws {
        let truncated = send(.load(recognizer: Data([1, 2]), voiceDetector: Data([5, 6]), threads: 2), id: 1)
        XCTAssertEqual(truncated, .loaded(error: "the model didn't load: truncated model", languages: []))

        let loaded = send(.load(recognizer: Data([1, 2, 3, 4]), voiceDetector: Data([5, 6]), threads: 2), id: 2)
        XCTAssertEqual(loaded, .loaded(error: nil, languages: ["en", "ru"]))
        XCTAssertEqual(send(.open(stream: 1, languages: "ru,de,en"), id: 3), .opened(true))

        let events = LockedList<LiveCaptionsTranscriptEvent>()
        var order = LiveCaptionsEventOrder()
        order.open(stream: 1)
        let emit: (Data) -> Void = { packet in
            if let event = LiveCaptionsWire.decodeEvent(packet) {
                events.append(event)
            }
        }
        let samples = LiveCaptionsXPCInterface.encode([0.25, 2, -2, .nan, .infinity])
        XCTAssertEqual(send(.append(stream: 1, samples: samples), id: 4, emitEvent: emit), .accepted)
        XCTAssertEqual(send(.append(stream: 1, samples: LiveCaptionsXPCInterface.encode([0.5])), id: 5, emitEvent: emit), .accepted)
        let ordered = send(.decodeOrdered(stream: 1, samples: LiveCaptionsXPCInterface.encode([0.5])), id: 6)
        guard case let .events(orderedData)? = ordered, let payload = orderedData else {
            return XCTFail("Expected ordered event payload")
        }
        XCTAssertEqual(String(decoding: payload, as: UTF8.self), "[{\"type\":\"partial\",\"open\":[{\"text\":\"p3\"}],\"tail\":[]}]")
        XCTAssertEqual(send(.close(stream: 1), id: 7, emitEvent: emit), .closed)

        let received = events.all
        XCTAssertEqual(received.map(\.stream), [1, 1, 1])
        XCTAssertEqual(received.map(\.sequence), [1, 2, 3])
        XCTAssertTrue(order.accept(received[0]))
        XCTAssertFalse(order.accept(received[0]))
        XCTAssertTrue(order.accept(received[1]))
        XCTAssertTrue(order.accept(received[2]))
        order.close(stream: 1)
        XCTAssertFalse(order.accept(try XCTUnwrap(LiveCaptionsTranscriptEvent(stream: 1, sequence: 4, payload: Data([1])))))
        XCTAssertEqual(models.decoders[0].received, [[0.25, 1, -1, 0, 0], [0.5], [0.5]])
    }

    func testCloseDuringDecodeDrainsMonotonicallyAndSlotIsReusable() throws {
        XCTAssertEqual(send(.load(recognizer: Data([1, 2, 3, 4]), voiceDetector: Data([5, 6]), threads: 1), id: 1), .loaded(error: nil, languages: ["en", "ru"]))
        for slot in 1 ... Int64(LiveCaptionsXPCInterface.maximumStreams) {
            XCTAssertEqual(send(.open(stream: slot, languages: "en"), id: UInt64(10 + slot)), .opened(true))
        }
        XCTAssertEqual(send(.open(stream: 99, languages: "en"), id: 30), .opened(false))

        let decoder = models.decoders[0]
        let release = DispatchSemaphore(value: 0)
        decoder.hold = release
        let events = LockedList<LiveCaptionsTranscriptEvent>()
        let emit: (Data) -> Void = { packet in
            if let event = LiveCaptionsWire.decodeEvent(packet) {
                events.append(event)
            }
        }
        let half = LiveCaptionsXPCInterface.encode([0.5])
        XCTAssertEqual(send(.append(stream: 1, samples: half), id: 31, emitEvent: emit), .accepted)
        decoder.started.wait()

        let closed = expectation(description: "close 1")
        let closePacket = try XCTUnwrap(LiveCaptionsWire.encodeRequest(.close(stream: 1), id: 32))
        adapter.handle(closePacket, emitEvent: emit) { response in
            XCTAssertEqual(LiveCaptionsWire.decodeReply(response, for: .close(stream: 1), id: 32), .closed)
            closed.fulfill()
        }

        XCTAssertEqual(send(.open(stream: 99, languages: "en"), id: 33), .opened(true))
        XCTAssertEqual(send(.open(stream: 100, languages: "en"), id: 34), .opened(false))
        guard case let .events(data)? = send(.decodeOrdered(stream: 99, samples: half), id: 35), data != nil else {
            return XCTFail("Expected decodeOrdered result on reused slot")
        }

        release.signal()
        wait(for: [closed], timeout: 10)
        XCTAssertEqual(events.all.map(\.stream), [1, 1])
        XCTAssertEqual(events.all.map(\.sequence), [1, 2])
    }
}
