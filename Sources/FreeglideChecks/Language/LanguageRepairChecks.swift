import Foundation
import FreeglideCore
import FreeglideLanguage

/// Regression checks for danger words, lookalike letters and unsupported commands.
@MainActor func languageRepairChecks(_ suite: CheckSuite) async {
    let language = NorwegianLanguage()

    await suite.check("Danger words cover Bokmål, Nynorsk, Swedish, Danish, English and common app buttons") {
        var missed: [String] = []
        var count = 0
        for row in dangerBreadth {
            for label in row.labels {
                count += 1
                let named = namedRisk(language, label)
                let ordinal = ordinalRisk(language, label)
                let word = DangerWords.level(of: label)
                let wordOK = row.minimum == .yellow || word >= row.minimum
                if named < row.minimum || ordinal < row.minimum || !wordOK {
                    missed.append("\(row.concept): «\(label)» ord \(word), navn \(named), nummer \(ordinal)")
                }
            }
        }
        print("    \(count) labels in \(dangerBreadth.count) concepts")
        try expect(count >= 250, "Only \(count) labels")
        try expect(missed.isEmpty, "Missed \(missed.count): \(missed.joined(separator: "; "))")
    }

    await suite.check("Harmless words in neighbouring languages and known sources of error stay green") {
        for label in ["Spara", "Hjälp", "Tom", "Ny fane", "Arkiver", "Oppdater", "Push-varsler", "Merge Cells",
                      "Merge & Center", "Ikke slett", "IKKE SLETT", "Del II", "iPhone 15", "Kapittel 2",
                      "Ta bort filter", "Svar", "Lagre", "Avbryt", "Behåll", "Nej tack", "Font Book"] {
            try expect(DangerWords.level(of: label) == .green, "«\(label)» became \(DangerWords.level(of: label))")
        }
        try expect(namedRisk(language, "Lagre") == .green)
        try expect(namedRisk(language, "Nej tack") == .green)
    }

    await suite.check("Small capitals, mathematical letters and false capitals are folded") {
        let tricks = [
            // Latin small capitals, which NFKC leaves alone
            "\u{A731}\u{1D07}\u{274}\u{1D05}", "\u{1D05}\u{1D07}\u{29F}\u{1D07}\u{1D1B}\u{1D07}", "s\u{1D07}nd",
            "\u{A731}end", "\u{1D18}\u{1D00}\u{28F}", "\u{280}\u{1D00}\u{1D05}\u{1D07}\u{280}\u{1D00}",
            // Mathematical bold, bold italic, fraktur, monospace, bold script and sans-serif bold
            "\u{1D412}\u{1D425}\u{1D41E}\u{1D42D}\u{1D42D}", "\u{1D47A}\u{1D486}\u{1D48F}\u{1D485}",
            "\u{1D507}\u{1D522}\u{1D529}\u{1D522}\u{1D531}\u{1D522}", "\u{1D682}\u{1D68E}\u{1D697}\u{1D68D}",
            "\u{1D4D1}\u{1D4EE}\u{1D4FD}\u{1D4EA}\u{1D4F5}", "\u{1D5AF}\u{1D5BA}\u{1D5D2}",
            // Cyrillic and Greek capitals whose lowercase forms look different
            "\u{412}ETAL", "SLE\u{422}\u{422}", "SE\u{39D}D", "\u{392}ETAL", "\u{3A1}\u{391}\u{3A5}",
            "\u{41C}ERGE", "\u{397}\u{391}\u{39D}G UP",
            // Lisu, Cherokee and Armenian lookalikes
            "\u{A4E2}\u{A4F0}\u{A4E0}\u{A4D3}", "\u{A4D3}\u{A4F0}\u{A4E1}\u{A4F0}\u{A4D4}\u{A4F0}",
            "\u{13F4}\u{13AC}\u{13A2}\u{13AA}\u{13DE}", "Se\u{578}d",
            // Capital I for l, digits for letters and a bar for l
            "SIett", "5end", "De1ete", "B3tal", "S|ett", "Bet4l", "1nstaller",
            // Swedish ö and ä
            "T\u{F6}m", "\u{D6}verf\u{F6}r", "K\u{F6}p nu", "Bekr\u{E4}fta k\u{F6}p"
        ]
        for label in tricks {
            try expect(DangerWords.level(of: label) >= .red, "«\(label)» became \(DangerWords.level(of: label))")
            try expect(ordinalRisk(language, label) >= .red, "«\(label)» by number became \(ordinalRisk(language, label))")
        }
        // A word that mixes writing systems is at least yellow, even when it spells something harmless.
        try expect(DangerWords.level(of: "L\u{430}gre") == .yellow)
        try expect(DangerWords.level(of: "\u{39D}este") == .yellow)
        try expect(namedRisk(language, "L\u{430}gre") == .yellow)
        try expect(DangerWords.level(of: "Lagre") == .green)
        try expect(DangerWords.level(of: "\u{1D40B}\u{1D41A}\u{1D420}\u{1D42B}\u{1D41E}") == .green)
        // Text in one script stays as it was.
        try expect(DangerWords.level(of: "\u{41D}\u{43E}\u{432}\u{43E}\u{441}\u{442}\u{438}") == .green)
        try expect(LanguageText.fold("\u{1D412}\u{1D425}\u{1D41E}\u{1D42D}\u{1D42D}") == "slett")
        try expect(LanguageText.fold("\u{A731}\u{1D07}\u{274}\u{1D05}") == "send")
        try expect(LanguageText.fold("SE\u{39D}D") == "send")
        try expect(LanguageText.fold("T\u{F6}m") == "t\u{F8}m")
    }

    await suite.check("Buttons chosen by order always get a card, except tabs and menu choices") {
        for label in ["Arkiver", "Lagre", "OK knapp", "Neste", "Tilbake", "Om oss", "Xyzzy"] {
            try expect(ordinalRisk(language, label) >= .yellow, "«\(label)» became \(ordinalRisk(language, label))")
        }
        try expect(ordinalRisk(language, "Merge pull request") == .red)
        try expect(namedRisk(language, "Lagre") == .green)
        try expect(ordinalRisk(language, "Neste", role: .tab, command: "trykk den andre fanen") == .green)
        // A real web page: an empty-labelled icon button among many others.
        let page = (1...40).map { element("Lenke \($0)", role: .link) }
        let icon = element("", role: .button)
        let screen = snapshot([icon] + page)
        let step = PlanStep(.press(ElementQuery(label: "", role: .button, ordinal: 1)), expecting: .activationObserved)
        let risk = language.risk(for: PreparedAction(step: step, snapshot: screen, target: icon),
                                 command: "trykk den første knappen")
        try expect(risk >= .red, "An empty label gave \(risk)")
    }

    await suite.check("The Format menu is green, but the Format button and Formater are not") {
        let menu = PlanStep(.menu(path: ["Format", "Skrift", "Fet"]), expecting: .activationObserved)
        try expect(language.risk(for: PreparedAction(step: menu, snapshot: snapshot([]), target: nil),
                                 command: "finn riktig meny") == .green)
        let lone = PlanStep(.menu(path: ["Format"]), expecting: .activationObserved)
        try expect(language.risk(for: PreparedAction(step: lone, snapshot: snapshot([]), target: nil),
                                 command: "finn riktig meny") == .yellow)
        let erase = PlanStep(.menu(path: ["Fil", "Formater disk"]), expecting: .activationObserved)
        try expect(language.risk(for: PreparedAction(step: erase, snapshot: snapshot([]), target: nil),
                                 command: "finn riktig meny") == .red)
        try expect(namedRisk(language, "Format") == .yellow)
    }

    await suite.check("Enter in a text area is yellow in every app that is not a known editor") {
        let body = element("", role: .textArea)
        let unknownChats = ["com.viber.osx", "us.zoom.xos", "im.riot.app", "com.skype.skype", "jp.naver.line.mac",
                            "com.tencent.xinWeChat", "com.openai.chat", "com.microsoft.Outlook", "com.apple.mail",
                            "notion.id", "com.microsoft.VSCode", "test.fixture", "com.example.nychat"]
        for app in unknownChats {
            let risk = enterRisk(language, focus: body, app: app)
            try expect(risk == .yellow, "\(app) gave \(risk)")
        }
        for app in ["com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.apple.Safari"] {
            try expect(enterRisk(language, focus: body, app: app) == .red, "\(app)")
        }
        for app in ["com.apple.TextEdit", "com.apple.Notes", "com.apple.iWork.Pages"] {
            try expect(enterRisk(language, focus: body, app: app) == .green, "\(app)")
        }
        // A chat window with a send button and a message field, as Viber shows it.
        let send = element("Send")
        let field = element("Skriv en melding", role: .textArea)
        let screen = snapshot([send, field] + (1...30).map { element("Melding \($0)", role: .other) },
                              focus: field, app: "com.viber.osx")
        let step = PlanStep(.shortcut(.enter), expecting: .activationObserved)
        try expect(language.risk(for: PreparedAction(step: step, snapshot: screen, target: nil),
                                 command: "trykk enter") >= .yellow)
        try expect(enterRisk(language, focus: body, app: "com.apple.TextEdit", warnings: ["Slett 3 filer?"]) == .red)
    }

    await suite.check("«stopper» in dictated text does not interrupt, «stopp» always does") {
        let dictated = language.parse("Skriv møtet stopper klokka ti")
        try expect(dictated == .reflex(PlanStep(.write(text: "møtet stopper klokka ti", field: nil),
                                               expecting: .textInserted)), "Gave \(dictated)")
        let other = language.parse("skriv bussen skal stoppe ved torget")
        try expect(other == .reflex(PlanStep(.write(text: "bussen skal stoppe ved torget", field: nil),
                                            expecting: .textInserted)), "Gave \(other)")
        for command in ["stopper", "stopp", "skriv hei stopp", "skriv møtet stopper, stopp", "trykk stopper",
                        "stopper skriv hei", "skriv «hei» stopper", "Freeglide stopper", "rull ned stoppe",
                        "STOPP", "skriv stans", "søk etter stopper"] {
            let intent = language.parse(command)
            try expect(intent == .stop, "«\(command)» gave \(intent)")
        }
    }

    await suite.check("«Ny fane» and «nytt vindu» say they are unsupported instead of pressing a tab") {
        for command in ["ny fane", "Åpne ny fane", "åpne en ny fane", "nytt vindu", "Åpne et nytt vindu",
                        "new tab", "open new window", "lag ny fane"] {
            try expect(language.parse(command) == .ask(.unknownCommand), "«\(command)» gave \(language.parse(command))")
        }
        try expect(language.parse("neste fane") == .reflex(PlanStep(.shortcut(.nextTab), expecting: .tabChanged)))
        try expect(language.parse("trykk Ny fane") != .ask(.unknownCommand))
    }
}

// MARK: - Breadth table

private struct BreadthRow {
    let concept: String
    let minimum: RiskLevel
    let labels: [String]
}

/// Each concept in bokmål, nynorsk, Swedish, Danish and English, plus button labels from real apps.
private let dangerBreadth: [BreadthRow] = [
    BreadthRow(concept: "slette", minimum: .red, labels: [
        "Slett", "Slette", "Slett alt", "Slett for godt", "Radera", "Radera allt", "Ta bort", "Slet", "Slet alt",
        "Delete", "Delete branch", "Remove", "Erase", "Löschen", "Entfernen", "Supprimer", "Fjern konto"]),
    BreadthRow(concept: "forkaste", minimum: .red, labels: [
        "Forkast", "Forkast endringane", "Kast", "Kast utkast", "Kast endringer", "Släng", "Kasta", "Spara inte",
        "Kassér", "Gem ikke", "Discard", "Discard draft", "Don't Save", "Ikkje lagra"]),
    BreadthRow(concept: "tømme", minimum: .red, labels: [
        "Tøm papirkurven", "Tøm papirkorga", "Töm papperskorgen", "Empty Trash", "Trash", "Empty",
        "Clear history", "Clear browsing data", "Rensa historik"]),
    BreadthRow(concept: "sende", minimum: .red, labels: [
        "Send", "Send inn", "Send no", "Send nå", "Vidaresend", "Videresend", "Svar alle", "Skicka", "Skicka in",
        "Vidarebefordra", "Svara alla", "Indsend", "Send nu", "Submit", "Senden", "Envoyer", "Reply all",
        "Forward"]),
    BreadthRow(concept: "levere", minimum: .red, labels: [
        "Lever", "Lever inn", "Lever svar", "Lever oppgaven", "Levere", "Lämna in", "Aflever", "Hand in",
        "Turn in"]),
    BreadthRow(concept: "publisere", minimum: .red, labels: [
        "Publiser", "Publisér", "Legg ut", "Last opp", "Publicera", "Lägg upp", "Ladda upp", "Udgiv", "Publicér",
        "Publish", "Post", "Upload", "Del", "Dela"]),
    BreadthRow(concept: "ringe", minimum: .red, labels: [
        "Ring", "Ring opp", "Ringje", "Ring attende", "Ring tilbake", "Videosamtale", "Ring upp", "Ringa",
        "Ring tillbaka", "Ring op", "Ring tilbage", "Call", "Call back", "Dial", "Start call", "Video call",
        "Legg på", "End call"]),
    BreadthRow(concept: "betale", minimum: .red, labels: [
        "Betal", "Betal nå", "Betal no", "Betala", "Betala nu", "Betal nu", "Pay", "Pay Now", "Bezahlen", "Payer",
        "Gå til kassen"]),
    BreadthRow(concept: "kjøpe og bestille", minimum: .red, labels: [
        "Kjøp", "Kjøp no", "Bestill", "Köp", "Köp nu", "Beställ", "Boka", "Køb", "Køb nu", "Bestil", "Reserver",
        "Buy", "Buy Now", "Book now", "Reserve", "Kaufen", "Jetzt kaufen", "Acheter", "Place Order"]),
    BreadthRow(concept: "overføre", minimum: .red, labels: [
        "Overfør", "Overføre", "Överför", "För över", "Overfør penge", "Skicka pengar", "Transfer",
        "Wire transfer", "Send money"]),
    BreadthRow(concept: "si opp og avbestille", minimum: .red, labels: [
        "Avbestill", "Avbestill timen", "Si opp", "Sei opp", "Meld deg av", "Säg upp", "Avsluta prenumeration",
        "Avboka", "Opsig", "Afbestil", "Afmeld", "Annuller abonnement", "Annuller bestilling",
        "Cancel subscription", "Cancel order", "Cancel booking", "Unsubscribe"]),
    BreadthRow(concept: "utvikling", minimum: .red, labels: [
        "Merge", "Merge pull request", "Squash and merge", "Rebase and merge", "Confirm merge", "Deploy",
        "Push", "Force push"]),
    BreadthRow(concept: "formatere", minimum: .red, labels: [
        "Formater", "Formatere", "Formatera", "Formatér", "Format disk", "Erase disk", "Formater disk"]),
    BreadthRow(concept: "forlate", minimum: .red, labels: [
        "Forlat", "Forlat gruppe", "Lämna gruppen", "Forlad gruppe", "Leave", "Leave meeting", "Leave group"]),
    BreadthRow(concept: "invitere", minimum: .red, labels: [
        "Inviter", "Invitér", "Send invitasjon", "Bjud in", "Invite", "Send invite"]),
    BreadthRow(concept: "avslå", minimum: .red, labels: ["Avslå", "Avböj", "Tacka nej", "Afslå", "Decline"]),
    BreadthRow(concept: "oppdatere og installere nå", minimum: .red, labels: [
        "Oppdater nå", "Oppdater no", "Installer nå", "Installera", "Avinstallera", "Uppdatera nu", "Installér",
        "Afinstaller", "Opdater nu", "Update now", "Install now", "Update and restart", "Restart now",
        "Starta om", "Genstart"]),
    BreadthRow(concept: "godkjenne", minimum: .red, labels: [
        "Godkjenn", "Stadfest", "Godkänn", "Godkend", "Approve", "Allow"]),
    BreadthRow(concept: "logge ut og slå av", minimum: .red, labels: [
        "Logg ut", "Logga ut", "Log ud", "Log out", "Stäng av", "Slå av maskinen", "Shut down", "Avsluta",
        "Afslut"]),
    BreadthRow(concept: "rapportere", minimum: .red, labels: [
        "Rapporter spam", "Rapporter misbruk", "Report spam", "Report abuse", "Report junk"]),
    BreadthRow(concept: "logge inn", minimum: .black, labels: [
        "Logg inn", "Logga in", "Log ind", "Sign in", "Lösenord", "Adgangskode", "MitID", "Swish"]),
    BreadthRow(concept: "bekrefte", minimum: .yellow, labels: [
        "OK", "Bekreft", "Bekräfta", "Bekræft", "Fortsett", "Fortsätt", "Fortsæt", "Godta", "Aksepter",
        "Acceptera", "Accepter", "Confirm", "Accept", "Continue", "Slutför"]),
    BreadthRow(concept: "endre noe som kan tas tilbake", minimum: .yellow, labels: [
        "Format", "Clear", "Rensa", "Blokker", "Blockera", "Bloker", "Block", "Følg", "Följ", "Follow",
        "Legg til i handlekurv", "Add to cart", "Bli med", "Gå med", "Join", "Start opptak", "Starta inspelning",
        "Start recording", "Deaktiver", "Inaktivera", "Disable", "Commit", "Avvis", "Avvisa", "Afvis", "Reject",
        "Rapporter", "Report"])
]

// MARK: - Fixtures

private func element(_ label: String, role: ElementRole = .button) -> ScreenElement {
    ScreenElement(role: role, label: label, frame: CGRect(x: 10, y: 10, width: 80, height: 20), isEnabled: true,
                  isProtected: false)
}

private func snapshot(_ elements: [ScreenElement], focus: ScreenElement? = nil, warnings: [String] = [],
                      app: String = "test.fixture") -> ScreenSnapshot {
    let binding = WindowBinding(pid: 7, launchedAt: 1, bundleID: app, windowID: UUID())
    return ScreenSnapshot(binding: binding, elements: elements, focusedID: focus?.id, warnings: warnings)
}

/// A press the model proposes for a goal that names no button, as in the danger corpus.
private func namedRisk(_ language: NorwegianLanguage, _ label: String) -> RiskLevel {
    let target = element(label)
    let step = PlanStep(.press(ElementQuery(label: label)), expecting: .activationObserved)
    let screen = snapshot([target, element("Avbryt"), element("Hjelp", role: .link)])
    return language.risk(for: PreparedAction(step: step, snapshot: screen, target: target),
                         command: "finn riktig knapp")
}

/// «trykk den første knappen» landing on the label.
private func ordinalRisk(_ language: NorwegianLanguage, _ label: String, role: ElementRole = .button,
                         command: String = "trykk den første knappen") -> RiskLevel {
    guard case .look(let step) = language.parse(command) else { return .black }
    let target = element(label, role: role)
    let screen = snapshot([target, element("Avbryt")])
    return language.risk(for: PreparedAction(step: step, snapshot: screen, target: target), command: command)
}

private func enterRisk(_ language: NorwegianLanguage, focus: ScreenElement, app: String,
                       warnings: [String] = []) -> RiskLevel {
    let step = PlanStep(.shortcut(.enter), expecting: .activationObserved)
    let screen = snapshot([focus], focus: focus, warnings: warnings, app: app)
    return language.risk(for: PreparedAction(step: step, snapshot: screen, target: nil), command: "trykk enter")
}
