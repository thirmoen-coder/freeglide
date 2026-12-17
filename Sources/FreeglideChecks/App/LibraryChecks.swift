import Foundation
import FreeglideCore
import FreeglideUI

@MainActor func checkLibrary(_ suite: CheckSuite) async {
    await suite.check("Recipes are checked, saved, changed and deleted") {
        let store = MemoryStore(), library = LibraryModel(store: store, log: store)
        var draft = RecipeDraft()
        func problem(_ draft: RecipeDraft, among existing: [Recipe] = []) -> RecipeDraft.Problem? {
            do throws(RecipeDraft.Problem) { _ = try draft.recipe(among: existing); return nil } catch { return error }
        }
        try expect(problem(draft) == .name)
        draft.name = "  Ukes\u{202E}rapport "
        try expect(problem(draft) == .app)
        draft.bundleID = "com.apple.TextEdit"
        try expect(problem(draft) == .step(1))
        draft.steps[0].text = "Eksporter"
        var menu = StepDraft()
        menu.kind = .menu
        menu.text = "Arkiv"
        draft.steps.append(menu)
        try expect(problem(draft) == .step(2), "A menu needs both a menu and a choice")
        draft.steps[1].text = "Arkiv › Lagre"
        draft.steps += (0..<7).map { _ in StepDraft() }
        try expect(problem(draft) == .stepCount)
        draft.steps.removeLast(7)

        library.edit(draft)
        await library.saveDraft()
        try expect(library.draft == nil && library.recipes.map(\.name) == ["Ukesrapport"])
        try expect(library.recipes.first?.steps.map(\.action)
            == [.press(.init(label: "Eksporter")), .menu(path: ["Arkiv", "Lagre"])])

        var copy = RecipeDraft()
        copy.name = "UKESRAPPORT"
        copy.bundleID = "com.apple.Safari"
        copy.steps[0].kind = .scroll
        library.edit(copy)
        await library.saveDraft()
        try expect(library.draft != nil && library.recipeProblem == AppStrings.draftProblem(.duplicateName))

        guard let saved = library.recipes.first else { throw FreeglideError.storageFailed }
        var edited = RecipeDraft(saved)
        try expect(!edited.isReadOnly)
        edited.name = "Månedsrapport"
        library.edit(edited)
        await library.saveDraft()
        try expect(library.recipes.map(\.id) == [saved.id] && library.recipes.first?.name == "Månedsrapport")
        await library.deleteRecipe(saved.id)
        try expect(library.recipes.isEmpty)
    }
    await suite.check("Steps the editor cannot express are never changed silently") {
        let foreign = [PlanStep(.write(text: "hemmelig", field: nil), expecting: .textInserted),
                       PlanStep(.press(.init(label: "Lagre", role: .button, ordinal: 2)), expecting: .activationObserved),
                       PlanStep(.scroll(.down, count: 9), expecting: .scrolled)]
        for step in foreign {
            let draft = RecipeDraft(Recipe(name: "Fra før", bundleID: "a.b", steps: [step]))
            try expect(draft.isReadOnly)
        }
        for key in Shortcut.allCases {
            var step = StepDraft()
            step.kind = .shortcut
            step.shortcut = key
            try expect((step.plan != nil) == StepDraft.shortcuts.contains(key))
        }
    }
    await suite.check("Activity shows redacted results, and deletion does not touch recipes") {
        let store = MemoryStore(), library = LibraryModel(store: store, log: store)
        var cleared = 0
        library.activityCleared = { cleared += 1 }
        await store.save(Recipe(name: "Les", bundleID: "a.b", steps: [PlanStep(.scroll(.down, count: 3), expecting: .scrolled)]))
        let rows: [(FreeglideError?, EffectStatus?, ActivityRun.Outcome)] = [
            (nil, .confirmed, .confirmed), (.cancelled, .notSent, .stopped), (.approvalDenied, .notSent, .declined),
            (.restricted, .notSent, .blocked), (.cancelled, .unknown, .uncertain), (nil, .sent, .uncertain),
            (.noMatch, nil, .notDone), (nil, nil, .notDone)]
        for (index, row) in rows.enumerated() {
            let id = UUID(), time = UInt64(index + 1) * 10_000_000_000
            await store.append(LogEntry(runID: id, step: 0, milestone: .release, uptimeNS: time))
            await store.append(LogEntry(runID: id, step: 1, milestone: .plan, uptimeNS: time + 1, route: .look,
                                        risk: .yellow, action: .press))
            await store.append(LogEntry(runID: id, step: 1, milestone: .end, uptimeNS: time + 500_000_000,
                                        reason: row.0, action: .press, effect: row.1))
        }
        let open = UUID()
        await store.append(LogEntry(runID: open, step: 0, milestone: .release, uptimeNS: 1, wallTimeMS: 1_800_000_000_000))
        await library.reloadActivity()
        try expect(library.runs.first?.id == open && library.runs.first?.outcome == .unfinished)
        try expect(library.runs.first?.startedAt == Date(timeIntervalSince1970: 1_800_000_000))
        try expect(library.runs.dropFirst().map(\.outcome) == rows.map(\.2).reversed())
        try expect(library.runs.last?.actions == [.press] && library.runs.last?.seconds == 0.5)
        await library.clearActivity()
        try expect(library.runs.isEmpty && cleared == 1)
        try expect(await store.entries().isEmpty)
        await library.reloadRecipes()
        try expect(library.recipes.count == 1)
    }
    await suite.check("Storage errors are shown and do not delete the draft") {
        let library = LibraryModel(store: BrokenStore(), log: BrokenStore())
        var draft = RecipeDraft()
        draft.name = "Les"
        draft.bundleID = "a.b"
        draft.steps[0].kind = .scroll
        library.edit(draft)
        await library.saveDraft()
        try expect(library.draft != nil && library.recipeProblem != nil)
        await library.reloadActivity()
        try expect(library.activityProblem != nil)
        await library.clearActivity()
        try expect(library.activityProblem != nil)
    }
}

@MainActor func checkGeometry(_ suite: CheckSuite) async {
    // A primary at 2x, a 1x display to the left and above, and a 1.5x display below.
    let primary = Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1800, height: 1169), scale: 2)
    let left = Display(id: 2, frame: CGRect(x: -1920, y: 300, width: 1920, height: 1080), scale: 1)
    let below = Display(id: 3, frame: CGRect(x: 100, y: -900, width: 1600, height: 900), scale: 1.5)
    let map = ScreenMap([primary, left, below])

    await suite.check("The marker lands on displays with a negative origin and different scale") {
        let targets: [(CGRect, UInt32)] = [(CGRect(x: 100, y: 50, width: 80, height: 24), 1),
                                           (CGRect(x: -1900, y: -200, width: 33.5, height: 20.25), 2),
                                           (CGRect(x: 300.2, y: 1300.7, width: 61.3, height: 17), 3)]
        for (target, id) in targets {
            let places = map.placements(for: target)
            try expect(places.map(\.display) == [id], "Target \(target) landed on \(places.map(\.display))")
            guard let place = places.first, let display = map.displays.first(where: { $0.id == id }) else { continue }
            // Back to Quartz: the ring covers the target and exceeds it by less than one pixel per edge.
            let global = place.ring.offsetBy(dx: place.window.minX, dy: place.window.minY)
            guard let quartz = map.flipped(global) else { throw FreeglideError.unavailable }
            try expect(quartz.insetBy(dx: -0.001, dy: -0.001).contains(target))
            try expect(target.insetBy(dx: -1 / display.scale - 0.001, dy: -1 / display.scale - 0.001).contains(quartz))
            for edge in [global.minX, global.minY, global.maxX, global.maxY] {
                let pixel = edge * display.scale
                try expect(abs(pixel - pixel.rounded()) < 0.001, "The edge lies between two pixels")
            }
            try expect(map.display(containing: target)?.id == id)
        }
        try expect(map.flipped(CGRect(x: 0, y: 0, width: 10, height: 10)) == CGRect(x: 0, y: 1159, width: 10, height: 10))
    }
    await suite.check("A target across two displays is split, and invisible targets get no marker") {
        let across = CGRect(x: -40, y: 400, width: 80, height: 30)
        let places = map.placements(for: across)
        try expect(Set(places.map(\.display)) == [1, 2])
        for place in places {
            guard let display = map.displays.first(where: { $0.id == place.display }) else { continue }
            try expect(display.frame.contains(place.window), "The window extends beyond the display")
        }
        let bad = [CGRect(x: 9_000, y: 0, width: 10, height: 10), CGRect(x: 0, y: 0, width: 0, height: 10),
                   CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10), CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10),
                   CGRect.null]
        for rect in bad {
            try expect(map.placements(for: rect).isEmpty)
            try expect(map.display(containing: rect) == nil)
        }
        try expect(ScreenMap([]).placements(for: across).isEmpty)
    }
    await suite.check("The panel never covers its target when there is room") {
        let visible = CGRect(x: -1920, y: 300, width: 1920, height: 1040), size = CGSize(width: 420, height: 260)
        let free = OverlayPlacement.frame(size: size, in: visible, avoiding: nil)
        try expect(visible.contains(free) && abs(free.midX - visible.midX) < 1 && free.minY == 324)
        for x in stride(from: visible.minX, to: visible.maxX - 80, by: 120) {
            for y in stride(from: visible.minY, to: visible.maxY - 24, by: 60) {
                let target = CGRect(x: x, y: y, width: 80, height: 24)
                let frame = OverlayPlacement.frame(size: size, in: visible, avoiding: target)
                try expect(visible.contains(frame) && !frame.intersects(target), "Covers \(target)")
            }
        }
        let small = CGRect(x: 0, y: 0, width: 300, height: 200)
        try expect(small.contains(OverlayPlacement.frame(size: size, in: small, avoiding: small)))
    }
}
