import Foundation
import LiveCaptionsContract

public final class CaptionStreamsWireAdapter {
    public let streams: CaptionStreams
    private let sequenceLock = NSLock()
    private var activeStreams: [Int64: UUID] = [:]
    private var tokenSequences: [UUID: UInt64] = [:]
    private var tokenOrder: [UUID] = []

    public init(streams: CaptionStreams) {
        self.streams = streams
    }

    public func handle(_ packet: Data, emitEvent: @escaping (Data) -> Void, reply: @escaping (Data) -> Void) {
        guard let (id, request) = LiveCaptionsWire.decodeRequest(packet) else {
            reply(LiveCaptionsWire.encodeRejected(operation: .close, id: 0))
            return
        }
        let operation = request.operation
        func finish(_ value: LiveCaptionsReply) {
            if let encoded = LiveCaptionsWire.encodeReply(value, operation: operation, id: id) {
                reply(encoded)
            } else {
                reply(LiveCaptionsWire.encodeRejected(operation: operation, id: id))
            }
        }
        switch request {
        case let .load(recognizer, voiceDetector, threads):
            streams.load(recognizer: [UInt8](recognizer), voiceDetector: [UInt8](voiceDetector), threads: threads) { [weak self] error, languages in
                if error == nil {
                    self?.resetTokens()
                }
                finish(.loaded(error: error, languages: languages))
            }
        case let .open(stream, languages):
            streams.open(stream, languages: languages) { [weak self] opened in
                if opened {
                    self?.registerStream(stream)
                }
                finish(.opened(opened))
            }
        case let .append(stream, samples):
            let token = currentToken(for: stream)
            streams.append(stream, samples: samples) { [weak self] payload in
                guard let self, let token else { return }
                self.deliver(stream: stream, token: token, payload: payload, emitEvent: emitEvent)
            }
            finish(.accepted)
        case let .decodeOrdered(stream, samples):
            streams.decodeOrdered(stream, samples: samples) { payload in
                finish(.events(payload))
            }
        case let .finishOrdered(stream):
            let token = removeToken(for: stream)
            streams.finishOrdered(stream) { [weak self] payload in
                if let token { self?.retireToken(token) }
                finish(.events(payload))
            }
        case let .close(stream):
            let token = removeToken(for: stream)
            streams.close(stream, deliver: { [weak self] payload in
                guard let self, let token else { return }
                self.deliver(stream: stream, token: token, payload: payload, emitEvent: emitEvent)
            }, reply: { [weak self] in
                if let token { self?.retireToken(token) }
                finish(.closed)
            })
        }
    }

    public func resetTokens() {
        sequenceLock.lock()
        activeStreams.removeAll()
        tokenSequences.removeAll()
        tokenOrder.removeAll()
        sequenceLock.unlock()
    }

    public func closeAll() {
        resetTokens()
        streams.closeAll()
    }

    private func registerStream(_ stream: Int64) {
        let token = UUID()
        sequenceLock.lock()
        if let previous = activeStreams.removeValue(forKey: stream) {
            tokenSequences.removeValue(forKey: previous)
            tokenOrder.removeAll { $0 == previous }
        }
        activeStreams[stream] = token
        tokenSequences[token] = 1
        tokenOrder.append(token)
        while tokenOrder.count > 64 {
            let evicted = tokenOrder.removeFirst()
            tokenSequences.removeValue(forKey: evicted)
        }
        sequenceLock.unlock()
    }

    private func currentToken(for stream: Int64) -> UUID? {
        sequenceLock.lock()
        defer { sequenceLock.unlock() }
        return activeStreams[stream]
    }

    private func removeToken(for stream: Int64) -> UUID? {
        sequenceLock.lock()
        defer { sequenceLock.unlock() }
        return activeStreams.removeValue(forKey: stream)
    }

    private func retireToken(_ token: UUID) {
        sequenceLock.lock()
        tokenSequences.removeValue(forKey: token)
        tokenOrder.removeAll { $0 == token }
        sequenceLock.unlock()
    }

    private func deliver(stream: Int64, token: UUID, payload: Data, emitEvent: (Data) -> Void) {
        guard !payload.isEmpty, payload.count <= LiveCaptionsXPCInterface.maximumEventBytes else { return }
        sequenceLock.lock()
        guard let sequence = tokenSequences[token] else {
            sequenceLock.unlock()
            return
        }
        tokenSequences[token] = sequence &+ 1
        sequenceLock.unlock()
        guard let event = LiveCaptionsTranscriptEvent(stream: stream, sequence: sequence, payload: payload),
              let encoded = LiveCaptionsWire.encodeEvent(event) else { return }
        emitEvent(encoded)
    }
}
