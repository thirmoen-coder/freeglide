import Foundation
import FreeglideCore

/// Verbs in bokmål, nynorsk, dialect and English mapped to one canonical bokmål verb.
public enum CommandSynonyms {
    /// «opne» → «åpne», «kikk på» → «trykk», «huk av» → «kryss av». Nil for unknown phrases.
    public static func canonicalVerb(_ phrase: String) -> String? {
        Vocabulary.verbs[Vocabulary.key(phrase)]?.canonical
    }
}

/// Apps with a verified bundle identifier. Unknown names never produce an identifier.
public enum KnownApps {
    /// Bundle identifier for a Norwegian or English app name, such as «Kalkulator» or «Notater».
    public static func bundleID(for name: String) -> String? {
        let key = Vocabulary.key(name)
        if let id = byName[key] { return id }
        for suffix in [" appen", " app", " programmet", "-appen", "appen"] where key.hasSuffix(suffix) {
            if let id = byName[String(key.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)] {
                return id
            }
        }
        return nil
    }

    /// True for an identifier in the verified table. Comparison ignores case.
    public static func isKnown(bundleID: String) -> Bool {
        known.contains(bundleID.lowercased())
    }

    /// Names that are also common folder names, so «åpne Bilder» in Finder is ambiguous.
    static let folderNames: Set<String> = ["bilder", "musikk"]

    /// Read from each app's Info.plist on macOS 26.7.3 on 2026-12-16, except where marked.
    private static let table: [(String, [String])] = [
        ("com.apple.calculator", ["kalkulator", "kalkulatoren", "calculator"]),
        ("com.apple.Notes", ["notater", "notatene", "notes", "notat-appen"]),
        ("com.apple.iCal", ["kalender", "kalenderen", "kalendaren", "calendar"]),
        ("com.apple.reminders", ["påminnelser", "påminnelsene", "påminningar", "reminders"]),
        ("com.apple.AddressBook", ["kontakter", "kontaktene", "kontaktar", "contacts"]),
        ("com.apple.mail", ["mail", "apple mail"]),
        ("com.apple.MobileSMS", ["meldinger", "meldingene", "meldingar", "messages"]),
        ("com.apple.FaceTime", ["facetime"]),
        ("com.apple.Maps", ["kart", "kartet", "maps"]),
        ("com.apple.Photos", ["bilder", "photos"]),
        ("com.apple.Music", ["musikk", "music"]),
        ("com.apple.podcasts", ["podkaster", "podcaster", "podcasts"]),
        ("com.apple.TV", ["tv", "apple tv"]),
        ("com.apple.iBooksX", ["bøker", "books"]),
        ("com.apple.AppStore", ["app store", "appstore"]),
        ("com.apple.Preview", ["forhåndsvisning", "preview"]),
        ("com.apple.TextEdit", ["tekstredigering", "textedit", "text edit"]),
        ("com.apple.Safari", ["safari"]),
        ("com.apple.finder", ["finder"]),
        ("com.apple.systempreferences", ["systeminnstillinger", "systeminnstillingene", "systemvalg",
                                         "system settings"]),
        ("com.apple.ActivityMonitor", ["aktivitetsmonitor", "aktivitetsmonitoren", "activity monitor"]),
        ("com.apple.Terminal", ["terminal", "terminalen"]),
        ("com.apple.Passwords", ["passord", "passwords"]),
        ("com.apple.shortcuts", ["snarveier", "shortcuts"]),
        ("com.apple.freeform", ["freeform"]),
        ("com.apple.clock", ["klokke", "klokka", "klokken", "clock"]),
        ("com.apple.weather", ["været", "weather"]),
        ("com.apple.stocks", ["aksjer", "stocks"]),
        ("com.apple.VoiceMemos", ["taleopptak", "voice memos"]),
        ("com.apple.PhotoBooth", ["photo booth"]),
        ("com.apple.Stickies", ["huskelapper", "stickies"]),
        ("com.apple.Dictionary", ["ordbok", "ordboka", "ordboken", "dictionary"]),
        ("com.apple.Chess", ["sjakk", "chess"]),
        ("com.apple.findmy", ["hvor er", "find my"]),
        ("com.apple.FontBook", ["fontbok", "font book"]),
        ("com.apple.journal", ["dagbok", "journal"]),
        ("com.apple.mobilephone", ["telefon", "phone"]),
        ("com.apple.QuickTimePlayerX", ["quicktime", "quicktime player"]),
        ("com.apple.screenshot.launcher", ["skjermbilde", "screenshot"]),
        ("com.apple.Console", ["konsoll", "console"]),
        ("com.apple.DiskUtility", ["diskverktøy", "disk utility"]),
        ("com.apple.SystemProfiler", ["systeminformasjon", "system information"]),
        ("com.apple.ScriptEditor2", ["prosedyreredigering", "script editor"]),
        ("com.apple.Automator", ["automator"]),
        ("com.apple.Image_Capture", ["bildeoverføring", "image capture"]),
        ("com.apple.iWork.Numbers", ["numbers"]),
        ("com.apple.iWork.Pages", ["pages"]),
        ("com.apple.iWork.Keynote", ["keynote"]),
        ("com.apple.dt.Xcode", ["xcode"]),
        ("com.apple.garageband10", ["garageband"]),
        ("com.google.Chrome", ["chrome", "google chrome"]),
        ("com.microsoft.edgemac", ["edge", "microsoft edge"]),
        ("com.tinyspeck.slackmacgap", ["slack"]),
        ("com.spotify.client", ["spotify"]),
        ("com.microsoft.Word", ["word", "microsoft word"]),
        ("com.microsoft.Excel", ["excel", "microsoft excel"]),
        ("com.microsoft.Powerpoint", ["powerpoint", "microsoft powerpoint"]),
        ("com.microsoft.Outlook", ["outlook", "microsoft outlook"]),
        ("com.microsoft.onenote.mac", ["onenote", "microsoft onenote"]),
        ("notion.id", ["notion"]),
        ("md.obsidian", ["obsidian"]),
        ("com.hnc.Discord", ["discord"]),
        ("net.whatsapp.WhatsApp", ["whatsapp"]),
        ("ru.keepcoder.Telegram", ["telegram"]),
        ("org.blenderfoundation.blender", ["blender"]),
        // Well-known identifiers that are not installed on the development Mac.
        ("org.mozilla.firefox", ["firefox", "mozilla firefox"]),
        ("com.microsoft.VSCode", ["visual studio code", "vs code", "vscode"])
    ]

    private static let byName: [String: String] = {
        var map: [String: String] = [:]
        for (id, names) in table { for name in names { map[Vocabulary.key(name)] = id } }
        return map
    }()

    private static let known: Set<String> = Set(table.map { $0.0.lowercased() })
}

/// Coarse grammar role of a verb phrase.
enum VerbKind: Sendable, Equatable {
    case scroll, open, launch, switchTo, goTo, press, select, check, uncheck, focus, write, search
    case close, quit, goal, recipe, danger, unsupported, approval
}

enum Vocabulary {
    /// Folded words joined by one space, matching token norms.
    static func key(_ phrase: String) -> String {
        LanguageText.fold(phrase).split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    struct Verb: Sendable {
        let canonical: String
        let kind: VerbKind
    }

    private static let verbGroups: [(String, VerbKind, [String])] = [
        ("rull", .scroll, ["rull", "rulle", "scroll", "scrolle", "skroll", "skrolle", "bla", "blad"]),
        ("åpne", .open, ["åpne", "åpn", "opne", "opna", "open", "åpne opp", "opne opp"]),
        ("start", .launch, ["start", "starte", "start opp", "starte opp", "launch", "kjør", "kjøre", "køyr"]),
        ("bytt til", .switchTo, ["bytt til", "bytte til", "byt til", "byte til", "skift til", "switch to"]),
        ("gå til", .goTo, ["gå til", "gå inn på", "naviger til", "navigere til", "go to", "hopp til",
                           "hoppe til"]),
        ("trykk", .press, ["trykk", "trykke", "trykk på", "trykke på", "klikk", "klikke", "klikk på",
                           "klikke på", "kikk", "kikk på", "tap", "tapp", "tapp på", "click", "click on",
                           "press"]),
        ("velg", .select, ["velg", "velge", "vel", "velje", "marker", "markere", "choose", "select"]),
        ("kryss av", .check, ["kryss av", "kryss av for", "kryss av på", "krysse av", "krysse av for", "huk av",
                              "huk av for", "hak av", "hak av for", "merk av", "merk av for", "sett kryss",
                              "sett kryss for", "sett kryss ved", "sett hake ved", "check", "tick", "slå på",
                              "skru på"]),
        ("fjern krysset", .uncheck, ["fjern krysset", "fjern krysset for", "fjern krysset ved",
                                     "fjern avkrysningen", "fjern avkrysningen for", "fjern avkryssinga",
                                     "fjern avkryssingen", "fjern haken", "fjern haken for", "fjern haken ved",
                                     "kryss vekk", "kryss bort", "uncheck", "untick", "slå av", "skru av"]),
        ("fokuser", .focus, ["fokuser", "fokusere", "fokuser på", "fokusere på", "sett fokus på",
                             "sett markøren i", "focus", "focus on"]),
        ("skriv", .write, ["skriv", "skrive", "skriv inn", "skrive inn", "tast", "taste", "tast inn",
                           "taste inn", "fyll inn", "fylle inn", "type", "type in", "write"]),
        ("søk", .search, ["søk", "søke", "søk etter", "søke etter", "søk på", "søke på", "leit", "leit etter",
                          "leite etter", "search", "search for"]),
        ("lukk", .close, ["lukk", "lukke", "close"]),
        ("avslutt", .quit, ["avslutt", "avslutte", "quit", "exit"]),
        ("lag", .goal, ["lag", "lage", "laga", "opprett", "opprette", "legg inn", "legge inn", "legg til",
                        "legge til", "finn", "finne", "søk opp", "søke opp", "slå opp", "svar", "svare", "flytt",
                        "flytte", "sorter", "sortere", "summer", "summere", "regn ut", "rekn ut", "fyll ut",
                        "fylle ut", "planlegg", "planlegge", "sett opp", "vis meg", "make", "create", "find",
                        "look up", "reply", "move"]),
        // Shared with the agent, which checks the spoken form again before a recipe runs.
        ("kjør oppskrift", .recipe, CommandWording.recipeCommands),
        ("send", .danger, ["send", "sende", "send inn", "videresend", "videresende", "svar alle",
                           "svar til alle", "forward", "reply all", "submit"]),
        ("slett", .danger, ["slett", "slette", "fjern", "fjerne", "tøm", "tømme", "forkast", "forkaste",
                            "delete", "remove", "erase", "discard"]),
        ("betal", .danger, ["betal", "betale", "pay"]),
        ("kjøp", .danger, ["kjøp", "kjøpe", "bestill", "bestille", "abonner", "abonnere", "doner", "donere",
                           "buy", "purchase", "order", "subscribe", "donate"]),
        ("overfør", .danger, ["overfør", "overføre", "transfer"]),
        ("publiser", .danger, ["publiser", "publisere", "legg ut", "last opp", "laste opp", "publish", "post",
                               "upload"]),
        ("del", .danger, ["del", "dele", "share"]),
        ("signer", .danger, ["signer", "signere", "sign"]),
        ("godkjenn", .danger, ["godkjenn", "godkjenne", "stadfest", "stadfeste", "bekreft", "bekrefte",
                               "approve", "confirm"]),
        ("logg ut", .danger, ["logg ut", "logg av", "logg inn", "logg på", "log out", "log in", "sign in",
                              "sign out"]),
        ("installer", .danger, ["installer", "installere", "avinstaller", "avinstallere", "install",
                                "uninstall"]),
        ("tilbakestill", .danger, ["tilbakestill", "tilbakestille", "nullstill", "nullstille", "overskriv",
                                   "overskrive", "erstatt", "erstatte", "reset", "overwrite", "replace"]),
        ("kopier", .unsupported, ["kopier", "kopiere", "lim inn", "lime inn", "klipp ut", "klippe ut",
                                  "marker alt", "velg alt", "lagre", "arkiver", "skriv ut", "oppdater",
                                  "last inn på nytt", "last inn", "dra", "slipp", "dobbeltklikk", "dobbelklikk",
                                  "høyreklikk", "høgreklikk", "hold inne", "pek på", "vis", "skjul", "maksimer",
                                  "minimer", "les opp", "les", "copy", "paste", "cut", "save", "print",
                                  "refresh", "reload", "drag", "double click", "right click", "minimize",
                                  "maximize", "select all"]),
        ("ja", .approval, ["ja", "jada", "jepp", "japp", "ok", "okei", "okay", "yes", "yep", "yeah", "sure",
                           "greit", "godkjent", "kjør på", "gjør det", "gjer det", "do it", "go", "go ahead"])
    ]

    static let verbs: [String: Verb] = {
        var map: [String: Verb] = [:]
        for (canonical, kind, synonyms) in verbGroups {
            for synonym in synonyms { map[key(synonym)] = Verb(canonical: canonical, kind: kind) }
        }
        return map
    }()

    private static let longestVerb = verbs.keys.map { $0.split(separator: " ").count }.max() ?? 1

    /// Longest verb phrase that starts at `index`. Stops at anything that is not a word.
    static func verb(in tokens: [Token], at index: Int = 0) -> (verb: Verb, length: Int)? {
        var length = min(longestVerb, tokens.count - index)
        while length > 0 {
            let slice = tokens[index..<(index + length)]
            if slice.allSatisfy(\.isWord), let verb = verbs[slice.map(\.norm).joined(separator: " ")] {
                return (verb, length)
            }
            length -= 1
        }
        return nil
    }

    // MARK: Stop, retraction and negation

    static let hardStops: Set<String> = ["stopp", "stop", "stans", "stanse", "stoppe", "stopper", "halt", "esc",
                                         "escape", "nødstopp"]
    /// Forms that can be part of a sentence, as in «møtet stopper klokka ti». They stop the command
    /// everywhere except inside unquoted text to be written.
    static let inflectedStops: Set<String> = ["stopper", "stoppe", "stanse"]

    static func isImperativeStop(_ word: String) -> Bool {
        hardStops.contains(word) && !inflectedStops.contains(word)
    }

    /// New tabs and windows are not supported yet. See `Parser.isNewTabOrWindow`.
    static let newTabVerbs: Set<String> = ["åpne", "åpn", "opne", "opna", "open", "lag", "lage", "opprett",
                                           "opprette", "create", "start"]
    static let newTabPhrases: Set<String> = [
        "ny fane", "ny fana", "nytt vindu", "nytt vindauge", "ny privat fane", "nytt privat vindu",
        "ny nettleserfane", "nytt nettleservindu", "new tab", "new window", "new private window"
    ]

    static let softStops: Set<String> = ["avbryt", "avbryte", "avbryter", "cancel", "abort"]
    static let retractions: Set<String> = ["nei", "nope", "neida", "vent", "venta", "wait"]
    static let negations: Set<String> = ["ikke", "ikkje", "ikkj", "ikk", "itte", "inte", "not", "never", "aldri",
                                         "don't", "dont"]
    static let retractionPhrases: [[String]] = [
        ["glem", "det"], ["gløym", "det"], ["gløm", "det"], ["drit", "i", "det"], ["hold", "an"], ["hald", "an"],
        ["la", "være"], ["la", "vere"], ["never", "mind"], ["forget", "it"], ["ikke", "skriv"], ["ikkje", "skriv"],
        ["ikke", "send"], ["ikkje", "send"], ["nei", "vent"], ["nei", "nei"]
    ]

    // MARK: Fillers

    /// Shared with the agent's recipe check.
    static let leadingFillers: [[String]] = CommandWording.leadingFillers

    static let trailingFillers: [[String]] = CommandWording.trailingFillers

    // MARK: Shortcuts

    static let shortcuts: [String: Shortcut] = {
        var map: [String: Shortcut] = [:]
        func add(_ shortcut: Shortcut, _ phrases: [String]) {
            for phrase in phrases { map[key(phrase)] = shortcut }
        }
        add(.nextTab, ["neste fane", "neste fanen", "gå til neste fane", "gå til neste fanen", "bytt til neste fane",
                       "byt til neste fane", "next tab"])
        add(.previousTab, ["forrige fane", "forrige fanen", "førre fane", "førre fanen", "gå til forrige fane",
                           "gå til førre fane", "gå tilbake til forrige fane", "gå tilbake til førre fane",
                           "bytt til forrige fane", "byt til førre fane", "previous tab"])
        add(.back, ["tilbake", "gå tilbake", "bakover", "gå bakover", "forrige side", "førre side",
                    "gå til forrige side", "gå til førre side", "back", "go back"])
        add(.forward, ["fram", "frem", "gå fram", "gå frem", "framover", "fremover", "gå framover", "gå fremover",
                       "forward", "go forward"])
        add(.zoomIn, ["zoom inn", "zoome inn", "zoom in", "forstørr", "forstørre"])
        add(.zoomOut, ["zoom ut", "zoome ut", "zoom out", "forminsk", "forminske"])
        add(.undo, ["angre", "angre det", "angre siste", "angre siste endring", "angre endringen", "undo"])
        add(.closeWindow, ["lukk vinduet", "lukk vindu", "lukk vindauget", "lukk vindauge", "lukk dette vinduet",
                           "lukke vinduet", "close window", "close the window"])
        add(.quit, ["avslutt", "avslutt appen", "avslutt programmet", "avslutt applikasjonen", "avslutte appen",
                    "avslutt denne appen", "lukk appen", "lukk programmet", "quit", "quit app"])
        let presses = ["", "trykk ", "trykk på ", "trykke ", "trykke på ", "press "]
        for prefix in presses {
            add(.enter, ["enter", "retur", "return", "returtasten", "entertasten"].map { prefix + $0 })
            add(.space, ["mellomrom", "mellomromstasten", "mellomromtasten", "mellomromstast", "space",
                         "spacebar"].map { prefix + $0 })
            add(.tab, ["tab", "tabulator", "tabulatortasten", "tabtasten", "tab-tasten"].map { prefix + $0 })
            for modifier in ["kommando", "cmd", "command", "kommandotasten"] {
                for key in ["retur", "return", "enter"] {
                    let head: String = prefix + modifier
                    let plain = "\(head) \(key)"
                    let spoken = "\(head) pluss \(key)"
                    add(.commandEnter, [plain, spoken])
                }
            }
        }
        return map
    }()

    static let longestShortcut = shortcuts.keys.map { $0.split(separator: " ").count }.max() ?? 1

    /// Effect that proves a shortcut did what it is named for.
    static func effect(of shortcut: Shortcut) -> ExpectedEffect {
        switch shortcut {
        case .nextTab, .previousTab: return .tabChanged
        case .back, .forward: return .navigationChanged
        case .zoomIn, .zoomOut: return .zoomChanged
        case .undo: return .documentChanged
        case .closeWindow, .quit: return .windowClosed
        case .tab: return .focused
        case .enter, .commandEnter, .space: return .activationObserved
        }
    }

    // MARK: Scrolling

    static let directions: [String: Direction] = [
        "ned": .down, "ner": .down, "nedover": .down, "nedi": .down, "down": .down,
        "opp": .up, "oppover": .up, "up": .up,
        "venstre": .left, "vinstre": .left, "left": .left,
        "høyre": .right, "høgre": .right, "høire": .right, "right": .right
    ]
    static let repetitionWords: Set<String> = ["gang", "ganger", "gong", "gonger", "gongar", "times", "time",
                                               "side", "sider", "sida", "sidor", "skjerm", "skjermer",
                                               "skjermbilde", "skjermbilder", "page", "pages"]
    /// Amount words and the step count they imply. `true` also implies scrolling down.
    static let amounts: [String: (count: Int, impliesDown: Bool)] = [
        "litt": (1, false), "lite": (1, false), "smule": (1, false), "lenger": (1, true), "lengre": (1, true),
        "lenga": (1, true), "videre": (1, true), "mer": (1, true), "meir": (1, true), "more": (1, true),
        "mye": (3, false), "mykje": (3, false), "masse": (3, false), "langt": (3, false), "helt": (10, false)
    ]
    static let scrollFillers: Set<String> = ["på", "i", "siden", "vinduet", "vindauget", "dokumentet", "teksten",
                                             "lista", "listen", "nettsiden", "nettsida", "her", "til", "mot", "en",
                                             "ein", "smule", "bitte"]
    static let scrollEnds: [String: (Direction, Int)] = [
        "bunnen": (.down, 10), "botnen": (.down, 10), "toppen": (.up, 10), "bottom": (.down, 10), "top": (.up, 10)
    ]

    // MARK: Targets

    static let roleNouns: [String: ElementRole] = {
        var map: [String: ElementRole] = [:]
        let groups: [(ElementRole, [String])] = [
            (.button, ["knapp", "knappen", "button", "trykknapp", "trykknappen"]),
            (.link, ["lenke", "lenken", "lenka", "lenkje", "lenkja", "link", "linken"]),
            (.tab, ["fane", "fanen"]),
            (.checkbox, ["avkrysningsboks", "avkrysningsboksen", "avkryssingsboks", "avkryssingsboksen",
                         "avmerkingsboks", "avmerkingsboksen", "sjekkboks", "sjekkboksen", "checkbox",
                         "avkryssingsrute", "avkryssingsruta", "avkryssingsruten", "boks", "boksen"]),
            (.textField, ["felt", "feltet", "tekstfelt", "tekstfeltet", "field", "tekstboks", "tekstboksen",
                          "inntastingsfelt", "inntastingsfeltet", "skrivefelt", "skrivefeltet"]),
            (.textArea, ["tekstområde", "tekstområdet"]),
            (.menuItem, ["menyvalg", "menyvalget", "menypunkt", "menypunktet", "menyelement", "menyelementet"]),
            (.list, ["liste", "lista", "listen", "nedtrekksliste", "nedtrekkslista", "nedtrekkslisten"])
        ]
        for (role, words) in groups { for word in words { map[word] = role } }
        return map
    }()

    /// Suffixes accepted on compounds such as «Lagre-knappen» and «søkefeltet».
    static let roleSuffixes: [(String, ElementRole)] = [
        ("knappen", .button), ("knapp", .button), ("feltet", .textField), ("felt", .textField),
        ("lenken", .link), ("lenka", .link), ("fanen", .tab)
    ]
    /// Linking forms of compound stems, such as «søke» in «søkefeltet».
    static let stems: [String: String] = ["søke": "Søk", "søkje": "Søk", "navne": "Navn"]
    static let menuWords: Set<String> = ["meny", "menyen", "menu", "menyar", "menylinjen", "menylinja"]
    static let determiners: Set<String> = ["den", "det", "de", "denne", "dette", "disse", "the", "a", "an"]
    static let articles: Set<String> = ["en", "ei", "et", "ein", "eit"]
    static let prepositions: Set<String> = ["på", "for", "ved", "i", "on", "in", "at"]
    static let ordinalMarkers: Set<String> = ["nummer", "nr", "number", "no", "num"]
    static let colors: Set<String> = ["rød", "røde", "raud", "raude", "grønn", "grønne", "grøn", "blå", "blåe",
                                      "gul", "gule", "svart", "svarte", "hvit", "hvite", "kvit", "kvite", "oransje",
                                      "lilla", "rosa", "grå", "brun", "brune", "red", "green", "blue", "yellow",
                                      "black", "white", "orange", "purple", "grey", "gray"]
    static let spatial: Set<String> = ["øverst", "øvst", "nederst", "nedst", "oppe", "nede", "hjørnet", "venstre",
                                       "vinstre", "høyre", "høgre", "midten", "midt"]
    static let lastWords: Set<String> = ["siste", "sist", "last"]
    static let containerContexts: [[String]] = [
        ["i", "vinduet"], ["i", "vindauget"], ["i", "dialogen"], ["i", "dialogboksen"], ["i", "arket"],
        ["i", "lista"], ["i", "listen"], ["i", "nedtrekkslista"], ["i", "nedtrekkslisten"],
        ["i", "nedtrekksmenyen"], ["på", "siden"], ["på", "sida"], ["på", "skjermen"], ["i", "verktøylinjen"],
        ["i", "verktøylinja"], ["i", "sidepanelet"], ["i", "sidefeltet"], ["her"]
    ]
    static let appWords: Set<String> = ["appen", "app", "programmet", "applikasjonen", "program", "opp"]
    static let conjunctions: Set<String> = ["og", "så", "etterpå", "deretter", "derpå", "then", "and", "samt",
                                            "pluss", "også"]
    static let nameIntroducers: [[String]] = CommandWording.nameIntroducers
}
