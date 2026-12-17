import Foundation
import FreeglideCore
import FreeglideLanguage
import FreeglideSkills
import FreeglideUI

@MainActor func checkFileSkills(_ suite: CheckSuite) async {
    await suite.check("Folder, copy, rename, move and search by name, type and date in a test home") {
        let h = try SkillHarness()
        defer { h.clean() }
        try h.make("Øl.pdf")
        try h.make("Film.pdf")
        try h.make("Tekst.txt")
        try await h.complete("Lag en mappe Arkiv på skrivebordet")
        try await h.complete("Kopier Tekst.txt til Arkiv")
        try expect(h.exists("Tekst.txt") && h.exists("Arkiv/Tekst.txt"))
        try await h.complete("Gi Tekst.txt nytt navn Notat.txt")
        try await h.complete("Flytt Notat.txt til Arkiv")
        try expect(!h.exists("Notat.txt") && h.exists("Arkiv/Notat.txt"))
        try await h.complete("Gi PDF-ene nytt navn Faktura")
        try expect(h.exists("Faktura 1.pdf") && h.exists("Faktura 2.pdf"))
        try expect(h.content?.risk == .yellow && h.content?.text?.contains("Øl.pdf") == true)
        for text in ["Finn filer med navn Kvittering", "Finn filer av type pdf", "Finn filer fra i går"] {
            try await h.complete(text)
            try expect(h.answer == "~/Desktop/kvittering.pdf")
        }
        try expect(h.world.result.cards.count == 5)
    }

    await suite.check("A named home folder is bound to both the preview and the move") {
        let h = try SkillHarness()
        defer { h.clean() }
        let fm = FileManager.default
        let docs = h.home.appendingPathComponent("Documents")
        let down = h.home.appendingPathComponent("Downloads")
        for folder in [docs, down] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        try await h.complete("Lag mappe Arkiv i Dokumenter")
        try expect(fm.fileExists(atPath: docs.appendingPathComponent("Arkiv").path))
        let file = docs.appendingPathComponent("Lønn.pdf")
        try Data("A".utf8).write(to: file)
        try await h.complete("Flytt Lønn.pdf fra Dokumenter til Nedlastinger")
        try expect(!fm.fileExists(atPath: file.path) && fm.fileExists(atPath: down.appendingPathComponent("Lønn.pdf").path))
        try expect(h.content?.target == "Dokumenter → Nedlastinger")
    }

    await suite.check("The Trash requires one red card with the whole list, denial and Esc give zero effects") {
        let h = try SkillHarness()
        defer { h.clean() }
        try h.make("A.pdf")
        try h.make("B.pdf")
        let text = "Legg PDF-ene i papirkurven"
        try expect(try await h.run(text, yes: false) == .failed(.approvalDenied))
        try expect(h.content?.risk == .red && h.content?.text == "A.pdf\nB.pdf")
        try expect(h.exists("A.pdf") && h.exists("B.pdf"))
        let stop = StopSignal()
        let result = try await h.run(text, stop: stop) { _ in stop.stop() }
        try expect(result == .cancelled && h.exists("A.pdf"))
        try await h.complete(text)
        try expect(!h.exists("A.pdf") && !h.exists("B.pdf"))
        for name in ["A.pdf", "B.pdf"] {
            try expect(FileManager.default.fileExists(atPath: h.home.appendingPathComponent("Bin/" + name).path))
        }
        let rows = await h.store.entries()
        try expect(rows.filter { $0.milestone == .dispatch }.count == 1)
        guard let card = h.world.result.cards.last else { throw FreeglideError.approvalDenied }
        let reply = ApprovalResponse(id: card.id, runID: card.runID, accepted: true)
        try await expectError(.approvalDenied) {
            _ = try ExecutionPermit(runID: card.runID, proposal: card.proposal, risk: .red,
                                    stop: StopSignal(), approval: card, response: reply)
        }
        try await expectError(.approvalDenied) {
            _ = try ExecutionPermit(runID: card.runID, proposal: card.proposal, risk: .green, stop: StopSignal())
        }
    }

    await suite.check("Esc after the first file of an approved list stops the rest with an uncertain effect") {
        let stop = StopSignal()
        let h = try SkillHarness(onTrash: { stop.stop() })
        defer { h.clean() }
        try h.make("A.pdf")
        try h.make("B.pdf")
        let result = try await h.run("Legg PDF-ene i papirkurven", stop: stop)
        try expect(result == .uncertain && !h.exists("A.pdf") && h.exists("B.pdf"))
        try expect(h.answer == nil)
    }

    await suite.check("A changed selection, file identity, process or window aborts after yes") {
        for variant in 0...3 {
            let h = try SkillHarness()
            defer { h.clean() }
            try h.make("A.pdf")
            let result = try await h.run("Legg PDF-ene i papirkurven") { _ in
                switch variant {
                case 0: try? h.make("B.pdf")
                case 1: try? h.make("A.pdf", "Nytt innhold")
                case 2: h.world.edit { $0.pid += 1 }
                default: h.world.edit { $0.window = 100 }
                }
            }
            try expect(h.world.result.cards.count == 1 && result != .completed(steps: 1) && h.exists("A.pdf"))
            try expect(await h.store.entries().allSatisfy { $0.milestone != .dispatch })
        }
    }

    await suite.check("No overwriting, symbolic links, hard links or paths out of the test home") {
        let h = try SkillHarness()
        defer { h.clean() }
        try h.make("Original.pdf")
        try h.make("Kopi.pdf")
        let fm = FileManager.default
        try fm.createSymbolicLink(at: h.desk.appendingPathComponent("Lenke"), withDestinationURL: h.home)
        try fm.createSymbolicLink(at: h.desk.appendingPathComponent("Lenke.pdf"), withDestinationURL: h.desk.appendingPathComponent("Kopi.pdf"))
        for text in ["Lag mappe ../utenfor", "Lag mappe .ssh", "Lag mappe /tmp/test", "Flytt Original.pdf til Lenke",
                     "Gi Original.pdf nytt navn Kopi.pdf", "Legg Lenke.pdf i papirkurven", "Legg PDF-ene i papirkurven"] {
            try expect(try await h.run(text) != .completed(steps: 1), text)
        }
        try fm.linkItem(at: h.desk.appendingPathComponent("Original.pdf"), to: h.desk.appendingPathComponent("Hard.pdf"))
        try expect(try await h.run("Legg Hard.pdf i papirkurven") != .completed(steps: 1))
        try expect(h.exists("Original.pdf") && h.exists("Kopi.pdf") && h.world.result.cards.isEmpty)
    }
}
