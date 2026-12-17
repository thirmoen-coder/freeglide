import Foundation
import CryptoKit

/// In-memory only. No field values in the snapshot, planner, recipe or activity log.
/// Equality covers the full UTF-8 payload, even beyond the preview on the card.
public struct Consequence: Equatable, Sendable {
    public enum Operation: Equatable, Sendable {
        case sendMail(to: [String], cc: [String], subject: String, content: String)
        case trashFile(String)
        case deleteNote(String)
        case payment(recipient: String, amount: Decimal, currency: String)
    }

    public let operation: Operation
    public let bundleID: String
    public let canUndo: Bool
    private let digest: Data

    package init?(_ operation: Operation, bundleID: String, observedValues: [String] = []) {
        self.bundleID = bundleID
        func safe(_ value: String, limit: Int) -> Bool {
            !value.isEmpty && value.utf8.count <= limit &&
            value.trimmingCharacters(in: .whitespacesAndNewlines) == value &&
            value.unicodeScalars.allSatisfy {
                !$0.properties.isDefaultIgnorableCodePoint &&
                !CharacterSet.controlCharacters.union(.newlines).contains($0)
            }
        }
        func preview(_ value: String, limit: Int) -> String {
            String(value.prefix(limit)) + (value.count > limit ? "…" : "")
        }
        let payload: [String]
        switch operation {
        case let .sendMail(to, cc, subject, body):
            let addresses = to + cc
            guard bundleID == "com.apple.mail", !to.isEmpty, addresses.count <= 8,
                  addresses.allSatisfy({ address in
                      safe(address, limit: 254) &&
                      address.range(of: #"^[A-Za-z0-9_%+.-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#,
                                    options: .regularExpression) != nil
                  }), safe(subject, limit: 1024), body.utf8.count <= 65_536,
                  !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self.operation = .sendMail(to: to, cc: cc, subject: preview(subject, limit: 96),
                                       content: preview(body, limit: 240))
            canUndo = false
            payload = [String(to.count)] + addresses + [subject, body]
        case .trashFile(let name), .deleteNote(let name):
            guard safe(name, limit: 512), !name.contains("…") else { return nil }
            if case .trashFile = operation {
                guard bundleID == "com.apple.finder" else { return nil }
            } else if bundleID != "com.apple.Notes" { return nil }
            self.operation = operation
            canUndo = true
            payload = [name]
        case let .payment(recipient, amount, currency):
            // No live payment adapters in v1.
            guard bundleID == Brand.fixtureBundleID, safe(recipient, limit: 128),
                  amount > 0, currency == "NOK" else { return nil }
            self.operation = operation
            canUndo = false
            payload = [recipient, String(describing: amount), currency]
        }
        var hash = SHA256()
        for value in payload + observedValues {
            hash.update(data: Data("\(value.utf8.count):".utf8))
            hash.update(data: Data(value.utf8))
        }
        digest = Data(hash.finalize())
    }

    public func matches(_ proposal: PreparedAction) -> Bool {
        guard bundleID == proposal.snapshot.binding.bundleID, let item = proposal.target,
              !proposal.snapshot.isRestricted, !item.isProtected, item.isEnabled,
              proposal.snapshot.warnings.allSatisfy({ $0 == item.label }),
              proposal.step.expected == .activationObserved else { return false }
        switch proposal.step.action {
        case .press where item.role == .button: break
        case .menu where item.role == .menuItem: break
        default: return false
        }
        let label = item.label.lowercased()
        switch operation {
        case .sendMail: return ["send", "send melding", "send message"].contains(label)
        case .trashFile: return ["flytt til papirkurven", "legg i papirkurven", "move to trash", "move to bin"].contains(label)
        case .deleteNote: return ["slett", "slett notat", "delete", "delete note"].contains(label)
        case .payment: return label == "betal"
        }
    }
}
