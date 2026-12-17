import Foundation
import FreeglideCore
import FreeglideFixtureKit
import FreeglideSkills
import FreeglideUI

@MainActor func checkSkillTimings(_ suite: CheckSuite) async {
    let timed = ProcessInfo.processInfo.environment["FREEGLIDE_SKILLS_PROBE"] == "1"
    for id in 20...25 {
        await suite.check("Catalogue \(id) with simulated AX, system services and checked result") {
            guard let raw = BenchTasks.task(id)?.text.split(separator: "«", omittingEmptySubsequences: false)
                .dropFirst().first?.split(separator: "»").first else { throw FreeglideError.invalidCommand }
            let text = String(raw)
            var first: [Double] = [], total: [Double] = [], wait: [Double] = []
            let cycles = timed ? 30 : 1
            for run in 0...cycles {
                let app = [20: "com.apple.Notes", 21: "com.apple.mail", 23: "com.apple.iCal",
                           24: "com.apple.Safari", 25: "com.apple.iWork.Numbers"][id] ?? "com.apple.finder"
                let h = try SkillHarness(app)
                defer { h.clean() }
                if id == 22 {
                    try h.make("Kafé.pdf", "Æ")
                    try h.make("Buss.PDF", "Ø")
                    try h.make("Annet.txt")
                }
                let start = DispatchTime.now().uptimeNanoseconds
                try await h.complete(text, steps: id == 20 ? 4 : 1)
                let end = DispatchTime.now().uptimeNanoseconds
                let rows = await h.store.entries()
                guard let sent = rows.first(where: { $0.milestone == .dispatch }), sent.uptimeNS >= start else {
                    throw FreeglideError.verificationFailed
                }
                let yellow = (21...24).contains(id)
                try expect(rows.filter { $0.milestone == .effect && $0.effect == .confirmed }.count == (id == 20 ? 4 : 1))
                try expect(h.world.result.cards.count == (yellow ? 1 : 0) && sent.risk == (yellow ? .yellow : .green))
                if yellow {
                    guard let preview = rows.first(where: { $0.milestone == .preview }),
                          let yes = rows.first(where: { $0.approved == true }), yes.uptimeNS >= preview.uptimeNS,
                          yes.uptimeNS <= sent.uptimeNS else { throw FreeglideError.approvalDenied }
                    if run > 0 { wait.append(Double(yes.uptimeNS - preview.uptimeNS) / 1e6) }
                }
                switch id {
                case 20:
                    try expect(h.world.result.items[2]?.value == "Handleliste" && h.world.result.items[3]?.value == "melk og brød")
                case 21:
                    let draft = try Draft(to: "kari@example.org", subject: "Re: Invitasjon", body: "jeg kommer")
                    try expect(await h.host.draft == draft)
                    try expect(h.world.result.sent.isEmpty && h.content?.target == draft.to)
                case 22:
                    try expect(h.exists("Kvitteringer/Kafé.pdf") && h.exists("Kvitteringer/Buss.PDF") && h.exists("Annet.txt"))
                    try expect(!h.exists("Kafé.pdf") && !h.exists("Buss.PDF"))
                    try expect(h.content?.text?.contains("Kafé.pdf") == true && h.content?.text?.contains("Buss.PDF") == true)
                    try expect(try Data(contentsOf: h.desk.appendingPathComponent("Kvitteringer/Kafé.pdf")) == Data("Æ".utf8))
                case 23:
                    guard case let (.event, title, date, _)? = await h.host.saved else { throw FreeglideError.noMatch }
                    try expect(title == "Planlegging" && LocalTime.calendar.component(.hour, from: date) == 10)
                    try expect(try LocalTime.day(1, from: Date()).contains(date))
                    try expect(h.content?.target == "Privat" && h.content?.text?.contains("10:00") == true)
                case 24:
                    try expect(await h.host.opened?.absoluteString == "https://www.yr.no/nb/s%C3%B8k?q=Troms%C3%B8")
                case 25: try expect(h.answer == "59,5 · 3 tall" && h.world.result.sent.isEmpty)
                default: throw FreeglideError.invalidCommand
                }
                if run > 0 {
                    first.append(Double(sent.uptimeNS - start) / 1e6)
                    total.append(Double(end - start) / 1e6)
                }
            }
            func stat(_ values: [Double], _ q: Double) -> Double {
                guard !values.isEmpty else { return 0 }
                return values.sorted()[Int(ceil(Double(values.count) * q)) - 1]
            }
            print(String(format: "    %d n=%d first p50/p95 %.2f/%.2f ms, done %.2f/%.2f ms, card %.2f/%.2f ms",
                         id, cycles, stat(first, 0.5), stat(first, 0.95), stat(total, 0.5), stat(total, 0.95),
                         stat(wait, 0.5), stat(wait, 0.95)))
            if id == 20 { try expect(stat(first, 0.95) <= 2000 && stat(total, 0.95) < 4000) }
        }
    }
}
