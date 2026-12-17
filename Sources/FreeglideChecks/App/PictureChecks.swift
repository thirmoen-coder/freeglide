import AppKit
import Foundation
import SwiftUI
import FreeglideCore
import FreeglideUI

/// The cards and the panel are drawn from the real views with realistic data.
/// With FREEGLIDE_SCREENSHOTS=<folder> the pictures are also written there as PNG, for docs/screenshots.
/// Nothing is shown on screen: SwiftUI draws straight into a bitmap.
@MainActor func checkPictures(_ suite: CheckSuite) async {
    let folder = ProcessInfo.processInfo.environment["FREEGLIDE_SCREENSHOTS"].map { URL(filePath: $0) }

    await suite.check("Cards and panel are drawn in light and dark mode with the text the code shows now") {
        let cards = try Pictures.cards()
        try expect(cards.count == 5)
        // The footer must match the approval model in SECURITY.md, not the old «Klikk for å svare».
        try expect(!AppStrings.approveHint.contains("Klikk for å svare"))
        try expect(AppStrings.approveHint.contains("mellomrom") && AppStrings.holdToApproveShort.contains("mellomrom"))

        var written = 0
        for (name, state) in cards + Pictures.panel() {
            for dark in [false, true] {
                let picture = try Pictures.draw(OverlayView(state: state, draft: CommandDraft()), dark: dark)
                try expect(picture.pixelsWide == Int((OverlayView.width + 2 * Pictures.margin) * 2),
                           "\(name) has the wrong width: \(picture.pixelsWide)")
                try expect(Pictures.colours(in: picture) > 12, "\(name) looks empty")
                if let folder {
                    guard let png = picture.representation(using: .png, properties: [:]) else {
                        throw CheckFailure(description: "Could not make a PNG for \(name)")
                    }
                    try png.write(to: folder.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
                    written += 1
                }
            }
        }
        if folder != nil { print("  wrote \(written) screenshots") }
    }
}

@MainActor private enum Pictures {
    static let margin: CGFloat = 28

    static func screen(_ bundleID: String, _ items: [ScreenElement]) -> ScreenSnapshot {
        let binding = WindowBinding(pid: 4_242, launchedAt: 9, bundleID: bundleID, windowID: UUID())
        return ScreenSnapshot(binding: binding, elements: items, focusedID: items.first?.id)
    }

    static func item(_ label: String, _ role: ElementRole = .button) -> ScreenElement {
        ScreenElement(role: role, label: label, frame: CGRect(x: 200, y: 300, width: 80, height: 24),
                      isEnabled: true, isProtected: false)
    }

    static func card(_ proposal: PreparedAction, _ risk: RiskLevel, app: String, keyboard: Bool = false,
                     command: String) throws -> OverlayState {
        // The countdown rounds up, so this reads «12 sekunder» when the picture is drawn.
        let approval = Approval(runID: UUID(), proposal: proposal, risk: risk, expiresAt: .now + .milliseconds(11_800))
        guard let content = ApprovalContent(approval, app: app) else {
            throw CheckFailure(description: "The card for «\(command)» could not be made")
        }
        var card = ApprovalCard(approval, content: content)
        card.keyboard = keyboard
        return OverlayState(.approval(card), command: command)
    }

    /// The same five cards as before, now from today's code. The red card is the delete
    /// button Notes actually has, with the note name read before the card is shown.
    static func cards() throws -> [(String, OverlayState)] {
        let save = item("Lagre")
        let press = PreparedAction(step: PlanStep(.press(.init(label: "Lagre")), expecting: .activationObserved),
                                   snapshot: screen("com.apple.TextEdit", [save]), target: save)

        let delete = item("Slett")
        guard let note = Consequence(.deleteNote("Leiekontrakt 2027"), bundleID: "com.apple.Notes") else {
            throw CheckFailure(description: "Invalid consequence")
        }
        let notes = PreparedAction(step: PlanStep(.press(.init(label: "Slett")), expecting: .activationObserved),
                                   snapshot: screen("com.apple.Notes", [delete]), target: delete, consequence: note)

        let field = item("Melding", .textArea)
        let write = PreparedAction(step: PlanStep(.write(text: "Hei Kari! Jeg kommer litt senere i dag.", field: nil),
                                                  expecting: .textInserted),
                                   snapshot: screen("com.apple.MobileSMS", [field]), target: field)

        let reminder = SkillPreview(.yellow, "Påminnelser", "Lage en påminnelse?", "tannlegen",
                                    "fredag 18.12.2026 09:00 · Oslo. Lagres i standardlisten din.")
        let skill = PreparedAction(skill: reminder, snapshot: screen("com.apple.reminders", []))

        return [
            ("card-1-yellow", try card(press, .yellow, app: "TextEdit", command: "trykk Lagre")),
            ("card-2-red", try card(notes, .red, app: "Notater", command: "slett notatet")),
            ("card-3-yellow-keyboard", try card(press, .yellow, app: "TextEdit", keyboard: true, command: "trykk Lagre")),
            ("card-4-yellow-text", try card(write, .yellow, app: "Meldinger", command: "skriv hei Kari i meldingen")),
            ("card-5-yellow-reminder", try card(skill, .yellow, app: "Påminnelser",
                                               command: "minn meg på tannlegen i morgen klokka ni"))
        ]
    }

    static func panel() -> [(String, OverlayState)] {
        let steps = [StepRow(id: 1, title: "Åpne Kalkulator", status: .confirmed),
                     StepRow(id: 2, title: "Trykk «7»", status: .active)]
        return [
            ("panel-01-listening", OverlayState(.listening)),
            ("panel-02-partial-text", OverlayState(.transcribing, command: "åpne Kalku")),
            ("panel-03-working", OverlayState(.working(.routing), command: "åpne Kalkulator")),
            ("panel-04-showing-target", OverlayState(.working(.previewing), command: "trykk Lagre",
                                                    steps: [StepRow(id: 1, title: "Trykk «Lagre»", status: .active)])),
            ("panel-05-several-steps", OverlayState(.working(.executing), command: "åpne Kalkulator og trykk 7",
                                                   steps: steps)),
            ("panel-06-done", OverlayState(.result(ResultNote(.done, AppStrings.done(steps: 2))),
                                                command: "åpne Kalkulator og trykk 7")),
            ("panel-07-question", OverlayState(.result(ResultNote(.invalidCommand)), command: "gjør noe lurt")),
            ("panel-08-uncertain", OverlayState(.result(ResultNote(.uncertain, AppStrings.uncertain,
                                                                     AppStrings.uncertainDetail)),
                                                  command: "trykk Lagre",
                                                  steps: [StepRow(id: 1, title: "Trykk «Lagre»", status: .uncertain)])),
            ("panel-09-stopped", OverlayState(.result(ResultNote(.cancelled)), command: "trykk Lagre")),
            ("panel-10-missing-permission", OverlayState(.result(ResultNote(.permissionDenied)), command: "trykk Lagre")),
            ("panel-11-black", OverlayState(.result(ResultNote(.restricted)), command: "logg inn med BankID")),
            ("panel-12-help", OverlayState(.result(ResultNote(.done, AppStrings.helpOpened)), command: "hjelp"))
        ]
    }

    /// Drawn at 2× by SwiftUI itself. No window is created, so nothing can appear on screen.
    static func draw(_ view: some View, dark: Bool) throws -> NSBitmapImageRep {
        let backdrop = dark ? Color(red: 0.10, green: 0.12, blue: 0.17) : Color(red: 0.80, green: 0.85, blue: 0.90)
        let root = view.padding(margin).background(backdrop).environment(\.colorScheme, dark ? .dark : .light)
            // Off screen there is no desktop for the glass to sample. The same solid surface as reduced transparency.
            .environment(\.flatSurfaces, true)
        let renderer = ImageRenderer(content: root)
        renderer.scale = 2
        var image: CGImage?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance { image = renderer.cgImage }
        guard let image else { throw CheckFailure(description: "The drawing was not made") }
        return NSBitmapImageRep(cgImage: image)
    }

    /// A blank or single-colour bitmap means the view did not draw.
    static func colours(in bitmap: NSBitmapImageRep) -> Int {
        var seen = Set<UInt32>()
        let step = max(1, bitmap.pixelsWide / 120)
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: step) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: step) {
                guard let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let r = UInt32(colour.redComponent * 255), g = UInt32(colour.greenComponent * 255)
                let b = UInt32(colour.blueComponent * 255)
                seen.insert(r << 16 | g << 8 | b)
            }
        }
        return seen.count
    }
}
