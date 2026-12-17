import Foundation
import FreeglideCore

enum TextChunks {
    // Keep a conservative UTF-16 budget even for emoji and combining sequences.
    private static let unitLimit = 20
    private static let characterLimit = 16

    /// Check the *whole* command before the first edit. Each boundary is a Character index
    /// into the unchanged input, so slicing also preserves the original normalization.
    static func boundaries(in text: String, stop: StopSignal) throws -> [String.Index] {
        guard !text.isEmpty else { throw FreeglideError.invalidCommand }
        var ends: [String.Index] = []
        var units = 0
        var characters = 0
        for index in text.indices {
            guard !stop.isStopped, !Task.isCancelled else { throw FreeglideError.cancelled }
            let character = text[index]
            guard !character.unicodeScalars.contains(where: {
                $0.properties.generalCategory == .control || CharacterSet.newlines.contains($0)
            }) else { throw FreeglideError.invalidCommand }
            let length = character.utf16.count
            guard length <= unitLimit else { throw FreeglideError.limitExceeded }
            if characters == characterLimit || units + length > unitLimit {
                ends.append(index)
                characters = 0
                units = 0
            }
            units += length
            characters += 1
        }
        ends.append(text.endIndex)
        return ends
    }
}
