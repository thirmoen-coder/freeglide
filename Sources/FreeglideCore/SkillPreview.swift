import Foundation

/// Ephemeral display data. The ID binds a permit to exactly one prepared native operation.
package struct SkillPreview: Sendable, Equatable {
    package let id = UUID()
    package let risk: RiskLevel
    package let app: String
    package let title: String
    package let target: String
    package let detail: String
    package let lines: [String]
    package let trash: Bool

    package init(_ risk: RiskLevel, _ app: String, _ title: String, _ target: String,
                 _ detail: String, lines: [String] = [], trash: Bool = false) {
        self.risk = risk
        self.app = app
        self.title = title
        self.target = target
        self.detail = detail
        self.lines = lines
        self.trash = trash
    }

    package func isValid(for level: RiskLevel) -> Bool {
        level == risk && level != .black && (level == .red) == trash &&
        (!trash || !lines.isEmpty) && lines.count <= 50 &&
        ([app, title, target, detail] + lines).allSatisfy {
            !$0.isEmpty && $0.utf8.count <= 2048 &&
                $0.unicodeScalars.allSatisfy { !$0.properties.isDefaultIgnorableCodePoint &&
                    !CharacterSet.controlCharacters.union(.newlines).contains($0) }
        }
    }
}
