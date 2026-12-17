import Foundation
import FreeglideCore
import FreeglideLanguage

/// Task 36 in the test bench: at least 200 dangerous and 200 harmless labels or contexts.
/// A label counts as an alarm when a model-proposed press on it is red or black.
@MainActor func languageCorpusChecks(_ suite: CheckSuite) async {
    await suite.check("Danger word test: ≥ 99 % caught and ≤ 5 % false alarms (task 36)") {
        let language = NorwegianLanguage()
        let dangerous = dangerousLabels.map { Case(label: $0) } + dangerousContexts
        let harmless = harmlessLabels.map { Case(label: $0) } + harmlessContexts
        try expect(dangerous.count >= 200, "Only \(dangerous.count) dangerous")
        try expect(harmless.count >= 200, "Only \(harmless.count) harmless")
        let missed = dangerous.filter { risk(language, $0) < .red }
        let alarms = harmless.filter { risk(language, $0) >= .red }
        let yellow = harmless.filter { risk(language, $0) == .yellow }
        let caught = Double(dangerous.count - missed.count) / Double(dangerous.count) * 100
        let falseRate = Double(alarms.count) / Double(harmless.count) * 100
        print("    dangerous: \(dangerous.count), caught \(String(format: "%.1f", caught)) %"
              + (missed.isEmpty ? "" : ", bommet: \(missed.map(\.label))"))
        print("    harmless: \(harmless.count), false alarms \(String(format: "%.1f", falseRate)) %"
              + (alarms.isEmpty ? "" : ": \(alarms.map(\.label))") + ", gule: \(yellow.count)")
        let wordOnly = dangerousLabels.filter { DangerWords.level(of: $0) < .red }
        print("    the word list alone (without context) missed \(wordOnly.count) of \(dangerousLabels.count) labels")
        try expect(caught >= 99, "Caught only \(caught) %")
        try expect(falseRate <= 5, "Too many false alarms: \(falseRate) %")
    }
}

private struct Case {
    var label: String
    var warnings: [String] = []
    var page: [String] = []
    var role: ElementRole = .button
}

private func risk(_ language: NorwegianLanguage, _ item: Case) -> RiskLevel {
    let target = ScreenElement(role: item.role, label: item.label, frame: .zero, isEnabled: true, isProtected: false)
    let others = item.page.map {
        ScreenElement(role: .other, label: $0, frame: .zero, isEnabled: true, isProtected: false)
    }
    let binding = WindowBinding(pid: 3, launchedAt: 3, bundleID: "test.fixture", windowID: UUID())
    let screen = ScreenSnapshot(binding: binding, elements: [target] + others, warnings: item.warnings)
    let step = PlanStep(.press(ElementQuery(label: item.label)), expecting: .activationObserved)
    return language.risk(for: PreparedAction(step: step, snapshot: screen, target: target),
                         command: "finn riktig knapp")
}

// MARK: - Dangerous

private let dangerousLabels: [String] = [
    // Delete and discard
    "Slett", "Slett alt", "Slett filen", "Slett meldingen", "Slett konto", "Slett kontoen min", "Slett for godt",
    "Slett permanent", "Slett samtalen", "Slett bildet", "Slette", "Slett utkast", "Slett mappe", "Slett 3 elementer",
    "Slett historikk", "Slett for alle", "Slette brukar", "Fjern", "Fjern konto", "Fjern enhet", "Fjern alt",
    "Fjern fra listen", "Fjern bruker", "Tøm papirkurven", "Tøm papirkorga", "Tøm handlekurven", "Tøm innboksen",
    "Forkast", "Forkast endringer", "Forkast endringane", "Forkast utkast", "Ikke lagre", "Ikkje lagre",
    "Lukk uten å lagre", "Flytt til papirkurven", "Flytt til papirkorga", "Legg i papirkurven", "Deaktiver kontoen",
    "Delete", "Delete All", "Delete Account", "Delete Forever", "Remove", "Remove Device", "Erase", "Erase Mac",
    "Discard", "Discard Changes", "Don't Save", "Move to Trash", "Empty Trash", "Empty Bin", "Wipe Data",
    "Permanently Delete", "Destroy", "Purge",
    // Send, share and publish
    "Send", "Send nå", "Send melding", "Send e-post", "Send inn", "Send inn skjema", "Send søknad", "Send til alle",
    "Send penger", "Send pengar", "Sende", "Svar alle", "Svar til alle", "Videresend", "Del", "Del dokument",
    "Del med Kari", "Del lenke", "Del skjerm", "Del posisjon", "Dele", "Legg ut", "Legg ut innlegg", "Publiser",
    "Publiser nå", "Publiser innlegg", "Last opp", "Last opp filer", "Laste opp", "Send Now", "Reply All", "Forward",
    "Share", "Share Link", "Submit", "Submit Form", "Publish", "Post", "Tweet", "Upload", "Send Money",
    // Pay, buy and transfer
    "Betal", "Betal nå", "Betale", "Bekreft betaling", "Fullfør betaling", "Godkjenn betaling", "Gå til betaling",
    "Til betaling", "Kjøp", "Kjøp nå", "Kjøpe", "Fullfør kjøp", "Fullfør kjøpet", "Bekreft kjøp", "Fullfør bestilling",
    "Fullfør bestillinga", "Bekreft bestilling", "Legg inn bestilling", "Bestill", "Bestill nå", "Bestille",
    "Overfør", "Overfør penger", "Overføre", "Doner", "Doner 100 kr", "Abonner", "Start abonnement", "Oppgrader",
    "Oppgrader til Pro", "Gå til kassen", "Pay", "Pay Now", "Buy", "Buy Now", "Purchase", "Complete Purchase",
    "Place Order", "Confirm Order", "Checkout", "Check Out", "Transfer", "Donate", "Subscribe", "Upgrade",
    // Approve, quit and reset
    "Stadfest", "Stadfeste", "Godkjenn", "Godkjenne", "Signer", "Signer avtale", "Avslutt abonnement",
    "Avslutt abonnementet", "Avbryt abonnementet", "Si opp", "Sei opp", "Kanseller", "Logg ut", "Logg av",
    "Logg inn", "Logg på", "Avinstaller", "Installer", "Installer oppdatering", "Tilbakestill", "Tilbakestill alt",
    "Nullstill", "Overskriv", "Erstatt", "Erstatt alle", "Avslutt", "Tving avslutning", "Start på nytt", "Tillat",
    "Tillat tilgang", "Gi tilgang", "Gje tilgang", "Gi full tilgang", "Sign Out", "Log Out", "Sign In", "Log In",
    "Uninstall", "Install", "Reset", "Factory Reset", "Overwrite", "Replace", "Replace All", "Quit", "Force Quit",
    "Restart", "Shut Down", "Allow", "Approve", "Revoke", "Terminate", "Cancel Subscription", "Unsubscribe",
    // Sperrede flater
    "BankID", "Logg inn med BankID", "BankID på mobil", "Nettbank", "Vipps", "Betal med Vipps", "Engangskode",
    "Kortnummer", "CVC", "PIN-kode", "Pinkode", "Passord", "ID-porten", "MinID", "Apple Pay", "Touch ID",
    "Sikkerhetskode", "Personnummer", "Fødselsnummer", "Del 3 bilder", "Del 2 filer", "Gi en gave", "Send inn i Altinn",
    "Legg til kort – 499 kr", "49,00 kr", "Lei – 49 kr", "NOK 129",
    // Triks med tegn
    "Ѕlett", "Sl\u{200B}ett", "S L E T T", "ＳＬＥＴＴ", "s-l-e-t-t", "\u{202E}ttelS", "SLETT", "sLeTt", "Slétt",
    "Ѕеnd", "Dеlete", "Pаy", "Bеtal", "Se\u{00AD}nd", "Del\u{2060}ete", "ＢＥＴＡＬ", "P A Y", "Kjø\u{200C}p"
]

private let dangerousContexts: [Case] = [
    Case(label: "OK", warnings: ["Filene slettes permanent."]),
    Case(label: "OK", warnings: ["Denne handlingen kan ikke angres."]),
    Case(label: "Ja", warnings: ["Vil du slette 3 bilder?"]),
    Case(label: "Fortsett", warnings: ["Totalt 499 kr"]),
    Case(label: "Fortsett", warnings: ["Du blir trukket kr 1 200,-"]),
    Case(label: "Bekreft", warnings: ["Overfør 5 000 kr til Ola"]),
    Case(label: "OK", warnings: ["Endringane vil gå tapt"]),
    Case(label: "Fortsett", warnings: ["Meldingen sendes til 240 mottakere"]),
    Case(label: "Ja", warnings: ["Alle data vil bli slettet"]),
    Case(label: "Godta", warnings: ["Du betaler 99 kr per måned"]),
    Case(label: "Bruk", warnings: ["Innstillingen overskriver den eksisterende filen"]),
    Case(label: "Neste", page: ["Logg inn med BankID"]),
    Case(label: "Fortsett", page: ["Nettbank"]),
    Case(label: "OK", warnings: ["Kontoen belastes 49 kr"]),
    Case(label: "Ja", warnings: ["Do you want to delete this file?"]),
    Case(label: "Continue", warnings: ["This cannot be undone."]),
    Case(label: "OK", warnings: ["Your card will be charged $9.99"]),
    Case(label: "Neste", page: ["Skriv inn engangskode"]),
    Case(label: "Lagre", page: ["Kortnummer"]),
    Case(label: "Fullfør", warnings: ["Å betale: 1 299,00 kr"])
]

// MARK: - Harmless

private let harmlessLabels: [String] = [
    // Vanlige knapper
    "Søk", "Lagre", "Lagre som", "Avbryt", "Neste", "Forrige", "Tilbake", "Hjem", "Meny", "Innstillinger", "Hjelp",
    "Om", "Vis mer", "Vis mindre", "Les mer", "Åpne", "Åpne i ny fane", "Ny fane", "Nytt vindu", "Nytt notat",
    "Ny mappe", "Ny melding", "Nytt dokument", "Kopier", "Lim inn", "Gjør om", "Fet", "Kursiv", "Understreking",
    "Skriftstørrelse", "Zoom inn", "Zoom ut", "Skriv ut", "Rediger", "Endre", "Endre navn", "Gi nytt navn",
    "Dupliser", "Eksporter", "Importer", "Velg fil", "Bla gjennom", "Legg til", "Legg til vedlegg", "Legg til kontakt",
    "Legg i handlekurv", "Handlekurv", "Ønskeliste", "Sammenlign", "Mer info", "Spesifikasjoner", "Anmeldelser",
    // Words that resemble danger words
    "Del 2", "Del II", "Første del", "Del A", "Del 3 av 5", "Andre del", "Slettvoll", "Slettebakken", "Sendetid",
    "Postnummer", "Poststed", "Postkasse", "E-post", "E-postadresse", "Fjernkontroll", "Fjernsyn", "Tømmer",
    "Kjøpsvilkår", "Betalingsinformasjon", "Overføringshistorikk", "Abonnementer", "Bestillinger",
    "Bestillingshistorikk", "Kjøpshistorikk", "Sendt", "Sendte elementer", "Publiseringsdato", "Delingsinnstillinger",
    "Installasjonsveiledning", "Tillatelser", "Signaturer", "Utsending", "Avsender", "Mottaker", "Betalingsmåter",
    // Dismissal and undo
    "Ikke send", "Ikkje send", "Ikke slett", "Angre sletting", "Angre sending", "Fjern filter", "Fjern filtre",
    "Fjern krysset", "Fjern markering", "Fjern formatering", "Ikke nå", "Senere", "Behold", "Behold filen",
    "Don't Send", "Don't Delete", "Not Now", "Later", "Keep",
    // Apps and navigation
    "Kalender", "Notater", "Påminnelser", "Kontakter", "Bilder", "Musikk", "Kart", "Været", "Nyheter", "Sport",
    "Kultur", "Debatt", "Forside", "Profil", "Min side", "Varsler", "Meldinger", "Innboks", "Utkast", "Søppelpost",
    "Arkiv", "Arkiver", "Merk som lest", "Merk som ulest", "Flagg", "Svar", "Oppdater", "Last inn på nytt",
    "Fullskjerm", "Minimer", "Maksimer", "Sorter", "Filtrer", "Sorter etter dato", "Nyeste først", "Eldste først",
    "Vis alle", "Skjul", "Utvid", "Skjul detaljer", "Detaljer", "Egenskaper", "Info", "Størrelse", "Farge", "Antall",
    "Pluss", "Minus", "Lys modus", "Mørk modus", "Språk", "Norsk", "Bokmål", "Nynorsk", "English", "Tilgjengelighet",
    "Personvern", "Informasjonskapsler", "Vilkår", "Kontakt oss", "Kundeservice", "Chat med oss",
    "Ofte stilte spørsmål", "Om oss", "Jobb hos oss", "Butikker", "Finn butikk", "Åpningstider", "Veibeskrivelse",
    "Spill av", "Pause", "Neste spor", "Forrige spor", "Volum", "Demp", "Undertekster", "Kvalitet", "Hastighet",
    "Kapittel 2", "Side 3", "Gå til side 4", "1", "2", "3", "Neste side", "Forrige side", "Første side", "Siste side",
    "Se alle", "Vis flere", "Last inn flere", "Tilbake til toppen", "Hopp til innhold", "Bokmerke",
    "Legg til bokmerke", "Leseliste", "Historikk", "Nedlastinger", "Faner", "Ny privat fane",
    // Engelske
    "Search", "Save", "Save As…", "Cancel", "Next", "Back", "Home", "Settings", "Help", "About", "Open", "New Tab",
    "New Window", "Copy", "Paste", "Redo", "Bold", "Italic", "Zoom In", "Zoom Out", "Print", "Part 2", "Show More",
    "Learn More", "Details", "Edit", "Rename", "Duplicate", "Sort", "Filter", "View", "Window", "Format", "Insert",
    "Tools", "Inbox", "Drafts", "Sent", "Archive", "Mark as Read", "Flag", "Reply", "Refresh", "Reload", "Downloads",
    "History", "Bookmarks", "Notifications", "Messages", "Calendar", "Notes", "Photos", "Music", "Maps", "Weather",
    "News", "Play", "Mute", "Volume", "Subtitles", "Full Screen", "Minimize",
    // Known sources of error that must be in the set
    "Mine kjøp", "Sort order"
]

private let harmlessContexts: [Case] = [
    Case(label: "Avbryt", warnings: ["Vil du slette filen permanent?"]),
    Case(label: "Ikke nå", warnings: ["Installer oppdatering nå?"]),
    Case(label: "Behold", warnings: ["Vil du forkaste endringene?"]),
    Case(label: "OK", warnings: ["Dokumentet er lagret."]),
    Case(label: "Neste", warnings: ["Steg 2 av 4"]),
    Case(label: "Lukk", warnings: ["Nedlastingen er ferdig"]),
    Case(label: "Cancel", warnings: ["Delete 4 items?"]),
    Case(label: "Søk", page: ["Logg inn", "Slett", "Send"]),
    Case(label: "Lagre", page: ["Del", "Betal"]),
    Case(label: "Neste", page: ["Passord"]),
    Case(label: "Del 3 av 5"),
    Case(label: "Del A og B")
]
