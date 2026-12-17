import AVFoundation
import Foundation
import FreeglideCore
import Synchronization

package struct PCM: Sendable {
    package let samples: [Float]
    let rate: Double
    let channels: Int
    package init(_ samples: [Float], rate: Double = 16_000, channels: Int = 1) {
        self.samples = samples
        self.rate = rate
        self.channels = channels
    }
}

package typealias AudioSink = @Sendable (Result<PCM, FreeglideError>) -> Void
package protocol Recording: Sendable {
    func close()
}

package protocol RecordingInput: Sendable {
    func open(_ sink: @escaping AudioSink) throws -> any Recording
}

struct Microphone: RecordingInput {
    func open(_ sink: @escaping AudioSink) throws -> any Recording {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw FreeglideError.permissionDenied }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let native = input.outputFormat(forBus: 0)
        guard native.sampleRate >= 8_000, native.sampleRate <= 192_000, native.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: native, to: format) else { throw FreeglideError.unsupported }
        let tap = Conversion(converter, sink: sink)
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(native.sampleRate / 50), format: nil) {
            buffer, _ in tap.feed(buffer)
        }
        let recording = MicrophoneRecording(engine: engine, conversion: tap)
        do { try recording.start() }
        catch {
            recording.close()
            throw FreeglideError.unavailable
        }
        return recording
    }
}

// The engine never crosses the lock boundary. Only the owner of close() removes the tap.
private final class MicrophoneRecording: Recording {
    private let engine: Mutex<AVAudioEngine?>
    private let conversion: Conversion
    init(engine: sending AVAudioEngine, conversion: Conversion) {
        self.engine = Mutex(engine)
        self.conversion = conversion
    }
    deinit { close() }
    func start() throws {
        try engine.withLock { active in
            guard let active else { throw FreeglideError.unavailable }
            try active.start()
        }
    }
    func close() {
        engine.withLock { active in
            guard let value = active else { return }
            value.inputNode.removeTap(onBus: 0)
            value.stop()
            conversion.finish()
            active = nil
        }
    }
}

package final class Conversion: Sendable {
    private let converter: Mutex<AVAudioConverter?>
    private let sink: AudioSink

    package init(_ source: sending AVAudioConverter, sink: @escaping AudioSink) {
        converter = Mutex(source)
        self.sink = sink
    }

    package func finish() { feed(nil) }

    package func feed(_ buffer: AVAudioPCMBuffer?) {
        converter.withLock { current in
            guard let value = current else { return }
            if let buffer, !value.inputFormat.isEqual(buffer.format) {
                current = nil
                sink(.failure(.unsupported))
                return
            }
            let source = ConverterSource(buffer)
            repeat {
                guard let output = AVAudioPCMBuffer(pcmFormat: value.outputFormat, frameCapacity: 4096) else {
                    current = nil
                    sink(.failure(.unavailable))
                    return
                }
                var error: NSError?
                let status = value.convert(to: output, error: &error) { _, flag in source.read(flag) }
                if status == .error || error != nil || output.floatChannelData == nil {
                    current = nil
                    sink(.failure(.unavailable))
                    return
                }
                if output.frameLength > 0, let data = output.floatChannelData {
                    sink(.success(PCM(Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength))))))
                }
                if status != .haveData || output.frameLength == 0 { break }
            } while true
            if buffer == nil { current = nil }
        }
    }
}

// AVAudioConverter invokes this input block synchronously inside convert(), under the
// Conversion lock. A tap buffer is borrowed only for this call and consumed exactly once.
private final class ConverterSource: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer?
    private var supplied = false
    init(_ buffer: AVAudioPCMBuffer?) { self.buffer = buffer }
    func read(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer else { status.pointee = .endOfStream; return nil }
        guard !supplied else { status.pointee = .noDataNow; return nil }
        supplied = true
        status.pointee = .haveData
        return buffer
    }
}

/// A full utterance is bounded, never silently truncated. Even a short negation before
/// the first loud syllable must remain in every overlapping decoding window.
final class Utterance: Sendable {
    static let quietPeak: Float = 0.0001

    /// Split only at a long, essentially silent gap after an already decoded
    /// prefix. Keep the whole recording for a short or unvoiced continuation.
    static func resumption(_ samples: [Float], after end: Int) -> Int? {
        let gap = 8_000
        guard samples.count > end + gap,
              let first = samples[end...].firstIndex(where: { abs($0) > quietPeak }),
              first >= end + gap else { return nil }
        return first
    }

    static func voicedTail(_ samples: [Float], from first: Int) -> Bool {
        guard samples.count - first >= 5_440 else { return false }
        var tail = State()
        tail.samples = Array(samples[first...])
        tail.analyze(flush: true)
        return tail.voicedBlocks >= 4
    }

    private struct State {
        var samples: [Float] = []
        var error: FreeglideError?
        var sealed = false
        var analyzed = 0
        var voicedBlocks = 0
        var firstVoice = 0
        var lastVoice = 0
        var lastRequest = 0
        var lastSound = 0

        mutating func analyze(flush: Bool) {
            while samples.count - analyzed >= 320 || (flush && analyzed < samples.count) {
                let upper = min(analyzed + 320, samples.count)
                let block = samples[analyzed..<upper]
                analyzed = upper
                guard block.count >= 80 else { continue }
                var power: Float = 0, mean: Float = 0, crossings = 0
                var previous: Float = 0
                for x in block {
                    power += x * x
                    mean += x
                    if x.sign != previous.sign { crossings += 1 }
                    previous = x
                }
                let count = Float(block.count)
                let variance = power / count - (mean / count) * (mean / count)
                // Reject silence, DC bias, isolated impulses and unvoiced broadband noise.
                if variance >= 0.000025 && crossings >= 2 && crossings < block.count / 3 {
                    if voicedBlocks == 0 { firstVoice = upper - block.count }
                    voicedBlocks += 1
                    lastVoice = upper
                }
            }
        }
    }
    private let state = Mutex(State())

    /// Return true only when a new revision or a terminal failure needs attention.
    func receive(_ input: Result<PCM, FreeglideError>) -> Bool {
        state.withLock { value in
            guard !value.sealed, value.error == nil else { return false }
            switch input {
            case .failure(let error): value.error = error
            case .success(let pcm):
                guard pcm.rate == 16_000, pcm.channels == 1 else { value.error = .unsupported; return true }
                guard pcm.samples.count <= 16_000 * 15 - value.samples.count else {
                    value.error = .limitExceeded
                    return true
                }
                guard pcm.samples.allSatisfy(\.isFinite) else { value.error = .noSpeech; return true }
                // Much stricter than voice detection. Even a weak consonant or a
                // single new non-silent sample invalidates a speculative transcript.
                if let last = pcm.samples.lastIndex(where: { abs($0) > Self.quietPeak }) {
                    value.lastSound = value.samples.count + last + 1
                }
                value.samples.append(contentsOf: pcm.samples)
                value.analyze(flush: false)
                // At 260 ms both "start" and "stopp" decoded as stop in the Nora probe.
                // Count from voice onset, not key-down. Subsequent windows advance 260 ms.
                let next = value.lastRequest == 0 ? value.firstVoice + 17 * 320 : value.lastRequest + 13 * 320
                let periodic = value.lastVoice > value.lastRequest && value.analyzed >= next
                // When the speaker pauses, finish the last portion without waiting
                // for another 260 ms tick. Keep recording in case speech resumes.
                let pause = value.lastSound > value.lastRequest && value.analyzed - value.lastSound >= 640
                guard value.voicedBlocks >= 4, value.analyzed >= value.firstVoice + 17 * 320,
                      periodic || pause else { return false }
                value.lastRequest = value.analyzed
            }
            return true
        }
    }

    /// True when there is speech or a failure to act on. Used once, for audio that arrived while the model loaded.
    var needsAttention: Bool { state.withLock { $0.error != nil || $0.voicedBlocks >= 4 } }

    func snapshot(final: Bool) throws -> (samples: [Float], lastSound: Int) {
        try state.withLock {
            if let error = $0.error { throw error }
            if final {
                $0.sealed = true
                $0.analyze(flush: true)
            }
            guard $0.voicedBlocks >= 4 else { throw FreeglideError.noSpeech }
            return ($0.samples, $0.lastSound)
        }
    }
}
