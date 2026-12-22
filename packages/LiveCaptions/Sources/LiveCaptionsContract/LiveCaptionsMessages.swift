import Foundation

private struct LiveCaptionsWireWriter {
    var data: Data

    init(capacity: Int = 64) {
        data = Data(capacity: capacity)
    }

    mutating func putByte(_ value: UInt8) {
        data.append(value)
    }

    mutating func putFlag(_ value: Bool) {
        data.append(value ? 1 : 0)
    }

    mutating func put<T: FixedWidthInteger>(_ value: T) {
        for shift in stride(from: T.bitWidth - 8, through: 0, by: -8) {
            data.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }

    mutating func putBytes(_ value: Data) {
        put(UInt32(value.count))
        data.append(value)
    }

    mutating func putString(_ value: String) {
        putBytes(Data(value.utf8))
    }
}

private struct LiveCaptionsWireReader {
    let data: Data
    private(set) var offset: Int

    init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    var remaining: Int {
        return data.endIndex - offset
    }

    var isAtEnd: Bool {
        return offset == data.endIndex
    }

    mutating func takeByte() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return data[offset]
    }

    mutating func takeFlag() -> Bool? {
        guard let byte = takeByte(), byte <= 1 else { return nil }
        return byte == 1
    }

    mutating func take<T: FixedWidthInteger>(_ type: T.Type = T.self) -> T? {
        let size = T.bitWidth / 8
        guard remaining >= size else { return nil }
        var raw: UInt64 = 0
        for index in offset ..< offset + size {
            raw = (raw << 8) | UInt64(data[index])
        }
        offset += size
        return T(truncatingIfNeeded: raw)
    }

    mutating func takeBytes(maximum: Int) -> Data? {
        guard let rawCount = take(UInt32.self) else { return nil }
        let count = Int(rawCount)
        guard count >= 0, count <= maximum, count <= remaining else { return nil }
        let slice = Data(data[offset ..< offset + count])
        offset += count
        return slice
    }

    mutating func takeString(maximum: Int) -> String? {
        guard let bytes = takeBytes(maximum: maximum) else { return nil }
        return String(data: bytes, encoding: .utf8)
    }
}

extension LiveCaptionsXPCInterface {
    public static let maximumEventBytes = 512 * 1024
    public static let maximumErrorLength = 1024
    public static let maximumLanguageCount = 64
    public static let maximumLanguageCodeLength = 32
    public static let maximumSampleBytes = maximumAppendSamples * MemoryLayout<Float>.size

    public static func validSamples(_ data: Data) -> Bool {
        return !data.isEmpty && data.count <= maximumSampleBytes && data.count % MemoryLayout<Float>.size == 0
    }
}

public enum LiveCaptionsOperation: UInt16, Equatable, CaseIterable {
    case load = 1
    case open = 2
    case append = 3
    case decodeOrdered = 4
    case finishOrdered = 5
    case close = 6
    case events = 7

    public var maximumRequestBytes: Int {
        switch self {
        case .load:
            return 12 + LiveCaptionsXPCInterface.maximumModelBytes + LiveCaptionsXPCInterface.maximumVoiceDetectorBytes
        case .open:
            return 12 + LiveCaptionsXPCInterface.maximumLanguagesLength
        case .append, .decodeOrdered:
            return 12 + LiveCaptionsXPCInterface.maximumSampleBytes
        case .finishOrdered, .close:
            return 8
        case .events:
            return 0
        }
    }

    public var maximumReplyBytes: Int {
        switch self {
        case .load:
            return 9 + LiveCaptionsXPCInterface.maximumErrorLength + LiveCaptionsXPCInterface.maximumLanguageCount * (4 + LiveCaptionsXPCInterface.maximumLanguageCodeLength)
        case .open:
            return 1
        case .append, .close:
            return 0
        case .decodeOrdered, .finishOrdered:
            return 5 + LiveCaptionsXPCInterface.maximumEventBytes
        case .events:
            return 20 + LiveCaptionsXPCInterface.maximumEventBytes
        }
    }
}

public enum LiveCaptionsRequest: Equatable {
    case load(recognizer: Data, voiceDetector: Data, threads: Int32)
    case open(stream: Int64, languages: String)
    case append(stream: Int64, samples: Data)
    case decodeOrdered(stream: Int64, samples: Data)
    case finishOrdered(stream: Int64)
    case close(stream: Int64)

    public var operation: LiveCaptionsOperation {
        switch self {
        case .load: return .load
        case .open: return .open
        case .append: return .append
        case .decodeOrdered: return .decodeOrdered
        case .finishOrdered: return .finishOrdered
        case .close: return .close
        }
    }

    public var isValid: Bool {
        switch self {
        case let .load(recognizer, voiceDetector, _):
            return (1 ... LiveCaptionsXPCInterface.maximumModelBytes).contains(recognizer.count)
                && (1 ... LiveCaptionsXPCInterface.maximumVoiceDetectorBytes).contains(voiceDetector.count)
        case let .open(stream, languages):
            return stream > 0 && languages.utf8.count <= LiveCaptionsXPCInterface.maximumLanguagesLength
        case let .append(stream, samples), let .decodeOrdered(stream, samples):
            return stream > 0 && LiveCaptionsXPCInterface.validSamples(samples)
        case let .finishOrdered(stream), let .close(stream):
            return stream > 0
        }
    }

    public func encode() -> (operation: LiveCaptionsOperation, body: Data)? {
        guard isValid else { return nil }
        switch self {
        case let .load(recognizer, voiceDetector, threads):
            var writer = LiveCaptionsWireWriter(capacity: 12 + recognizer.count + voiceDetector.count)
            writer.put(threads)
            writer.putBytes(recognizer)
            writer.putBytes(voiceDetector)
            return (.load, writer.data)
        case let .open(stream, languages):
            var writer = LiveCaptionsWireWriter(capacity: 12 + languages.utf8.count)
            writer.put(stream)
            writer.putString(languages)
            return (.open, writer.data)
        case let .append(stream, samples):
            var writer = LiveCaptionsWireWriter(capacity: 12 + samples.count)
            writer.put(stream)
            writer.putBytes(samples)
            return (.append, writer.data)
        case let .decodeOrdered(stream, samples):
            var writer = LiveCaptionsWireWriter(capacity: 12 + samples.count)
            writer.put(stream)
            writer.putBytes(samples)
            return (.decodeOrdered, writer.data)
        case let .finishOrdered(stream):
            var writer = LiveCaptionsWireWriter(capacity: 8)
            writer.put(stream)
            return (.finishOrdered, writer.data)
        case let .close(stream):
            var writer = LiveCaptionsWireWriter(capacity: 8)
            writer.put(stream)
            return (.close, writer.data)
        }
    }

    public init?(_ operation: LiveCaptionsOperation, body: Data) {
        guard body.count <= operation.maximumRequestBytes else { return nil }
        var reader = LiveCaptionsWireReader(body)
        switch operation {
        case .load:
            guard let threads = reader.take(Int32.self),
                  let recognizer = reader.takeBytes(maximum: LiveCaptionsXPCInterface.maximumModelBytes),
                  let voiceDetector = reader.takeBytes(maximum: LiveCaptionsXPCInterface.maximumVoiceDetectorBytes),
                  reader.isAtEnd else { return nil }
            self = .load(recognizer: recognizer, voiceDetector: voiceDetector, threads: threads)
        case .open:
            guard let stream = reader.take(Int64.self),
                  let languages = reader.takeString(maximum: LiveCaptionsXPCInterface.maximumLanguagesLength),
                  reader.isAtEnd else { return nil }
            self = .open(stream: stream, languages: languages)
        case .append:
            guard let stream = reader.take(Int64.self),
                  let samples = reader.takeBytes(maximum: LiveCaptionsXPCInterface.maximumSampleBytes),
                  reader.isAtEnd else { return nil }
            self = .append(stream: stream, samples: samples)
        case .decodeOrdered:
            guard let stream = reader.take(Int64.self),
                  let samples = reader.takeBytes(maximum: LiveCaptionsXPCInterface.maximumSampleBytes),
                  reader.isAtEnd else { return nil }
            self = .decodeOrdered(stream: stream, samples: samples)
        case .finishOrdered:
            guard let stream = reader.take(Int64.self), reader.isAtEnd else { return nil }
            self = .finishOrdered(stream: stream)
        case .close:
            guard let stream = reader.take(Int64.self), reader.isAtEnd else { return nil }
            self = .close(stream: stream)
        case .events:
            return nil
        }
        guard isValid else { return nil }
    }
}

public struct LiveCaptionsTranscriptEvent: Equatable {
    public let stream: Int64
    public let sequence: UInt64
    public let payload: Data

    public init?(stream: Int64, sequence: UInt64, payload: Data) {
        guard stream > 0, sequence > 0, !payload.isEmpty,
              payload.count <= LiveCaptionsXPCInterface.maximumEventBytes else { return nil }
        self.stream = stream
        self.sequence = sequence
        self.payload = payload
    }

    public func encode() -> Data {
        var writer = LiveCaptionsWireWriter(capacity: 20 + payload.count)
        writer.put(stream)
        writer.put(sequence)
        writer.putBytes(payload)
        return writer.data
    }

    public init?(_ body: Data) {
        guard body.count <= LiveCaptionsOperation.events.maximumReplyBytes else { return nil }
        var reader = LiveCaptionsWireReader(body)
        guard let stream = reader.take(Int64.self),
              let sequence = reader.take(UInt64.self),
              let payload = reader.takeBytes(maximum: LiveCaptionsXPCInterface.maximumEventBytes),
              reader.isAtEnd else { return nil }
        self.init(stream: stream, sequence: sequence, payload: payload)
    }
}

public struct LiveCaptionsEventOrder: Equatable {
    private var sequences: [Int64: UInt64] = [:]

    public init() {}

    public mutating func open(stream: Int64) {
        guard stream > 0 else { return }
        sequences[stream] = 0
    }

    public mutating func close(stream: Int64) {
        sequences.removeValue(forKey: stream)
    }

    public mutating func reset() {
        sequences.removeAll()
    }

    public mutating func accept(_ event: LiveCaptionsTranscriptEvent) -> Bool {
        guard let last = sequences[event.stream], event.sequence > last else { return false }
        sequences[event.stream] = event.sequence
        return true
    }
}

public enum LiveCaptionsReply: Equatable {
    case loaded(error: String?, languages: [String])
    case opened(Bool)
    case accepted
    case events(Data?)
    case closed

    public var isValid: Bool {
        switch self {
        case let .loaded(error, languages):
            if let error {
                guard error.utf8.count <= LiveCaptionsXPCInterface.maximumErrorLength, languages.isEmpty else { return false }
            }
            guard languages.count <= LiveCaptionsXPCInterface.maximumLanguageCount else { return false }
            return languages.allSatisfy { !$0.isEmpty && $0.utf8.count <= LiveCaptionsXPCInterface.maximumLanguageCodeLength }
        case .opened, .accepted, .closed:
            return true
        case let .events(data):
            return data.map { $0.count <= LiveCaptionsXPCInterface.maximumEventBytes } ?? true
        }
    }

    public func encode() -> Data? {
        guard isValid else { return nil }
        switch self {
        case let .loaded(error, languages):
            var writer = LiveCaptionsWireWriter(capacity: 32)
            if let error {
                writer.putFlag(true)
                writer.putString(error)
            } else {
                writer.putFlag(false)
            }
            writer.put(UInt32(languages.count))
            for code in languages {
                writer.putString(code)
            }
            return writer.data
        case let .opened(ok):
            var writer = LiveCaptionsWireWriter(capacity: 1)
            writer.putFlag(ok)
            return writer.data
        case .accepted, .closed:
            return Data()
        case let .events(data):
            var writer = LiveCaptionsWireWriter(capacity: 5 + (data?.count ?? 0))
            if let data {
                writer.putFlag(true)
                writer.putBytes(data)
            } else {
                writer.putFlag(false)
            }
            return writer.data
        }
    }

    public init?(_ operation: LiveCaptionsOperation, body: Data) {
        guard body.count <= operation.maximumReplyBytes else { return nil }
        var reader = LiveCaptionsWireReader(body)
        switch operation {
        case .load:
            guard let hasError = reader.takeFlag() else { return nil }
            var error: String?
            if hasError {
                guard let text = reader.takeString(maximum: LiveCaptionsXPCInterface.maximumErrorLength) else { return nil }
                error = text
            }
            guard let rawCount = reader.take(UInt32.self),
                  rawCount <= UInt32(LiveCaptionsXPCInterface.maximumLanguageCount) else { return nil }
            var languages: [String] = []
            languages.reserveCapacity(Int(rawCount))
            for _ in 0 ..< rawCount {
                guard let code = reader.takeString(maximum: LiveCaptionsXPCInterface.maximumLanguageCodeLength) else { return nil }
                languages.append(code)
            }
            guard reader.isAtEnd else { return nil }
            self = .loaded(error: error, languages: languages)
        case .open:
            guard let ok = reader.takeFlag(), reader.isAtEnd else { return nil }
            self = .opened(ok)
        case .append:
            guard reader.isAtEnd else { return nil }
            self = .accepted
        case .decodeOrdered, .finishOrdered:
            guard let present = reader.takeFlag() else { return nil }
            if present {
                guard let payload = reader.takeBytes(maximum: LiveCaptionsXPCInterface.maximumEventBytes), reader.isAtEnd else { return nil }
                self = .events(payload)
            } else {
                guard reader.isAtEnd else { return nil }
                self = .events(nil)
            }
        case .close:
            guard reader.isAtEnd else { return nil }
            self = .closed
        case .events:
            return nil
        }
        guard isValid else { return nil }
    }
}

public struct LiveCaptionsEnvelope: Equatable {
    public enum Kind: UInt8, Equatable {
        case request = 1
        case reply = 2
        case rejected = 3
        case event = 4
    }

    public static let magic: UInt32 = 0x4C43_5043
    public static let currentVersion: UInt8 = 1
    public static let headerBytes = 20

    public let version: UInt8
    public let kind: Kind
    public let operation: LiveCaptionsOperation
    public let requestId: UInt64
    public let body: Data

    public init?(version: UInt8 = LiveCaptionsEnvelope.currentVersion, kind: Kind, operation: LiveCaptionsOperation, requestId: UInt64, body: Data) {
        guard version == Self.currentVersion, Self.acceptsLength(body.count, kind: kind, operation: operation) else { return nil }
        self.version = version
        self.kind = kind
        self.operation = operation
        self.requestId = requestId
        self.body = body
    }

    public static func acceptsLength(_ count: Int, kind: Kind, operation: LiveCaptionsOperation) -> Bool {
        guard count >= 0 else { return false }
        switch kind {
        case .request: return operation != .events && count <= operation.maximumRequestBytes
        case .reply: return operation != .events && count <= operation.maximumReplyBytes
        case .rejected: return count == 0
        case .event: return operation == .events && count <= operation.maximumReplyBytes
        }
    }

    public func encode() -> Data {
        var writer = LiveCaptionsWireWriter(capacity: Self.headerBytes + body.count)
        writer.put(Self.magic)
        writer.putByte(version)
        writer.putByte(kind.rawValue)
        writer.put(operation.rawValue)
        writer.put(requestId)
        writer.putBytes(body)
        return writer.data
    }

    public static func decode(_ data: Data) -> LiveCaptionsEnvelope? {
        guard data.count >= headerBytes else { return nil }
        var reader = LiveCaptionsWireReader(data)
        guard reader.take(UInt32.self) == magic,
              let version = reader.takeByte(), version == currentVersion,
              let rawKind = reader.takeByte(), let kind = Kind(rawValue: rawKind),
              let rawOperation = reader.take(UInt16.self), let operation = LiveCaptionsOperation(rawValue: rawOperation),
              let requestId = reader.take(UInt64.self),
              let rawLength = reader.take(UInt32.self) else {
            return nil
        }
        let length = Int(rawLength)
        guard acceptsLength(length, kind: kind, operation: operation), reader.remaining == length else { return nil }
        let body = Data(data[reader.offset ..< data.endIndex])
        return LiveCaptionsEnvelope(version: version, kind: kind, operation: operation, requestId: requestId, body: body)
    }
}

public enum LiveCaptionsWire {
    public static func encodeRequest(_ request: LiveCaptionsRequest, id: UInt64 = 1) -> Data? {
        guard let (operation, body) = request.encode(),
              let envelope = LiveCaptionsEnvelope(kind: .request, operation: operation, requestId: id, body: body) else {
            return nil
        }
        return envelope.encode()
    }

    public static func decodeRequest(_ data: Data) -> (id: UInt64, request: LiveCaptionsRequest)? {
        guard let envelope = LiveCaptionsEnvelope.decode(data),
              envelope.kind == .request,
              let request = LiveCaptionsRequest(envelope.operation, body: envelope.body) else {
            return nil
        }
        return (envelope.requestId, request)
    }

    public static func encodeReply(_ reply: LiveCaptionsReply, operation: LiveCaptionsOperation, id: UInt64 = 1) -> Data? {
        guard let body = reply.encode(),
              let envelope = LiveCaptionsEnvelope(kind: .reply, operation: operation, requestId: id, body: body) else {
            return nil
        }
        return envelope.encode()
    }

    public static func encodeRejected(operation: LiveCaptionsOperation, id: UInt64 = 1) -> Data {
        var writer = LiveCaptionsWireWriter(capacity: LiveCaptionsEnvelope.headerBytes)
        writer.put(LiveCaptionsEnvelope.magic)
        writer.putByte(LiveCaptionsEnvelope.currentVersion)
        writer.putByte(LiveCaptionsEnvelope.Kind.rejected.rawValue)
        writer.put(operation.rawValue)
        writer.put(id)
        writer.put(UInt32(0))
        return writer.data
    }

    public static func decodeReply(_ data: Data, for request: LiveCaptionsRequest, id: UInt64 = 1) -> LiveCaptionsReply? {
        guard let envelope = LiveCaptionsEnvelope.decode(data),
              envelope.kind == .reply,
              envelope.requestId == id,
              envelope.operation == request.operation else {
            return nil
        }
        return LiveCaptionsReply(envelope.operation, body: envelope.body)
    }

    public static func encodeEvent(_ event: LiveCaptionsTranscriptEvent) -> Data? {
        guard let envelope = LiveCaptionsEnvelope(kind: .event, operation: .events, requestId: event.sequence, body: event.encode()) else {
            return nil
        }
        return envelope.encode()
    }

    public static func decodeEvent(_ data: Data) -> LiveCaptionsTranscriptEvent? {
        guard let envelope = LiveCaptionsEnvelope.decode(data),
              envelope.kind == .event,
              envelope.operation == .events,
              let event = LiveCaptionsTranscriptEvent(envelope.body),
              event.sequence == envelope.requestId else {
            return nil
        }
        return event
    }
}
