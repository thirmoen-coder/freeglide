import CoreGraphics
import Foundation
import FreeglideCore
import FreeglideUI

/// Texts for unconfirmed steps, near matches, storage failures, approval help and the command list.
@MainActor func checkFeedback(_ suite: CheckSuite) async {
    await suite.check("A delivered press without a visible change says it was pressed but not confirmed") {
        let single = Bench()
        try await single.start()
        await single.agent.send(.route(.look))
        await single.agent.send(.preview(single.sample.proposal, .green))
        await single.agent.send(.delivered)
        await single.agent.send(.verified(.unknown))
        await single.agent.end(.uncertain)
        try await single.until("the result is shown") { single.note != nil }
        try expect(single.note?.kind == .uncertain)
        try expect(single.note?.title == "Trykket «Søk», men fikk ikke bekreftet det", single.note?.title ?? "-")
        try expect(single.note?.detail == AppStrings.unconfirmedDetail)

        // Without a delivery, nothing is said to have been pressed.
        let unsent = Bench()
        try await unsent.start()
        await unsent.agent.send(.route(.look))
        await unsent.agent.send(.preview(unsent.sample.proposal, .green))
        await unsent.agent.send(.verified(.unknown))
        await unsent.agent.end(.uncertain)
        try await unsent.until("the result is shown") { unsent.note != nil }
        try expect(unsent.note?.title == AppStrings.uncertain, unsent.note?.title ?? "-")
    }

    await suite.check("A recipe that was not fully confirmed says how far it got") {
        let recipe = Bench()
        try await recipe.start()
        await recipe.agent.send(.route(.recipe))
        for verdict in [Verification.unknown, .confirmed] {
            await recipe.agent.send(.preview(recipe.sample.proposal, .green))
            await recipe.agent.send(.delivered)
            await recipe.agent.send(.verified(verdict))
        }
        await recipe.agent.end(.uncertain)
        try await recipe.until("the result is shown") { recipe.note != nil }
        try expect(recipe.note?.title == "Trykket «Søk», men fikk ikke bekreftet det", recipe.note?.title ?? "-")
        try expect(recipe.note?.detail == AppStrings.recipeUncertainDetail(confirmed: 1), recipe.note?.detail ?? "-")
        try expect(recipe.note?.detail?.hasPrefix("Ett steg ble bekreftet.") == true)

        let quiet = Bench()
        try await quiet.start()
        await quiet.agent.send(.route(.recipe))
        await quiet.agent.end(.uncertain)
        try await quiet.until("the result is shown") { quiet.note != nil }
        try expect(quiet.note?.title == AppStrings.recipeUncertain)
        try expect(quiet.note?.detail == AppStrings.recipeUncertainDetail(confirmed: 0))
    }

    await suite.check("Several possible targets with different names are listed, and the user is asked for the full name") {
        func candidate(_ label: String, x: CGFloat) -> Candidate {
            Candidate(ScreenElement(role: .button, label: label, frame: CGRect(x: x, y: 10, width: 80, height: 20),
                                    isEnabled: true, isProtected: false))
        }
        let named = Bench()
        try await named.start()
        await named.agent.end(.ask(.ambiguous, candidates: [candidate("Lagre utkast", x: 10),
                                                            candidate("Lagre kopi", x: 100)]))
        try await named.until("the question is shown") { named.note != nil }
        let detail = named.note?.detail ?? ""
        try expect(named.note?.kind == .question && detail.contains("«Lagre utkast»") && detail.contains("«Lagre kopi»"),
                   detail)
        try expect(detail.contains("hele navnet") && !detail.contains("nummer 2"), detail)

        let numbered = Bench()
        try await numbered.start()
        await numbered.agent.end(.ask(.ambiguous, candidates: [candidate("Lagre", x: 10), candidate("lagre", x: 100)]))
        try await numbered.until("the question is shown") { numbered.note != nil }
        try expect(numbered.note?.detail?.contains("nummer 2") == true)

        let plain = AppStrings.problem(.ambiguous)
        try expect(!plain.title.contains("flere mulige mål") && plain.detail.contains("presist"), plain.title)
    }

    await suite.check("New error codes have their own Norwegian messages") {
        let unknown = AppStrings.problem(.unknownCommand)
        let passed = AppStrings.problem(.timePassed)
        let card = AppStrings.problem(.cardUnavailable)
        try expect(unknown.title != AppStrings.problem(.unsupported).title && unknown.detail.contains("hjelp"))
        try expect(passed.title.contains("passert") && passed.detail.contains("Ingenting er lagret"))
        try expect(card.title == AppStrings.missingBasis && card.detail.contains("Ingenting er gjort"))
        try expect(ResultNote(.unknownCommand).kind == .question && ResultNote(.timePassed).kind == .question)
        try expect(ResultNote(.cardUnavailable).kind == .blocked)
    }

    await suite.check("A storage error names the activity log and has a button that deletes it after a question") {
        let note = ResultNote(.storageFailed)
        try expect(note.title.contains("aktivitetsloggen") && note.detail?.contains("slette aktivitetsloggen") == true)
        try expect(note.remedy == .clearActivity)
        try expect(AppStrings.clearActivityLog.contains("aktivitetsloggen"))

        // The recipes are read right after the route is known. If that fails, the log is not to blame,
        // and deleting it would not help.
        let unread = Bench()
        try await unread.start()
        await unread.agent.send(.route(.recipe))
        await unread.agent.end(.failed(.storageFailed))
        try await unread.until("the result is shown") { unread.note != nil }
        try expect(unread.note?.title == AppStrings.recipesStorageFailed, unread.note?.title ?? "-")
        try expect(unread.note?.remedy != .clearActivity)

        // Once a step has been observed, the recipe was read. A failure after that is the log's.
        let logged = Bench()
        try await logged.start()
        await logged.agent.send(.route(.recipe))
        await logged.agent.send(.phase(.observing))
        await logged.agent.end(.failed(.storageFailed))
        try await logged.until("the result is shown") { logged.note != nil }
        try expect(logged.note?.remedy == .clearActivity, "\(String(describing: logged.note))")
    }

    await suite.check("Help says what can be approved and how") {
        let help = AppStrings.approvalHelp.joined(separator: " ")
        for needed in ["Gult kort", "Rødt kort", "Aldri", "mellomrom i ett sekund", "Esc", "VoiceOver",
                       "Systeminnstillinger", "Mail", "BankID", "dette ene steget"] {
            try expect(help.contains(needed), "Help lacks «\(needed)»")
        }
    }

    await suite.check("The command list in README.nb.md is made from the same source as Help") {
        let root = URL(filePath: FileManager.default.currentDirectoryPath)
        let readme = try String(contentsOf: root.appending(path: "README.nb.md"), encoding: .utf8)
        guard let start = readme.range(of: AppStrings.readmeStart),
              let end = readme.range(of: AppStrings.readmeEnd, range: start.upperBound..<readme.endIndex) else {
            throw CheckFailure(description: "The README lacks the markers around the command list")
        }
        let section = readme[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        try expect(section == AppStrings.readmeCommands,
                   "The command list in README.nb.md differs from Help. Make it again with «swift run FreeglideChecks --command-list».")
        try expect(!AppStrings.notYet.contains("skru lyden"), "The sound can be turned up and down now")
    }
}
