import AVFoundation
import Darwin
import Foundation
import FreeglideCore
import FreeglideSpeech
import Synchronization

// Synthetic audio only. No event tap, permission prompt, routing or real action.
private final class Replay: RecordingInput, Recording {
    let receiver = Mutex<AudioSink?>(nil)
    func open(_ sink: @escaping AudioSink) throws -> any Recording {
        receiver.withLock { $0 = sink }
        return self
    }
    func close() { receiver.withLock { $0 = nil } }

    func play(_ audio: [Float], paced: Bool) async throws {
        let start = ContinuousClock.now
        for index in stride(from: 0, to: audio.count, by: 320) {
            let end = min(index + 320, audio.count)
            if paced { try await Task.sleep(until: start + .microseconds(end * 1_000_000 / 16_000)) }
            guard let sink = receiver.withLock({ $0 }) else { return }
            sink(.success(PCM(Array(audio[index..<end]))))
        }
    }
}

// Count model passes without storing audio or altering the recognizer.
private final class PassCounter: SpeechDecoder {
    let engine = WhisperDecoder()
    private let count = Mutex(0)
    var calls: Int { count.withLock { $0 } }
    var available: Bool { engine.available }
    func load(_ file: URL, language: String) async throws { try await engine.load(file, language: language) }
    func decode(_ samples: [Float], stop: StopSignal) async throws -> String {
        count.withLock { $0 += 1 }
        return try await engine.decode(samples, stop: stop)
    }
    func unload() async { await engine.unload() }
}

private struct Offline: ModelStorage, ModelTransport {
    let url: URL
    let spec: ModelSpec
    func verified(_ ignored: ModelSpec) async throws -> URL {
        try DiskModels.verify(url, spec: spec)
        return url
    }
    func install(_ spec: ModelSpec, via transport: any ModelTransport,
                 progress: @escaping SpeechProgress) async throws { throw FreeglideError.unsupported }
    func fetch(_ request: URLRequest, into destination: ModelTransfer) async throws { throw FreeglideError.unsupported }
}

private func memory() throws -> (now: UInt64, peak: UInt64) {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
    }
    guard result == 0 else { throw FreeglideError.unavailable }
    return (info.ri_phys_footprint, info.ri_lifetime_max_phys_footprint)
}

private func readWAV(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    guard format.sampleRate == 16_000, format.channelCount == 1, (1...240_000).contains(file.length),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))
    else { throw FreeglideError.unsupported }
    try file.read(into: buffer)
    guard let data = buffer.floatChannelData else { throw FreeglideError.noSpeech }
    return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
}

private func words(_ text: String) -> [String] {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
}

private func distance(_ source: [String], _ hypothesis: [String]) -> Int {
    var costs = Array(0...hypothesis.count)
    for (i, word) in source.enumerated() {
        var next = [i + 1]
        for (j, token) in hypothesis.enumerated() {
            next.append(min(costs[j] + (token == word ? 0 : 1), costs[j + 1] + 1, next[j] + 1))
        }
        costs = next
    }
    return costs[hypothesis.count]
}

private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
private func ms(_ start: UInt64) -> Double { Double(now() - start) / 1e6 }

@main enum Benchmark {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 5, ["small", "large", "turbo"].contains(args[1]) else { throw FreeglideError.invalidCommand }
        let model = SpeechModel(rawValue: args[1])
        let spec = model?.spec ??
            ModelSpec(repository: "turbo", revision: "local", bytes: 574_041_195,
                      digest: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2")
        guard ["paced", "burst", "pause"].contains(args[4]) else { throw FreeglideError.invalidCommand }
        let paced = args[4] != "burst"
        let holdMS = args[4] == "pause" ? 240 : 0
        let directory = URL(filePath: args[3], directoryHint: .isDirectory)
        let corpus = try String(contentsOf: directory.appending(path: "commands.txt"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        guard corpus.count == 68 else { throw FreeglideError.invalidCommand }
        let replay = Replay()
        let offline = Offline(url: URL(filePath: args[2]), spec: spec)
        let counter = PassCounter()
        let service = LocalSpeech(model: model ?? .large, input: replay, decoder: counter,
                                  storage: offline, transport: offline)
        let base = try memory()
        let before = now()
        try await service.prepare()
        print("model=\(args[1]) paced=\(paced) hold_ms=\(holdMS) prepare_ms=\(ms(before)) base=\(base) warm=\(try memory())")
        var errors = 0, total = 0, hits = 0, failures = 0, stops = 0, revisions = 0
        var reused = 0
        var times = [Double]()
        func summary() throws {
            let sorted = times.sorted()
            func percentile(_ p: Double) -> Double { sorted[Int(ceil(Double(sorted.count) * p)) - 1] }
            print("errors=\(errors)/\(total) WER=\(Double(errors) / Double(total)) exact=\(hits)/\(times.count)",
                  "failures=\(failures) stops=\(stops) buffered_revisions=\(revisions) reused_finals=\(reused)")
            print("p50_ms=\(percentile(0.50)) p95_ms=\(percentile(0.95)) footprint_bytes=\(try memory())")
        }
        for (index, reference) in corpus.enumerated() {
            var audio = try readWAV(directory.appending(path: "\(index).wav"))
            if holdMS > 0 { audio.append(contentsOf: repeatElement(0, count: holdMS * 16)) }
            let stream = try await service.start()
            try await replay.play(audio, paced: paced)
            let atRelease = counter.calls
            let release = now()
            await service.finish()
            var result = ""
            do {
                for try await update in stream {
                    switch update {
                    case .partial: revisions += 1
                    case .stopped: result = "stopp"; stops += 1
                    case .final(let text):
                        result = text
                        if counter.calls == atRelease { reused += 1 }
                    }
                }
            } catch { failures += 1 }
            let elapsed = ms(release)
            times.append(elapsed)
            let expected = words(reference), actual = words(result)
            let edits = distance(expected, actual)
            errors += edits
            total += expected.count
            if edits == 0 { hits += 1 }
            let rendered = result.components(separatedBy: .newlines).joined(separator: " ")
                .replacingOccurrences(of: "\t", with: " ")
            print("\(index + 1)\t\(reference)\t\(rendered)\t\(edits)\t\(elapsed)")
            if index == 47 { try summary() }
            fflush(nil)
        }
        try summary()
    }
}
