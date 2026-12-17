import Foundation
import FreeglideCore

/// Labels and page text come from other apps. Show them literally, on one line, without invisible controls.
package enum SafeText {
    package static let labelLimit = 300
    package static let contentLimit = 2_000

    /// Bidirectional overrides and zero-width characters can make a label read as something else.
    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator:
            // The joiner is part of ordinary emoji.
            scalar != "\u{200D}"
        default: false
        }
    }

    package static func label(_ text: String) -> String {
        var result = ""
        for part in text.split(whereSeparator: \.isWhitespace) {
            let clean = String(String.UnicodeScalarView(part.unicodeScalars.filter { !isHidden($0) }))
            if clean.isEmpty { continue }
            result += result.isEmpty ? clean : " " + clean
        }
        return result
    }

    /// Text that will be written. A hidden character is made visible, never silently dropped.
    package static func content(_ text: String) -> String {
        var result = ""
        for character in text {
            if character.isNewline { result += "⏎\n" }
            else if character == "\t" { result += "⇥ " }
            else if character.unicodeScalars.contains(where: isHidden) {
                for scalar in character.unicodeScalars {
                    if isHidden(scalar) { result += "[U+\(String(scalar.value, radix: 16, uppercase: true))]" }
                    else { result.unicodeScalars.append(scalar) }
                }
            } else { result.append(character) }
        }
        return result
    }
}

/// The complete basis for one decision. Construction fails when the person could not know what they accept.
/// This never lowers a risk level. The agent has already made that decision.
package struct ApprovalContent: Sendable, Equatable {
    package let title: String
    package let app: String
    package let target: String
    package let consequence: String
    package let text: String?
    package var recipients: String?
    package var copy: String?
    package var subject: String?
    package var amount: String?
    package let notices: [String]
    package let risk: RiskLevel

    package init?(_ approval: Approval, app name: String) {
        let proposal = approval.proposal
        if let skill = proposal.skill {
            guard !proposal.snapshot.isRestricted, approval.risk != .green,
                  skill.isValid(for: approval.risk) else { return nil }
            self.app = skill.app
            title = skill.title
            target = skill.target
            consequence = skill.detail
            risk = skill.risk
            notices = []
            text = skill.lines.isEmpty ? nil : skill.lines.joined(separator: "\n")
            return
        }
        let action = proposal.step.action
        let app = SafeText.label(name)
        guard approval.risk == .yellow || approval.risk == .red, !proposal.snapshot.isRestricted,
              !app.isEmpty, app.count <= SafeText.labelLimit else { return nil }

        let label: String
        if let item = proposal.target {
            guard !item.isProtected, item.isEnabled else { return nil }
            label = SafeText.label(item.label)
            guard label.count <= SafeText.labelLimit else { return nil }
            guard !label.isEmpty || Self.identifiesItself(action) else { return nil }
            if Self.actsOnWindow(action) {
                // The focused element only locates the window. Naming it here would point at the wrong thing.
                target = AppStrings.frontWindow(of: app)
            } else {
                target = label.isEmpty ? AppStrings.role(item.role)
                    : "\(AppStrings.role(item.role)) \(AppStrings.quoted(label))"
            }
        } else {
            guard case .openApp = action else { return nil }
            label = app
            target = app
        }

        if approval.risk == .red {
            guard let details = approval.consequence, details.matches(proposal) else { return nil }
            risk = .red
            self.app = "\(app) (\(details.bundleID))"
            notices = []
            title = AppStrings.question(details.operation)
            switch details.operation {
            case .deleteNote: consequence = AppStrings.deletedNote
            case .trashFile: consequence = AppStrings.trashedFile
            default: consequence = AppStrings.irreversible
            }
            switch details.operation {
            case let .sendMail(to, cc, heading, body):
                recipients = to.joined(separator: ", ")
                copy = cc.isEmpty ? nil : cc.joined(separator: ", ")
                subject = SafeText.content(heading)
                text = SafeText.content(body)
            case let .payment(recipient, value, currency):
                recipients = SafeText.content(recipient)
                amount = value.formatted(.currency(code: currency).locale(Locale(identifier: "nb_NO")))
                text = nil
            case .deleteNote, .trashFile: text = nil
            }
            return
        }
        guard approval.consequence == nil else { return nil }
        if case .write(let raw, _) = action {
            guard !raw.isEmpty, raw.count <= SafeText.contentLimit else { return nil }
            text = SafeText.content(raw)
        } else {
            text = nil
        }

        // The default button is reported as a warning too. It adds nothing to its own description.
        let cleaned = proposal.snapshot.warnings.map(SafeText.label).filter { !$0.isEmpty && $0 != label }
        guard cleaned.count <= 12, cleaned.allSatisfy({ $0.count <= SafeText.labelLimit }) else { return nil }
        notices = cleaned

        self.app = app
        risk = approval.risk
        title = AppStrings.question(action, target: label, app: app)
        consequence = AppStrings.consequence(proposal.step, risk: approval.risk)
    }

    private static func actsOnWindow(_ action: Action) -> Bool {
        guard case .shortcut(let key) = action else { return false }
        return [.nextTab, .previousTab, .back, .forward, .zoomIn, .zoomOut, .closeWindow, .quit].contains(key)
    }

    /// These are fully described by their own name and the app. Return and space depend on what has focus.
    private static func identifiesItself(_ action: Action) -> Bool {
        switch action {
        case .scroll: true
        case .shortcut(let key): ![.enter, .commandEnter, .space, .tab].contains(key)
        default: false
        }
    }
}
