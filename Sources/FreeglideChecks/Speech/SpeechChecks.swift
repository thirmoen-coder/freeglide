import AVFoundation
import Foundation
import FreeglideCore
import FreeglideSpeech
#if !FREEGLIDE_SPEECH_ONLY
import FreeglideLanguage
#endif
import Synchronization

private final class AudioDouble: RecordingInput, Recording {
    let sinks = Mutex<[AudioSink]>([])
    let closes = Mutex(0)
    let denied: Bool
    init(denied: Bool = false) { self.denied = denied }
    func open(_ sink: @escaping AudioSink) throws -> any Recording {
        guard !denied else { throw FreeglideError.permissionDenied }
        sinks.withLock { $0.append(sink) }
        return self
    }
    func close() { closes.withLock { $0 += 1 } }
    func emit(_ value: PCM, first: Bool = false) {
        sinks.withLock { first ? $0.first : $0.last }?(.success(value))
    }
}

private actor DecoderDouble: SpeechDecoder {
    nonisolated let available: Bool
    private let language: String
    var words: [String]
    var counts: [Int] = []
    var loads = 0
    var unloads = 0
    let hold: StopSignal?
    var last: StopSignal?
    var completed = 0
    init(_ text: [String] = ["Trykk Søk"], available: Bool = true,
         language: String = "no", hold: StopSignal? = nil) {
        self.words = text
        self.available = available
        self.language = language
        self.hold = hold
    }
    func load(_ file: URL, language: String) throws {
        guard language == self.language else { throw FreeglideError.unsupported }
        loads += 1
    }
    func unload() { unloads += 1 }
    func decode(_ samples: [Float], stop: StopSignal) async throws -> String {
        last = stop
        counts.append(samples.count)
        guard !words.isEmpty else { throw FreeglideError.unavailable }
        let text = words.count == 1 ? words[0] : words.removeFirst()
        if let hold {
            // Simulate a non-cooperative backend returning a late result.
            while !hold.isStopped { try await Task.sleep(for: .milliseconds(1)) }
        }
        completed += 1
        return text
    }
}

private struct NoNetwork: ModelTransport {
    func fetch(_ request: URLRequest, into destination: ModelTransfer) async throws { throw FreeglideError.downloadFailed }
}

private actor FileDouble: ModelStorage {
    var present: Bool
    let wait: StopSignal?
    init(present: Bool = true, wait: StopSignal? = nil) { self.present = present; self.wait = wait }
    func verified(_ spec: ModelSpec) throws -> URL {
        guard present else { throw FreeglideError.noModel }
        return URL(filePath: "/synthetic")
    }
    func install(_ spec: ModelSpec, via transport: any ModelTransport,
                 progress: @escaping SpeechProgress) async throws {
        progress(.downloading(received: 7, total: spec.bytes))
        if let wait {
            while !wait.isStopped { try await Task.sleep(for: .milliseconds(1)) }
        }
        present = true
    }
}

private final class KeysDouble: KeySource, KeyRegistration {
    let receiver = Mutex<KeySink?>(nil)
    let closed = Mutex(0)
    let granted: Bool
    init(granted: Bool = true) { self.granted = granted }
    func register(_ receive: @escaping KeySink) throws -> any KeyRegistration {
        guard granted else { throw FreeglideError.permissionDenied }
        receiver.withLock { $0 = receive }
        return self
    }
    func close() { closed.withLock { $0 += 1 } }
    func send(_ kind: KeyInput.Kind, marker: Int64 = 0, repeated: Bool = false) {
        receiver.withLock { $0 }?(KeyInput(kind, marker: marker, repeated: repeated))
    }
}

private func recognizer(_ audio: AudioDouble, _ decoder: DecoderDouble = DecoderDouble(),
                        _ files: FileDouble = FileDouble()) -> LocalSpeech {
    LocalSpeech(input: audio, decoder: decoder, storage: files, transport: NoNetwork())
}

private func voice(_ frames: Int = 1_600) -> PCM {
    PCM((0..<frames).map { Float(sin(Double($0) * 0.12)) * 0.15 })
}

private func drain(_ stream: AsyncThrowingStream<TranscriptUpdate, Error>) async throws -> [TranscriptUpdate] {
    var results: [TranscriptUpdate] = []
    for try await result in stream { results.append(result) }
    return results
}

@MainActor private func eventually(_ condition: () async -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(3)
    while !(await condition()) {
        guard .now < limit else { throw FreeglideError.timeout }
        try await Task.sleep(for: .milliseconds(2))
    }
}

@MainActor func checkSpeech(_ suite: CheckSuite) async {
    await suite.check("Core doubles, permission and one final result") {
        let fake = FakeSpeech()
        let stop = StopSignal()
        let stream = try await fake.start()
        try await expectError(.busy) { _ = try await fake.start() }
        let events = try await fake.listen { stop.stop() }
        await fake.yield(.partial("Sø"))
        await fake.yield(.final("Søk"))
        await fake.yield(.final("Søk igjen"))
        await fake.yield(.escape)
        await fake.stopListening()
        var keys: [HotkeyEvent] = []
        for await key in events { keys.append(key) }
        try expect(try await drain(stream) == [.partial("Sø"), .final("Søk")])
        try expect(keys.map(\.kind) == [.escape] && stop.isStopped)
        try expect(await FakePermissions().status(.microphone) == .denied)
    }
    await suite.check("Default choice, optional engine and invalid language") {
        let real = LocalSpeech()
        let engine = WhisperDecoder()
        try expect(await real.model == .small)
        try expect(await LocalSpeech(model: .large).model == .large)
        try expect(SpeechModel.small.byteCount == 175_209_680 && SpeechModel.large.byteCount == 1_081_140_203)
        if engine.available {
            try await expectError(.unsupported) { try await engine.load(URL(filePath: "/synthetic"), language: "nb") }
            try await expectError(.noModel) { _ = try await engine.decode([0], stop: StopSignal()) }
        } else {
            try expect(await real.status() == .backendMissing)
            try await expectError(.unsupported) { try await real.prepare() }
        }
        _ = GlobalHotkey()
        let fake = recognizer(AudioDouble(), DecoderDouble(available: false))
        try expect(await fake.status() == .backendMissing)
        try await expectError(.unsupported) { try await fake.download { _ in } }
        try await expectError(.unsupported) { _ = try await fake.start() }
        let wrong = recognizer(AudioDouble(), DecoderDouble(language: "nb"))
        try await expectError(.unsupported) { try await wrong.prepare() }
    }
    await suite.check("Missing model, progress, warm-up without recording and model change") {
        let audio = AudioDouble(), decoder = DecoderDouble(), gate = StopSignal()
        let speech = recognizer(audio, decoder, FileDouble(present: false, wait: gate))
        try expect(await speech.status() == .modelMissing)
        try await expectError(.noModel) { try await speech.prepare() }
        try await expectError(.noModel) { _ = try await speech.start() }
        let changes = Mutex<[SpeechStatus]>([])
        let download = Task { try await speech.download { value in changes.withLock { $0.append(value) } } }
        defer { gate.stop() }
        let inProgress = SpeechStatus.downloading(received: 7, total: SpeechModel.small.byteCount)
        try await eventually { await speech.status() == inProgress }
        try await expectError(.busy) { try await speech.select(.large) }
        try await expectError(.busy) { try await speech.download { _ in } }
        gate.stop()
        try await download.value
        try expect(changes.withLock { $0 } == [.downloading(received: 0, total: SpeechModel.small.byteCount),
                                                inProgress, .ready])
        try await speech.prepare()
        try await speech.prepare()
        try expect(audio.sinks.withLock { $0.isEmpty })
        try expect(await decoder.loads == 1)
        try expect(await speech.status() == .ready)
        try await speech.select(.large)
        try await speech.select(.large)
        try expect(await speech.model == .large)
        try expect(await decoder.unloads == 1)
        try await speech.prepare()
        try expect(await decoder.loads == 2)
    }
    await suite.check("Microphone denied without a dialog") {
        let speech = recognizer(AudioDouble(denied: true))
        try await expectError(.permissionDenied) { _ = try await speech.start() }
        await speech.cancel()
        await speech.finish()
    }
    await suite.check("Empty audio, silence, faint noise, DC and broadband noise give no decoding") {
        let audio = AudioDouble(), decoder = DecoderDouble()
        let speech = recognizer(audio, decoder)
        for samples: [Float] in [[], Array(repeating: 0, count: 6400), Array(repeating: 0.3, count: 6400),
                                 (0..<6400).map { $0 % 2 == 0 ? 0.2 : -0.2 },
                                 (0..<6400).map { Float($0 % 12) * 0.0001 }] {
            let stream = try await speech.start()
            audio.emit(PCM(samples))
            await speech.finish()
            try await expectError(.noSpeech) { _ = try await drain(stream) }
        }
        try expect(await decoder.counts.isEmpty)
    }
    await suite.check("Wrong rate, stereo, NaN and too long audio discard the whole recording") {
        let audio = AudioDouble(), speech = recognizer(audio)
        let invalid: [(PCM, FreeglideError)] = [(PCM([1], rate: 44_100), .unsupported),
            (PCM([1], channels: 2), .unsupported), (PCM([.nan]), .noSpeech),
            (PCM(Array(repeating: 0, count: 240_001)), .limitExceeded)]
        for (pcm, error) in invalid {
            let stream = try await speech.start()
            audio.emit(voice())
            audio.emit(pcm)
            await speech.finish()
            try await expectError(error) { _ = try await drain(stream) }
        }
    }
    await suite.check("Overlapping revisions and the last incomplete audio block") {
        let audio = AudioDouble(), decoder = DecoderDouble(["Gå", "Gå til", "Gå tilbake"])
        let speech = recognizer(audio, decoder)
        let stream = try await speech.start()
        var iterator = stream.makeAsyncIterator()
        try await expectError(.busy) { _ = try await speech.start() }
        try await expectError(.busy) { try await speech.prepare() }
        audio.emit(voice(5_440))
        try expect(try await iterator.next() == .partial("Gå"))
        audio.emit(voice(4_160))
        try expect(try await iterator.next() == .partial("Gå til"))
        audio.emit(voice(123))
        await speech.finish()
        await speech.finish()
        await speech.cancel()
        try expect(try await iterator.next() == .final("Gå tilbake"))
        try expect(try await iterator.next() == nil)
        try expect(await decoder.counts == [5_440, 9_600, 9_723])
        try expect(audio.closes.withLock { $0 } == 1)
    }
    await suite.check("Nynorsk, dialect, negation, quotes and double commands are kept") {
        let commands = ["Ikkje trykk på Søk", "Æ vil åpne været i Tromsø", "Ikke stopp", "«stopp»",
                        "Skriv ordet stopp", "Rull ned og rull opp", "Stoppested", "Skriv æøå"]
        let audio = AudioDouble(), speech = recognizer(audio, DecoderDouble(commands))
        for command in commands {
            let stream = try await speech.start()
            audio.emit(voice())
            await speech.finish()
            try expect(try await drain(stream) == [.final(command)])
        }
    }
    await suite.check("Stop both in partial text and on release, then a new press") {
        let audio = AudioDouble(), speech = recognizer(audio, DecoderDouble(["STOPP!", "Stopp.", "Rull opp"]))
        let first = try await speech.start()
        audio.emit(voice(5_440))
        try expect(try await drain(first) == [.stopped])
        await speech.finish()
        let second = try await speech.start()
        audio.emit(voice())
        await speech.finish()
        try expect(try await drain(second) == [.stopped])
        let third = try await speech.start()
        audio.emit(PCM([.nan]), first: true)
        audio.emit(voice())
        await speech.finish()
        try expect(try await drain(third) == [.final("Rull opp")])
    }
    await suite.check("Empty text and decoder errors give no command") {
        for (output, error) in [([" \n"], FreeglideError.noSpeech), ([], .unavailable)] {
            let audio = AudioDouble(), speech = recognizer(audio, DecoderDouble(output))
            let stream = try await speech.start()
            audio.emit(voice())
            await speech.finish()
            try await expectError(error) { _ = try await drain(stream) }
        }
    }
    await suite.check("Esc before and after release while the decoder is busy. Late text is discarded") {
        for released in [false, true] {
            let gate = StopSignal(), stop = StopSignal(), source = KeysDouble()
            let hotkey = GlobalHotkey(source: source)
            let events = try await hotkey.listen { stop.stop() }
            let audio = AudioDouble(), decoder = DecoderDouble(["Slett alt", "Søk"], hold: gate)
            let speech = recognizer(audio, decoder)
            let stream = try await speech.start()
            audio.emit(voice(released ? 1_600 : 5_440))
            let pending = Task { if released { await speech.finish() } }
            defer { gate.stop() }
            try await eventually { await decoder.last != nil }
            source.send(.escape)
            try expect(stop.isStopped)
            await speech.cancel()
            try expect(await decoder.last?.isStopped == true)
            try expect(try await drain(stream) == [.stopped])
            let next = try await speech.start()
            gate.stop()
            await pending.value
            try await eventually { await decoder.completed == 1 }
            audio.emit(voice())
            await speech.finish()
            try expect(try await drain(next) == [.final("Søk")])
            await hotkey.stopListening()
            var keys = [HotkeyEvent]()
            for await event in events { keys.append(event) }
            try expect(keys.map(\.kind) == [.escape])
        }
    }
    await suite.check("Option+2 (@), a short press and an interrupted hold never record") {
        let source = KeysDouble(), hotkey = GlobalHotkey(source: source)
        let stream = try await hotkey.listen {}
        source.send(.talk(true))
        source.send(.talk(false))
        source.send(KeyInput.modifier(61, flags: CGEventFlags(rawValue: 0x40)))
        try await Task.sleep(for: .milliseconds(60))
        source.send(.external) // keyDown 2
        try await Task.sleep(for: .milliseconds(300))
        source.send(.talk(false))
        await hotkey.stopListening()
        var events = [HotkeyEvent.Kind]()
        for await key in stream { events.append(key.kind) }
        try expect(events == [.takeover])
    }
    await suite.check("All three talk keys wait for a hold. A key after the start cancels without final text") {
        for (key, code, flag) in [(TalkKey.rightOption, Int64(61), UInt64(0x40)),
                                  (.rightCommand, 54, 0x10), (.function, 63, CGEventFlags.maskSecondaryFn.rawValue)] {
            let source = KeysDouble(), hotkey = GlobalHotkey(source: source)
            await hotkey.selectKey(key)
            let stopped = StopSignal()
            let stream = try await hotkey.listen { stopped.stop() }
            let before = DispatchTime.now().uptimeNanoseconds
            source.send(KeyInput.modifier(code, flags: CGEventFlags(rawValue: flag)))
            try await Task.sleep(for: .milliseconds(340))
            source.send(.external)
            try expect(stopped.isStopped)
            source.send(KeyInput.modifier(code, flags: []))
            await hotkey.stopListening()
            var events = [HotkeyEvent]()
            for await key in stream { events.append(key) }
            try expect(events.map(\.kind) == [.down, .takeover], "\(key), \(events)")
            try expect(events[0].uptimeNS >= before && events[1].uptimeNS - events[0].uptimeNS >= 250_000_000)
        }
    }
    await suite.check("Talk key, repeats, own events, card, Esc, takeover and unregistration") {
        let source = KeysDouble(), hotkey = GlobalHotkey(source: source)
        let count = Mutex(0)
        let keys = try await hotkey.listen { count.withLock { $0 += 1 } }
        try await expectError(.busy) { _ = try await hotkey.listen {} }
        source.send(.talk(true))
        source.send(.talk(true))
        source.send(.escape, marker: InputMarker.synthetic)
        source.send(.external, repeated: true)
        try await Task.sleep(for: .milliseconds(320))
        source.send(.talk(false))
        source.send(.click(ownWindow: true))
        source.send(.talk(false))
        try expect(count.withLock { $0 } == 0)
        source.send(.escape)
        try expect(count.withLock { $0 } == 1)
        source.send(.click(ownWindow: false))
        source.send(.external)
        source.send(.lostTap)
        await hotkey.stopListening()
        await hotkey.stopListening()
        source.send(.escape)
        var recorded: [HotkeyEvent] = []
        for await key in keys { recorded.append(key) }
        try expect(recorded.map(\.kind) == [.down, .up, .escape, .takeover, .takeover, .takeover])
        try expect(count.withLock { $0 } == 4)
        try expect(source.closed.withLock { $0 } == 1)
        let next = try await hotkey.listen { count.withLock { $0 += 1 } }
        source.send(.talk(true))
        try await Task.sleep(for: .milliseconds(320))
        await hotkey.stopListening()
        for await key in next { try expect(key.kind == .down) }
        try expect(count.withLock { $0 } == 5)
        let denied = GlobalHotkey(source: KeysDouble(granted: false))
        try await expectError(.permissionDenied) { _ = try await denied.listen {} }
    }
    await suite.check("The first revision counts from the start of speech, also after silence") {
        let audio = AudioDouble(), decoder = DecoderDouble(["Start", "Start Notater"])
        let speech = recognizer(audio, decoder)
        let stream = try await speech.start()
        var iterator = stream.makeAsyncIterator()
        audio.emit(PCM(Array(repeating: 0, count: 8_000)))
        audio.emit(voice(4_160))
        try await Task.sleep(for: .milliseconds(20))
        try expect(await decoder.counts.isEmpty)
        audio.emit(voice(1_280))
        try expect(try await iterator.next() == .partial("Start"))
        audio.emit(voice(800))
        await speech.finish()
        try expect(try await iterator.next() == .final("Start Notater"))
        try expect(try await iterator.next() == nil)
    }
    await suite.check("AVAudioConverter turns 48 kHz stereo into 16 kHz mono and flushes the rest") {
        guard let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
              let target = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: stereo, to: target),
              let buffer = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 960),
              let data = buffer.floatChannelData else { throw FreeglideError.unsupported }
        buffer.frameLength = 960
        for index in 0..<960 {
            let sample = Float(sin(Double(index) * 0.04)) * 0.15
            data[0][index] = sample
            data[1][index] = sample
        }
        let received = Mutex<[Result<PCM, FreeglideError>]>([])
        let bridge = Conversion(converter) { output in received.withLock { $0.append(output) } }
        for _ in 0..<10 { bridge.feed(buffer) }
        bridge.finish()
        bridge.finish()
        let audio = try received.withLock { try $0.flatMap { try $0.get().samples } }
        try expect(abs(audio.count - 3_200) <= 1, "Wrong length after conversion, \(audio.count)")
        try expect(audio.contains { abs($0) > 0.02 })
    }
    await suite.check("On release the last covering text is reused, without another decoding") {
        let audio = AudioDouble(), decoder = DecoderDouble(["Ikke slett", "Slett"])
        let speech = recognizer(audio, decoder)
        let stream = try await speech.start()
        var iterator = stream.makeAsyncIterator()
        audio.emit(voice(5_440))
        try expect(try await iterator.next() == .partial("Ikke slett"))
        audio.emit(PCM(Array(repeating: 0, count: 4_800)))
        await speech.finish()
        try expect(try await iterator.next() == .final("Ikke slett"))
        try expect(try await iterator.next() == nil)
        try expect(await decoder.counts == [5_440])
    }
    await suite.check("A pause starts the last part while the key is held. A faint addition discards it") {
        let audio = AudioDouble(), decoder = DecoderDouble(["Betal", "Betal ikke", "Betal ikke nå"])
        let speech = recognizer(audio, decoder)
        let stream = try await speech.start()
        var iterator = stream.makeAsyncIterator()
        audio.emit(voice(5_440))
        try expect(try await iterator.next() == .partial("Betal"))
        audio.emit(voice(1_600))
        audio.emit(PCM(Array(repeating: 0, count: 640)))
        try await eventually { await decoder.completed == 2 }
        try expect(try await iterator.next() == .partial("Betal ikke"))
        audio.emit(PCM([0.0002]))
        await speech.finish()
        try expect(try await iterator.next() == .final("Betal ikke nå"))
        try expect(await decoder.counts == [5_440, 7_680, 7_681])
    }
    await suite.check("Release during the last computation shares the work. Cancellation discards late answers") {
        for cancel in [false, true] {
            let audio = AudioDouble(), gate = StopSignal()
            let decoder = DecoderDouble(["Ikke slett", "Slett"], hold: gate)
            let speech = recognizer(audio, decoder)
            let stream = try await speech.start()
            defer { gate.stop() }
            audio.emit(voice(5_440))
            try await eventually { await decoder.last != nil }
            let release = Task { await speech.finish() }
            try await eventually { audio.closes.withLock { $0 } == 1 }
            if cancel { await speech.cancel() }
            gate.stop()
            await release.value
            try expect(try await drain(stream) == [cancel ? .stopped : .final("Ikke slett")])
            try expect(await decoder.counts == [5_440])
            try expect(await decoder.last?.isStopped == true)
        }
    }
    await suite.check("New audio on release cancels outdated work and keeps the first word") {
        let audio = AudioDouble(), gate = StopSignal()
        let decoder = DecoderDouble(["Send", "Ikke send"], hold: gate)
        let speech = recognizer(audio, decoder)
        let stream = try await speech.start()
        defer { gate.stop() }
        audio.emit(voice(5_440))
        try await eventually { await decoder.last != nil }
        let old = await decoder.last
        audio.emit(voice(123))
        let release = Task { await speech.finish() }
        try await eventually { old?.isStopped == true }
        gate.stop()
        await release.value
        try expect(try await drain(stream) == [.final("Ikke send")])
        try expect(await decoder.counts == [5_440, 5_563])
    }
    await suite.check("An error after finished partial text overrides reuse on release") {
        let audio = AudioDouble(), decoder = DecoderDouble()
        let speech = recognizer(audio, decoder)
        let stream = try await speech.start()
        var iterator = stream.makeAsyncIterator()
        audio.emit(voice(5_440))
        try expect(try await iterator.next() == .partial("Trykk Søk"))
        audio.emit(PCM([.infinity]))
        await speech.finish()
        do { _ = try await iterator.next(); try expect(false) } catch FreeglideError.noSpeech { }
        try expect(await decoder.counts == [5_440])
    }
    await suite.check("The vocabulary corrects only one unambiguous word in a bounded command") {
        for (raw, expected) in [("Åpne Feinder.", "Åpne Finder."), ("Start Motater", "Start Notater"),
                                ("bytt til slekk!", "bytt til Slack!"), ("Åpne tekst Edit.", "Åpne TextEdit."),
                                ("Trikk søk", "Trykk søk"), ("Kliik Neste", "Klikk Neste")] {
            try expect(SpeechVocabulary.corrected(raw) == expected, raw)
        }
        try expect(SpeechVocabulary.uniqueNeighbor("klick", in: ["klikk", "click"]) == nil)
        try expect(SpeechVocabulary.uniqueNeighbor("trikk", in: ["trykk", "trakk"]) == nil)
        for text in ["", "Ikke slett", "IKKJE SLETT!", "Betal ikke", "Ikkje trikk søk", "Trikk nei",
                     "Klikk Ikke nå", "Trikk send", "Trikk slett", "Skriv Trikk søk", "Trikk «Søk»",
                     "Åpne notatet", "Åpne fiender", "Åpne finner", "Åpne kalendere",
                     "Åpne feil", "Åpne Mailen", "Åpne slett", "Åpne Finder", "Start Notater",
                     "Åpne slekk, nei", "Åpne feinder og slett", "Åpne  feinder", "Åpne feinder?",
                     "Åpne ikke", "Ikke åpne feinder", "Åpne feinder ikke", "Åpne feinder\u{200B}ikke",
                     "Åpne " + String(repeating: "a", count: 100)] {
            try expect(SpeechVocabulary.corrected(text) == text, text)
        }
    }
    #if !FREEGLIDE_SPEECH_ONLY
    await suite.check("The vocabulary exists in the public lookup of the language module") {
        for name in SpeechVocabulary.apps { try expect(KnownApps.bundleID(for: name) != nil, name) }
        for verb in ["rull", "gå til"] + SpeechVocabulary.commands { try expect(CommandSynonyms.canonicalVerb(verb) != nil, verb) }
    }
    #endif
    await suite.check("A half-second pause splits long utterances and keeps negation and raw partial text") {
        let audio = AudioDouble(), decoder = DecoderDouble(["Ikke", "åpne feinder", "åpne feinder nå"])
        let speech = recognizer(audio, decoder)
        let stream = try await speech.start()
        var iterator = stream.makeAsyncIterator()
        audio.emit(voice(32_000))
        try expect(try await iterator.next() == .partial("Ikke"))
        audio.emit(PCM(Array(repeating: 0, count: 8_000)))
        let continuation = voice(6_401).samples
        audio.emit(PCM(Array(continuation.prefix(320))))
        try await Task.sleep(for: .milliseconds(30))
        try expect(await decoder.counts == [32_000])
        audio.emit(PCM(Array(continuation.dropFirst(320))))
        try await eventually { await decoder.completed == 2 }
        try expect(try await iterator.next() == .partial("Ikke åpne feinder"))
        audio.emit(voice(123))
        await speech.finish()
        try expect(try await iterator.next() == .final("Ikke åpne feinder nå"))
        try expect(await decoder.counts == [32_000, 6_400, 6_523])
    }
    await suite.check("Silence with a faint sound in the middle of the pause is not a word boundary") {
        let audio = AudioDouble(), decoder = DecoderDouble(["Ikke", "Ikke slett"])
        let speech = recognizer(audio, decoder)
        let stream = try await speech.start()
        var iterator = stream.makeAsyncIterator()
        audio.emit(voice(32_000))
        try expect(try await iterator.next() == .partial("Ikke"))
        var gap = Array(repeating: Float(0), count: 8_000)
        gap[4_000] = 0.0002
        audio.emit(PCM(gap + voice(6_400).samples))
        try expect(try await iterator.next() == .partial("Ikke slett"))
        await speech.finish()
        try expect(try await iterator.next() == .final("Ikke slett"))
        try expect(await decoder.counts == [32_000, 46_400])
    }
    await suite.check("An unreadable continuation never gives the first half as the final command") {
        let audio = AudioDouble(), decoder = DecoderDouble(["Slett", ""])
        let speech = recognizer(audio, decoder)
        let stream = try await speech.start()
        var iterator = stream.makeAsyncIterator()
        audio.emit(voice(32_000))
        try expect(try await iterator.next() == .partial("Slett"))
        audio.emit(PCM(Array(repeating: 0, count: 8_000) + voice(6_400).samples))
        await speech.finish()
        do { _ = try await iterator.next(); try expect(false) } catch FreeglideError.noSpeech { }
        try expect(await decoder.counts == [32_000, 6_399])
    }
    await checkModelFiles(suite)
    await checkCardInput(suite)
    await checkEarlyMicrophone(suite)
}

// MARK: Interrupts and loading

/// A real event as the session tap would see it, aimed at a process. Made, never posted.
private func tapEvent(_ type: CGEventType, key: Int64 = 0, flags: CGEventFlags = [], target: Int64) throws -> CGEvent {
    let event: CGEvent?
    switch type {
    case .scrollWheel:
        event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -12, wheel2: 0, wheel3: 0)
    case .leftMouseDown, .rightMouseDown:
        event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 400, y: 300),
                        mouseButton: type == .leftMouseDown ? .left : .right)
    default:
        event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: type == .keyDown)
        event?.type = type
    }
    guard let event else { throw FreeglideError.unavailable }
    event.flags = flags
    event.setIntegerValueField(.keyboardEventKeycode, value: key)
    event.setIntegerValueField(.eventTargetUnixProcessID, value: target)
    return event
}

@MainActor private func checkCardInput(_ suite: CheckSuite) async {
    let own: Int64 = 4_242, other: Int64 = 515
    let classify = { (event: CGEvent) in KeyInput.classify(event.type, event, own: own) }
    // Left Shift, left Option, left Control and left Command, with the device bits macOS sets.
    let modifiers: [(Int64, UInt64)] = [(56, 0x20002), (58, 0x80020), (59, 0x40001), (55, 0x100008)]

    await suite.check("Real events: scrolling, keys in our own card and modifiers are classified, all else is another app") {
        for (code, flags) in modifiers {
            let kind = classify(try tapEvent(.flagsChanged, key: code, flags: CGEventFlags(rawValue: flags), target: other))
            guard case .modifier? = kind else { throw CheckFailure(description: "Key \(code) gave \(String(describing: kind))") }
        }
        guard case .own? = classify(try tapEvent(.scrollWheel, target: own)),
              case .external? = classify(try tapEvent(.scrollWheel, target: other)),
              case .own? = classify(try tapEvent(.keyDown, key: 49, target: own)),
              case .external? = classify(try tapEvent(.keyDown, key: 49, target: other)),
              case .escape? = classify(try tapEvent(.keyDown, key: 53, target: own)),
              case .escape? = classify(try tapEvent(.keyDown, key: 53, target: other)),
              case .click(ownWindow: true)? = classify(try tapEvent(.leftMouseDown, target: own)),
              case .click(ownWindow: false)? = classify(try tapEvent(.leftMouseDown, target: other)),
              case .own? = classify(try tapEvent(.rightMouseDown, target: own)),
              case .external? = classify(try tapEvent(.rightMouseDown, target: 0))
        else { throw CheckFailure(description: "Wrong category") }
        let repeated = try tapEvent(.keyDown, key: 49, target: other)
        repeated.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        try expect(classify(repeated) == nil, "Repeated characters must not count")
        // The talk key alone is still the talk key, also with its device bit.
        guard case .talk(true, .rightOption)? = classify(try tapEvent(.flagsChanged, key: 61,
                                                                       flags: CGEventFlags(rawValue: 0x80040), target: other))
        else { throw CheckFailure(description: "Right Option did not become the talk key") }
    }

    await suite.check("While the card waits: scrolling, Shift, Option, Control and Command do not interrupt, a key does") {
        let waiting = ApprovalWait()
        let source = KeysDouble(), hotkey = GlobalHotkey(source: source, waiting: waiting)
        let count = Mutex(0)
        let stream = try await hotkey.listen { count.withLock { $0 += 1 } }
        waiting.set(true)
        for (code, flags) in modifiers {
            source.send(KeyInput.modifier(code, flags: CGEventFlags(rawValue: flags)))
            source.send(KeyInput.modifier(code, flags: []))
        }
        // The other talk key, released and pressed, is a modifier too.
        source.send(KeyInput.modifier(54, flags: CGEventFlags(rawValue: 0x100010)))
        source.send(KeyInput.modifier(54, flags: []))
        source.send(.own)   // scroll or Space in the card
        source.send(.click(ownWindow: true))
        try expect(count.withLock { $0 } == 0, "The card was interrupted by something that does not reach another app")
        source.send(.external) // a key typed into the other app
        try expect(count.withLock { $0 } == 1)
        source.send(.click(ownWindow: false))
        try expect(count.withLock { $0 } == 2)
        await hotkey.stopListening()
        var events = [HotkeyEvent.Kind]()
        for await event in stream { events.append(event.kind) }
        try expect(events == [.takeover, .takeover], "\(events)")
    }

    await suite.check("Without a card a modifier still interrupts, and while the talk key is held everything is a chord") {
        let waiting = ApprovalWait()
        let source = KeysDouble(), hotkey = GlobalHotkey(source: source, waiting: waiting)
        let count = Mutex(0)
        let stream = try await hotkey.listen { count.withLock { $0 += 1 } }
        // During delivery a held modifier could change what a synthetic key means. Keep stopping.
        source.send(KeyInput.modifier(56, flags: CGEventFlags(rawValue: 0x20002)))
        try expect(count.withLock { $0 } == 1)
        waiting.set(true)
        source.send(.talk(true))
        for kind in [KeyInput.Kind.own, .click(ownWindow: true), .modifier] {
            source.send(kind)
        }
        try expect(count.withLock { $0 } == 4, "While the talk key is held, another key is a chord")
        await hotkey.stopListening()
        var events = [HotkeyEvent.Kind]()
        for await event in stream { events.append(event.kind) }
        try expect(events == [.takeover, .takeover, .takeover, .takeover])
    }

    await suite.check("Clicks and keys in a system dialog or another app still stop, also while the card waits") {
        let waiting = ApprovalWait()
        let source = KeysDouble(), hotkey = GlobalHotkey(source: source, waiting: waiting)
        let count = Mutex(0)
        let stream = try await hotkey.listen { count.withLock { $0 += 1 } }
        waiting.set(true)
        // A dialog from another process, «Tillat» included, is input in another app. Access is given in Settings.
        for event in [try tapEvent(.leftMouseDown, target: other), try tapEvent(.keyDown, key: 36, target: other),
                      try tapEvent(.scrollWheel, target: other), try tapEvent(.rightMouseDown, target: 0)] {
            guard let kind = classify(event) else { throw CheckFailure(description: "No category") }
            source.send(kind)
        }
        try expect(count.withLock { $0 } == 4)
        await hotkey.stopListening()
        for await _ in stream {}
    }
}

/// Model storage that takes a while to verify, like the first load after a download.
private actor SlowModels: ModelStorage {
    let gate: StopSignal
    init(_ gate: StopSignal) { self.gate = gate }
    func verified(_ spec: ModelSpec) async throws -> URL {
        while !gate.isStopped { try await Task.sleep(for: .milliseconds(1)) }
        return URL(filePath: "/synthetic")
    }
    func install(_ spec: ModelSpec, via transport: any ModelTransport,
                 progress: @escaping SpeechProgress) async throws {}
}

@MainActor private func checkEarlyMicrophone(_ suite: CheckSuite) async {
    await suite.check("First command after a download: the microphone is open while the model loads, no words are lost") {
        let gate = StopSignal(), audio = AudioDouble(), decoder = DecoderDouble(["Åpne Kalkulator"])
        let speech = LocalSpeech(input: audio, decoder: decoder, storage: SlowModels(gate), transport: NoNetwork())
        // The app prepares the model right after the download. The person presses the key meanwhile.
        let warming = Task { try await speech.prepare() }
        try await Task.sleep(for: .milliseconds(20))
        let started = Task { try await speech.start() }
        try await eventually { audio.sinks.withLock { !$0.isEmpty } }
        // «Åpne» is said while the model is still loading.
        audio.emit(voice(16_000))
        try expect(await decoder.loads == 0, "The model must still be loading")
        gate.stop()
        let stream = try await started.value
        try await warming.value
        audio.emit(voice(8_000))
        await speech.finish()
        let updates = try await drain(stream)
        try expect(updates.last == .final("Åpne Kalkulator"), "\(updates)")
        let counts = await decoder.counts
        try expect(counts.first == 16_000 && counts.last == 24_000, "The audio from the loading time must be included: \(counts)")
        try expect(await decoder.loads == 1)
    }
    await suite.check("Stop or an error while the model loads closes the microphone") {
        let gate = StopSignal(), audio = AudioDouble()
        let speech = LocalSpeech(input: audio, decoder: DecoderDouble(), storage: SlowModels(gate), transport: NoNetwork())
        let warming = Task { try await speech.prepare() }
        try await Task.sleep(for: .milliseconds(20))
        let started = Task { try await speech.start() }
        try await eventually { audio.sinks.withLock { !$0.isEmpty } }
        await speech.cancel()
        gate.stop()
        do { _ = try await started.value; try expect(false, "Skulle vært stoppet") } catch FreeglideError.cancelled {}
        try await warming.value
        try expect(audio.closes.withLock { $0 } == 1)

        let missing = AudioDouble()
        let none = LocalSpeech(input: missing, decoder: DecoderDouble(), storage: FileDouble(present: false),
                               transport: NoNetwork())
        try await expectError(.noModel) { _ = try await none.start() }
        try expect(missing.sinks.withLock { $0.isEmpty }, "The microphone is not opened when the model is missing")
        let denied = LocalSpeech(input: AudioDouble(denied: true), decoder: DecoderDouble(), storage: FileDouble(),
                                 transport: NoNetwork())
        try await expectError(.permissionDenied) { _ = try await denied.start() }
        let noBackend = AudioDouble()
        let unsupported = LocalSpeech(input: noBackend, decoder: DecoderDouble(available: false), storage: FileDouble(),
                                      transport: NoNetwork())
        try await expectError(.unsupported) { _ = try await unsupported.start() }
        try expect(noBackend.sinks.withLock { $0.isEmpty }, "Without a speech engine the microphone is not opened")
    }
}
