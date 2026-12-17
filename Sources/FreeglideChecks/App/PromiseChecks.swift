import Foundation
import FreeglideCore
import FreeglideLanguage
import FreeglideUI

/// What the repository and the app promise must match the code.
@MainActor func checkPromises(_ suite: CheckSuite) async {
    let root = URL(filePath: FileManager.default.currentDirectoryPath)
    func read(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }
    /// Markdown the project publishes.
    func documents() throws -> [String] {
        var paths = ["README.md", "README.nb.md", "SECURITY.md", "CONTRIBUTING.md", "THIRD_PARTY_NOTICES.md"]
        guard let walk = FileManager.default.enumerator(atPath: root.appending(path: "docs").path) else {
            throw CheckFailure(description: "Did not find docs")
        }
        for case let path as String in walk where path.hasSuffix(".md") {
            paths.append("docs/" + path)
        }
        return paths
    }

    await suite.check("The documents have no personal paths and no links out of the repository") {
        let paths = try documents()
        try expect(paths.count >= 8, "Read only \(paths.count) files")
        let link = /\]\(([^)\s]+)\)/
        var problems: [String] = []
        for path in paths {
            let text = try read(path)
            for secret in ["/Users/", "/home/"] where text.contains(secret) {
                problems.append("\(path): \(secret)")
            }
            for match in text.matches(of: link) {
                let target = String(match.1)
                guard !target.hasPrefix("http"), !target.hasPrefix("#"), !target.hasPrefix("mailto:") else { continue }
                let file = String(target.split(separator: "#", maxSplits: 1).first ?? "")
                let resolved = root.appending(path: path).deletingLastPathComponent().appending(path: file)
                    .standardizedFileURL.path
                if !resolved.hasPrefix(root.standardizedFileURL.path + "/")
                    || !FileManager.default.fileExists(atPath: resolved) {
                    problems.append("\(path) -> \(target)")
                }
            }
        }
        try expect(problems.isEmpty, problems.joined(separator: ", "))
    }

    await suite.check("Info.plist has only effective explanations and mentions syncing") {
        let data = try Data(contentsOf: root.appending(path: "Tools/Info.plist"))
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw CheckFailure(description: "Invalid Info.plist")
        }
        try expect(plist["NSAccessibilityUsageDescription"] == nil && plist["NSInputMonitoringUsageDescription"] == nil,
                   "macOS does not show these texts")
        for key in ["NSMicrophoneUsageDescription", "NSCalendarsFullAccessUsageDescription",
                    "NSRemindersFullAccessUsageDescription", "NSAppleEventsUsageDescription"] {
            try expect(((plist[key] as? String) ?? "").count > 20, "Missing \(key)")
        }
        for key in ["NSCalendarsFullAccessUsageDescription", "NSRemindersFullAccessUsageDescription"] {
            let text = (plist[key] as? String) ?? ""
            try expect(text.contains("synkroniserer") && !text.contains("Ingenting sendes fra Mac-en"), key)
        }
    }

    await suite.check("The README promises no more than the code: speech in the quick start, web search, calendar and unsigned builds") {
        let readme = try read("README.nb.md")
        let english = try read("README.md")
        for needed in ["FREEGLIDE_WITH_WHISPER=1 Tools/build.sh", "bare skrevne kommandoer", "nettsøk", "synkroniserer",
                       "Åpne likevel", "Developer ID", "Tools/Speech/prepare.sh"] {
            try expect(readme.contains(needed), "README.nb.md lacks «\(needed)»")
        }
        for needed in ["FREEGLIDE_WITH_WHISPER=1 Tools/build.sh", "typed commands only", "web search", "syncs",
                       "Open Anyway", "Developer ID", "Tools/Speech/prepare.sh"] {
            try expect(english.contains(needed), "README.md lacks «\(needed)»")
        }
        for forbidden in ["spctl --master-disable", "--global-disable", "xattr -d", "xattr -c", "Ingenting sendes fra Mac-en"] {
            try expect(!readme.contains(forbidden) && !english.contains(forbidden), "A README contains «\(forbidden)»")
        }
        // Every example in Help is also in both READMEs, so the lists cannot drift apart.
        for group in AppStrings.commandGroups {
            for example in group.examples {
                try expect(readme.contains("«\(example)»") && english.contains("«\(example)»"),
                           "A README lacks «\(example)»")
            }
        }
    }

    await suite.check("The language understands the examples in Help") {
        let language = NorwegianLanguage()
        var rejected: [String] = []
        for example in AppStrings.commandGroups.flatMap(\.examples) where example != "Esc" {
            if case .ask = language.parse(example) {
                if (try? language.skill(example, now: .now)) == nil { rejected.append(example) }
            }
        }
        try expect(rejected.isEmpty, "Rejected: \(rejected.joined(separator: ", "))")
    }
}
