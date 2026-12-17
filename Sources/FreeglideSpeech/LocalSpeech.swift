import Foundation
import FreeglideCore
import Synchronization

/// One local recognizer. Initialization never opens the microphone, prompts or downloads.
public actor LocalSpeech: SpeechService {
    private let input: any RecordingInput
    private let decoder: any SpeechDecoder
    private let storage: any ModelStorage
    private let transport: any ModelTransport
    public private(set) var model: SpeechModel
    private var prepared = false
    private var preparing = false
    private var starting: StopSignal?
    private var downloadState: DownloadProgress?
    private var session: Session?

    public init() { self.init(model: .small) }
    public init(model: SpeechModel) {
        self.init(model: model, input: Microphone(), decoder: WhisperDecoder(),
                  storage: DiskModels(), transport: ModelHTTPS())
    }

    package init(model: SpeechModel = .small, input: any RecordingInput, decoder: any SpeechDecoder,
                 storage: any ModelStorage, transport: any ModelTransport) {
        self.model = model
        self.input = input
        self.decoder = decoder
        self.storage = storage
        self.transport = transport
    }

    public func select(_ choice: SpeechModel) async throws {
        guard !busy else { throw FreeglideError.busy }
        guard model != choice else { return }
        model = choice
        prepared = false
        preparing = true
        await decoder.unload()
        preparing = false
    }

    private var busy: Bool { session != nil || starting != nil || preparing || downloadState != nil }

    public func status() async -> SpeechStatus {
        guard decoder.available else { return .backendMissing }
        if let downloadState { return downloadState.value.withLock { $0 } }
        if prepared { return .ready }
        let choice = model
        let verified = try? await storage.verified(choice.spec)
        if let downloadState { return downloadState.value.withLock { $0 } }
        return prepared || (verified != nil && model == choice) ? .ready : .modelMissing
    }

    public func download(progress: @escaping @Sendable (SpeechStatus) -> Void) async throws {
        guard decoder.available else { throw FreeglideError.unsupported }
        guard !busy else { throw FreeglideError.busy }
        let initial = SpeechStatus.downloading(received: 0, total: model.byteCount)
        let state = DownloadProgress(initial)
        downloadState = state
        defer { downloadState = nil }
        progress(initial)
        try await storage.install(model.spec, via: transport) { update in
            state.value.withLock { $0 = update }
            progress(update)
        }
        progress(.ready)
    }

    public func prepare() async throws {
        guard !busy else { throw FreeglideError.busy }
        try await warm()
    }

    /// One load at a time. A command that starts while the model loads joins that load instead of failing.
    private var warming: Task<Void, Error>?

    private func warm() async throws {
        guard decoder.available else { throw FreeglideError.unsupported }
        guard !prepared else { return }
        if let warming { return try await warming.value }
        let choice = model
        let task = Task { [storage, decoder] in
            let file = try await storage.verified(choice.spec)
            try Task.checkCancellation()
            try await decoder.load(file, language: "no")
        }
        warming = task
        preparing = true
        defer {
            warming = nil
            preparing = false
        }
        do { try await task.value } catch is CancellationError { throw FreeglideError.cancelled }
        guard !Task.isCancelled else { throw FreeglideError.cancelled }
        if model == choice { prepared = true }
    }

    public func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error> {
        // A load in progress is not busy here. The command joins it below.
        guard session == nil, starting == nil, downloadState == nil, warming != nil || !preparing else {
            throw FreeglideError.busy
        }
        guard decoder.available else { throw FreeglideError.unsupported }
        let pending = StopSignal()
        starting = pending
        defer { starting = nil }

        // When the model is loaded or already loading after a download, a model change or switching to speech,
        // open the microphone first, so the first words are not lost while it finishes. The buffer keeps them.
        // A model that has not been found is checked first. Then the microphone stays closed if it is missing.
        let early = prepared || warming != nil
        if !early { try await warm() }
        let pair = AsyncThrowingStream<TranscriptUpdate, Error>.makeStream(bufferingPolicy: .bufferingNewest(2))
        let buffer = Utterance()
        let recording = try input.open { [weak self] input in
            if buffer.receive(input) { Task { await self?.revise(buffer) } }
        }
        do {
            try await warm()
            guard !pending.isStopped, !Task.isCancelled else { throw FreeglideError.cancelled }
        } catch {
            recording.close()
            pair.continuation.finish()
            throw error
        }
        let active = Session(buffer, recording: recording, output: pair.continuation)
        session = active
        pair.continuation.onTermination = { [weak self] reason in
            if case .cancelled = reason { Task { await self?.abandon(buffer) } }
        }
        active.deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(16)) } catch { return }
            await self?.expire(buffer)
        }
        // Words spoken while the model loaded are already in the buffer.
        if buffer.needsAttention { Task { [weak self] in await self?.revise(buffer) } }
        return pair.stream
    }

    /// Coalesce queued revisions while inference is busy. Do not build an audio work queue.
    private func revise(_ buffer: Utterance) async {
        guard let current = session, current.buffer === buffer, !current.released else { return }
        do {
            let audio = try buffer.snapshot(final: false)
            guard audio.lastSound > current.decodedCount else { return }
            if current.decoding { current.pending = true; return }
            // The first 20 ms block after a pause must not replace a complete
            // prefix before the new phrase is long enough to decode on its own.
            if let start = current.resumption(in: audio.samples), audio.samples.count - start < 5_440 { return }
            current.decoding = true
            let job = current.decode(audio.samples, with: decoder)
            let text = try await job.value
            guard session === current, !current.released else { return }
            current.decoding = false
            if Self.isStop(text) { end(current, .success(.stopped)); return }
            current.remember(text, through: audio.lastSound)
            let display = SpeechVocabulary.corrected(text)
            if !display.isEmpty, display != current.partial {
                current.partial = display
                current.output.yield(.partial(display))
            }
            if current.pending {
                current.pending = false
                await revise(buffer)
            }
        } catch {
            guard session === current, !current.released else { return }
            end(current, .failure(error as? FreeglideError ?? .unavailable))
        }
    }

    public func finish() async {
        starting?.stop()
        guard let current = session, !current.released else { return }
        current.released = true
        current.deadline?.cancel()
        current.close()
        do {
            // close() drains the converter before the atomic seal, including a
            // possible final fraction of a block. Only reuse work covering it.
            let audio = try current.buffer.snapshot(final: true)
            let job: Task<String, Error>
            if let existing = current.job, audio.lastSound <= current.decodedCount {
                job = existing
            } else {
                job = current.decode(audio.samples, with: decoder)
            }
            let text = try await job.value
            guard session === current else { return }
            guard !text.isEmpty else { throw FreeglideError.noSpeech }
            if Task.isCancelled || Self.isStop(text) { end(current, .success(.stopped)) }
            else { end(current, .success(.final(SpeechVocabulary.corrected(text)))) }
        } catch {
            guard session === current else { return }
            end(current, .failure(error as? FreeglideError ?? .unavailable))
        }
    }

    public func cancel() {
        starting?.stop()
        if let session { end(session, .success(.stopped)) }
    }

    private func abandon(_ buffer: Utterance) {
        if session?.buffer === buffer { cancel() }
    }

    private func expire(_ buffer: Utterance) {
        if let session, session.buffer === buffer, !session.released { end(session, .failure(.limitExceeded)) }
    }

    private func end(_ current: Session, _ result: Result<TranscriptUpdate, FreeglideError>) {
        guard session === current else { return }
        session = nil
        current.signal?.stop()
        current.deadline?.cancel()
        switch result {
        case .success(let update):
            current.output.yield(update)
            current.output.finish()
        case .failure(let error):
            current.output.finish(throwing: error)
        }
        current.close()
    }

    private static func isStop(_ text: String) -> Bool {
        // Deliberately retain quotes and surrounding words, including negation.
        let word = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!?…, \n\r\t")).lowercased()
        return word == "stopp" || word == "stop"
    }

    private final class Session {
        let buffer: Utterance
        var recording: (any Recording)?
        let output: AsyncThrowingStream<TranscriptUpdate, Error>.Continuation
        var deadline: Task<Void, Never>?
        var job: Task<String, Error>?
        var signal: StopSignal?
        var decoding = false
        var released = false
        var pending = false
        var decodedCount = 0
        var partial = ""
        private var candidate: (text: String, end: Int)?
        private var prefix = ""
        private var offset = 0

        init(_ buffer: Utterance, recording: any Recording,
             output: AsyncThrowingStream<TranscriptUpdate, Error>.Continuation) {
            self.buffer = buffer
            self.recording = recording
            self.output = output
        }

        // Only keep raw hypotheses. Correcting chunks separately could turn names
        // inside "skriv ..." or "ikke ..." into app commands after a pause.
        func remember(_ text: String, through end: Int) {
            candidate = !text.isEmpty && end - offset >= 32_000 ? (text, end) : nil
        }

        func resumption(in samples: [Float]) -> Int? {
            candidate.flatMap { Utterance.resumption(samples, after: $0.end) }
        }

        // One replaceable task per session. A release joins an unfinished pass
        // when it covers the final sound. Otherwise decode from the last safe gap.
        func decode(_ samples: [Float], with decoder: any SpeechDecoder) -> Task<String, Error> {
            signal?.stop()
            let stop = StopSignal()
            signal = stop
            decodedCount = samples.count
            if let candidate, let start = resumption(in: samples), Utterance.voicedTail(samples, from: start) {
                prefix = candidate.text + " "
                offset = start
                self.candidate = nil
            }
            let tail = offset == 0 ? samples : Array(samples[offset...])
            let task = Task { [prefix] in
                let text = try await decoder.decode(tail, stop: stop).trimmingCharacters(in: .whitespacesAndNewlines)
                // An undecodable continuation might contain a retraction.
                return text.isEmpty ? "" : prefix + text
            }
            job = task
            return task
        }

        func close() {
            recording?.close()
            recording = nil
        }

        deinit {
            signal?.stop()
            deadline?.cancel()
            recording?.close()
            output.finish()
        }
    }
}

private final class DownloadProgress: Sendable {
    let value: Mutex<SpeechStatus>
    init(_ initial: SpeechStatus) { value = Mutex(initial) }
}
