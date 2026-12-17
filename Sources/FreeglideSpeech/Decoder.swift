import Foundation
import FreeglideCore
#if FREEGLIDE_WITH_WHISPER
import whisper
#endif

package protocol SpeechDecoder: Sendable {
    var available: Bool { get }
    func load(_ file: URL, language: String) async throws
    func decode(_ samples: [Float], stop: StopSignal) async throws -> String
    func unload() async
}

/// A single actor owns all calls on the C context. Capture and hotkey callbacks never
/// need this actor, including while whisper_full is running on the device.
package actor WhisperDecoder: SpeechDecoder {
    package init() {}
    #if FREEGLIDE_WITH_WHISPER
    private var context: OpaquePointer?
    private var hints: OpeningHints?
    private static let quiet: Void = {
        whisper_log_set({ _, _, _ in }, nil)
    }()
    isolated deinit { if let context { whisper_free(context) } }

    package nonisolated var available: Bool { whisper_lang_id("no") >= 0 }

    package func unload() {
        if let context { whisper_free(context) }
        hints = nil
        context = nil
    }

    package func load(_ file: URL, language: String) throws {
        guard language == "no", available else { throw FreeglideError.unsupported }
        _ = Self.quiet
        unload()
        var options = whisper_context_default_params()
        options.use_gpu = true
        guard let loaded = whisper_init_from_file_with_params(file.path, options) else { throw FreeglideError.noModel }
        context = loaded
        guard whisper_is_multilingual(loaded) != 0 else {
            unload()
            throw FreeglideError.unsupported
        }
        hints = OpeningHints(loaded)
        do { _ = try transcribe([Float](repeating: 0, count: 16_000), stop: StopSignal()) }
        catch { unload(); throw error }
    }

    package func decode(_ samples: [Float], stop: StopSignal) throws -> String {
        guard !samples.isEmpty, samples.count <= 240_000 else { throw FreeglideError.noSpeech }
        return try transcribe(samples, stop: stop)
    }

    private func transcribe(_ samples: [Float], stop: StopSignal) throws -> String {
        guard let context else { throw FreeglideError.noModel }
        guard !stop.isStopped, !Task.isCancelled else { throw FreeglideError.cancelled }
        var options = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        options.n_threads = 2
        options.print_realtime = false
        options.print_progress = false
        options.print_special = false
        options.print_timestamps = false
        options.translate = false
        options.detect_language = false
        options.no_context = true
        options.no_timestamps = true
        options.single_segment = true
        options.temperature = 0
        options.temperature_inc = 0
        options.greedy.best_of = 1
        options.suppress_nst = true
        if let hints {
            options.logits_filter_callback_user_data = Unmanaged.passUnretained(hints).toOpaque()
            options.logits_filter_callback = { _, _, tokens, count, logits, data in
                guard let data, let logits, count >= 0, count < 4 else { return }
                let hints = Unmanaged<OpeningHints>.fromOpaque(data).takeUnretainedValue()
                var prefix: [Int32] = []
                if let tokens {
                    for index in 0..<Int(count) { prefix.append(tokens[index].id) }
                }
                guard let matches = hints.next[prefix] else { return }
                for id in matches { logits[Int(id)] += 3.5 }
            }
        }
        options.abort_callback_user_data = Unmanaged.passUnretained(stop).toOpaque()
        options.abort_callback = { pointer in
            guard let pointer else { return true }
            return Unmanaged<StopSignal>.fromOpaque(pointer).takeUnretainedValue().isStopped
        }
        // Short commands still need at least one second of audio for whisper.cpp.
        // A short left margin keeps word-initial consonants away from the
        // boundary of the first analysis window. Never trim the original audio.
        var audio = [Float](repeating: 0, count: 3_840)
        audio.append(contentsOf: samples)
        if audio.count < 16_000 {
            audio.append(contentsOf: repeatElement(0, count: 16_000 - audio.count))
        }
        let result = "no".withCString { language in
            options.language = language
            return SpeechVocabulary.prompt.withCString { prompt in
                options.initial_prompt = prompt
                return audio.withUnsafeBufferPointer { input in
                    whisper_full(context, options, input.baseAddress, Int32(input.count))
                }
            }
        }
        guard !stop.isStopped, !Task.isCancelled else { throw FreeglideError.cancelled }
        guard result == 0 else { throw FreeglideError.unavailable }
        guard whisper_full_lang_id(context) == whisper_lang_id("no") else { throw FreeglideError.unsupported }
        var text = ""
        for index in 0..<whisper_full_n_segments(context) {
            guard let bytes = whisper_full_get_segment_text(context, index),
                  let segment = String(validatingCString: bytes) else { throw FreeglideError.unavailable }
            text += segment
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #else
    package nonisolated var available: Bool { false }
    package func load(_ file: URL, language: String) throws { throw FreeglideError.unsupported }
    package func unload() {}
    package func decode(_ samples: [Float], stop: StopSignal) throws -> String { throw FreeglideError.unsupported }
    #endif
}

#if FREEGLIDE_WITH_WHISPER
/// Tokenize once per verified model. Only the start of a command gets a soft
/// preference. No forced completions, no changes to subsequent words.
private final class OpeningHints {
    let next: [[Int32]: Set<Int32>]

    init(_ context: OpaquePointer) {
        var table: [[Int32]: Set<Int32>] = [:]
        var tokens = [Int32](repeating: 0, count: 16)
        let vocabulary = whisper_n_vocab(context)
        for phrase in SpeechVocabulary.openings {
            let count = whisper_tokenize(context, " " + phrase, &tokens, 16)
            guard count > 0, count <= 16 else { continue }
            var prefix = [Int32]()
            for id in tokens.prefix(Int(count)) {
                guard id >= 0, id < vocabulary else { break }
                table[prefix, default: []].insert(id)
                prefix.append(id)
            }
        }
        next = table
    }
}
#endif
