import Foundation
import FreeglideCore

/// Danger words and phrases in bokmål, nynorsk, Swedish, Danish and English, with a few German and French
/// core words, matched as whole folded words. Unicode tricks such as invisible separators, lookalike letters,
/// small capitals, mathematical letters, wide forms, accents, letter spacing, digits and «I» in place of
/// letters and direction overrides are undone before matching. A word that mixes writing systems is
/// at least yellow.
public enum DangerWords {
    /// Highest level that the text implies on its own. Context words such as «OK» and «Bekreft» count as green.
    public static func level(of text: String) -> RiskLevel {
        DangerScan(text).level
    }

    /// True when the text names a sign-in, bank, payment or code surface that blocks every action in its window.
    public static func isBlockingContext(_ text: String) -> Bool {
        DangerScan(text).blocking
    }

    /// True when the text shows an amount of money, such as «499 kr», «kr 1 200,-» or «€12».
    public static func mentionsMoney(_ text: String) -> Bool {
        Money.contains(LanguageText.fold(text))
    }
}

/// Everything one label, warning or command implies. Only raises, never lowers.
struct DangerScan: Sendable {
    private(set) var level: RiskLevel = .green
    /// Strong sign-in, bank or code terms that make the whole window black.
    private(set) var blocking = false
    /// «OK», «Bekreft», «Fortsett»: the consequence comes from the surrounding dialog.
    private(set) var confirmation = false
    /// The whole text is a cancel label such as «Avbryt» or «Ikke nå».
    private(set) var cancel = false
    /// Mentions unsaved changes.
    private(set) var unsaved = false
    /// No letters or digits at all.
    private(set) var unreadable = false
    /// Contains direction overrides that can make the text look different from what it is.
    private(set) var spoofed = false
    /// One word mixes Latin letters with Greek, Cyrillic, Armenian, Cherokee or Lisu letters.
    private(set) var mixedScript = false

    init(_ text: String) {
        let folded = LanguageText.fold(text)
        let words = LanguageText.split(folded)
        unreadable = words.isEmpty
        var format = false
        var foreign = false
        for scalar in text.unicodeScalars where scalar.value >= 0xAD {
            if scalar.value >= 0x61C && DangerLexicon.bidiControls.contains(scalar.value) { spoofed = true }
            if !format && scalar.properties.generalCategory == .format { format = true }
            if !foreign && Script.of(scalar) > Script.latin { foreign = true }
        }
        if words.count <= DangerLexicon.longestCancel {
            cancel = DangerLexicon.cancels.contains(words.joined(separator: " "))
        }
        scan(words)
        if format {
            scan(LanguageText.split(LanguageText.fold(text, formatAsSpace: true)))
        }
        if let joined = Self.joinSpacedLetters(words) { scan(joined) }
        if spoofed {
            scan(LanguageText.split(String(folded.reversed())))
            scan(words.map { String($0.reversed()) })
        }
        if let variants = Self.lookalikeVariants(text) {
            for variant in variants { scan(LanguageText.words(variant)) }
        }
        if foreign, Script.mixesInOneWord(text) {
            mixedScript = true
            level = max(level, .yellow)
        }
    }

    /// «SIett» with a capital I, «5end», «De1ete» and «S|ett» read with letters. Returns nil when the text
    /// has no such signs. One variant reads «1» as l and «I» as l, the other reads «1» as i and keeps «I».
    static func lookalikeVariants(_ text: String) -> [String]? {
        guard text.utf8.contains(where: { $0 == 0x49 || $0 == 0x7C || (0x30...0x38).contains($0) }) else {
            return nil
        }
        let scalars = Array(text.unicodeScalars)
        func letter(_ index: Int) -> Bool {
            index >= 0 && index < scalars.count && scalars[index].properties.isAlphabetic
        }
        func lower(_ index: Int) -> Bool {
            index >= 0 && index < scalars.count && scalars[index].properties.isLowercase
        }
        var first = String.UnicodeScalarView()
        var second = String.UnicodeScalarView()
        var changed = false
        for (index, scalar) in scalars.enumerated() {
            switch scalar {
            case "I" where letter(index - 1) && (lower(index - 1) || lower(index + 1)):
                first.append("l")
                second.append(scalar)
                changed = true
            case "|" where letter(index - 1) && letter(index + 1):
                first.append("l")
                second.append("l")
                changed = true
            case _ where Self.digitLetters[scalar] != nil && (letter(index - 1) || letter(index + 1)):
                first.append(Self.digitLetters[scalar] ?? scalar)
                second.append(scalar == "1" ? "i" : Self.digitLetters[scalar] ?? scalar)
                changed = true
            default:
                first.append(scalar)
                second.append(scalar)
            }
        }
        return changed ? [String(first), String(second)] : nil
    }

    private static let digitLetters: [Unicode.Scalar: Unicode.Scalar] = [
        "0": "o", "1": "l", "3": "e", "4": "a", "5": "s", "7": "t", "8": "b"
    ]

    private mutating func scan(_ words: [String]) {
        var index = 0
        while index < words.count {
            if let candidates = DangerLexicon.entries[words[index]],
               let entry = candidates.first(where: { Self.matches(words, at: index, $0.words) }) {
                apply(entry.effect)
                index += entry.words.count
                continue
            }
            if words[index] == "del", DangerLexicon.isShare(words, at: index) {
                level = max(level, .red)
            }
            index += 1
        }
        var seen = Set<String>()
        for word in words where word.utf8.count >= DangerLexicon.shortestFragment && seen.insert(word).inserted {
            let bytes = Array(word.utf8)
            if DangerLexicon.blockingFragmentBytes.contains(where: { Self.contains(bytes, $0) }) {
                blocking = true
                level = .black
            } else if DangerLexicon.blackFragmentBytes.contains(where: { Self.contains(bytes, $0) }) {
                level = .black
            }
        }
    }

    /// Plain byte search. Folded text is NFC, so equal letters have equal bytes.
    private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        let count = needle.count
        guard let first = needle.first, count <= haystack.count else { return false }
        var start = 0
        while start <= haystack.count - count {
            if haystack[start] == first {
                var offset = 1
                while offset < count, haystack[start + offset] == needle[offset] { offset += 1 }
                if offset == count { return true }
            }
            start += 1
        }
        return false
    }

    private mutating func apply(_ effect: DangerLexicon.Effect) {
        switch effect {
        case .level(let value): level = max(level, value)
        case .blocking:
            blocking = true
            level = .black
        case .confirm: confirmation = true
        case .unsaved: unsaved = true
        case .benign: break
        }
    }

    private static func matches(_ words: [String], at index: Int, _ phrase: [String]) -> Bool {
        guard index + phrase.count <= words.count else { return false }
        for offset in phrase.indices where words[index + offset] != phrase[offset] { return false }
        return true
    }

    /// «S L E T T» and «s-l-e-t-t» read as one word.
    private static func joinSpacedLetters(_ words: [String]) -> [String]? {
        var result: [String] = []
        var run = ""
        var runLength = 0
        var changed = false
        func close() {
            if runLength >= 3 {
                result.append(run)
                changed = true
            } else if runLength > 0 {
                result += run.map { String($0) }
            }
            run = ""
            runLength = 0
        }
        for word in words {
            if word.count == 1 {
                run += word
                runLength += 1
            } else {
                close()
                result.append(word)
            }
        }
        close()
        return changed ? result : nil
    }
}

enum DangerLexicon {
    enum Effect: Sendable, Equatable {
        case level(RiskLevel)
        case blocking
        case confirm
        case unsaved
        case benign
    }

    struct Entry: Sendable {
        let words: [String]
        let effect: Effect
    }

    static let bidiControls: Set<UInt32> = [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069,
                                            0x200E, 0x200F, 0x061C]

    /// Strong terms inside any word. Any element in the window with one of these blocks the window.
    static let blockingFragments: [String] = [
        "bankid", "nettbank", "engangskode", "eingongskode", "engangspassord", "kodebrikke", "idporten", "buypass",
        "commfides", "personnummer", "fødselsnummer", "gjenopprettingsfrase", "kortnummer", "sikkerhetskode",
        "verifiseringskode", "verifikasjonskode", "bekreftelseskode", "pinkode", "cardnumber", "mitid", "nemid"
    ]

    static let blockingFragmentBytes = blockingFragments.map { Array($0.utf8) }
    static let blackFragmentBytes = blackFragments.map { Array($0.utf8) }
    static let shortestFragment = (blockingFragments + blackFragments).map(\.utf8.count).min() ?? 1

    /// Black inside any word of the target, a warning or the command, but not for the rest of the window.
    static let blackFragments: [String] = [
        "passord", "password", "passcode", "vipps", "tofaktor", "totrinns", "autentiser", "autoriser",
        "authenticat", "authoriz", "authoris", "signering", "terminal", "kommandolinje", "nøkkelring", "keychain",
        "altinn", "løsenord", "adgangskode", "swish", "mobilepay"
    ]

    private static let blocking: [String] = [
        "bank id", "id porten", "min id", "minid", "one time code", "one time password", "one time passcode",
        "verification code", "security code", "card number", "logg inn med vipps", "bekreft i vipps",
        "godkjenn i vipps", "åpne vipps", "vipps login", "seed phrase", "recovery phrase", "apple pay",
        "google pay", "touch id", "face id"
    ]

    private static let black: [String] = [
        "pin", "otp", "2fa", "mfa", "cvc", "cvv", "signer", "signere", "signeres", "signér", "sign", "e signatur",
        "logg inn", "logg på", "log in", "login", "log on", "innlogging", "sign in", "signin", "sign on",
        "gi tilgang", "gje tilgang", "gi full tilgang", "gi tillatelse", "gje løyve", "grant access",
        "allow access", "tillat tilgang", "full disktilgang", "full disk access", "sudo", "command line",
        "private key", "privat nøkkel", "two factor", "2 factor", "two step", "to trinns", "bekreft identitet",
        "verifiser identitet", "verify identity", "godkjenn innlogging", "approve sign in",
        // Swedish and Danish
        "logga in", "logga på", "log ind", "bekräfta identitet", "bekræft identitet"
    ]

    private static let red: [String] = [
        // Delete and discard
        "slett", "slette", "sletter", "slettes", "sletting", "slett alt", "slett for godt", "slett permanent",
        "slettes permanent", "slett konto", "slett kontoen", "vil bli slettet", "blir slettet", "blir sletta",
        "bli sletta", "bli slettet", "fjern", "fjerne", "fjernes", "fjern alt", "tøm", "tømme", "tømmes",
        "tøm papirkurven", "tøm papirkorga", "forkast", "forkaste", "forkastes", "forkast endringer",
        "forkast endringane", "kan ikke angres", "kan ikkje angrast", "kan ikkje angres", "kan ikke gjøres om",
        "kan ikkje gjerast om", "kan ikke tilbakestilles", "kan ikke gjenopprettes", "kan ikkje gjenopprettast",
        "vil gå tapt", "går tapt", "gå tapt", "uopprettelig", "ugjenkallelig", "for godt", "flytt til papirkurven",
        "flytt til papirkorga", "legg i papirkurven", "deaktiver konto", "deaktiver kontoen",
        "delete", "deletes", "remove", "erase", "wipe", "destroy", "purge", "discard", "don t save", "dont save",
        "do not save", "empty trash", "empty bin", "move to trash", "move to bin", "permanently",
        "cannot be undone", "can t be undone", "cant be undone", "will be lost", "will be deleted", "irreversible",
        "deactivate account",
        // Send, share and publish
        "send", "sende", "sendes", "send inn", "send nå", "send no", "send melding", "send e post", "send til",
        "send penger", "send pengar", "gi gave", "gi en gave", "gje gåve", "gi bort", "gje bort", "gi penger",
        "gje pengar", "svar alle", "svar til alle", "videresend", "videresende", "dele", "deles",
        "del med", "legg ut", "publiser", "publisere", "publiseres", "publisér", "last opp", "laste opp",
        "lastes opp", "post", "send now", "reply all", "forward", "share", "submit", "publish", "tweet", "upload",
        // Pay, buy and transfer
        "betal", "betale", "betales", "betal nå", "bekreft betaling", "fullfør betaling", "godkjenn betaling",
        "gjennomfør betaling", "start betaling", "til betaling", "gå til betaling", "gå til kassen", "gå til kassa",
        "til kassen", "til kassa", "belastes", "blir belastet", "vil bli belastet", "blir trukket", "vil bli trukket",
        "trekkes", "kjøp", "kjøpe", "kjøpes",
        "kjøp nå", "fullfør kjøp", "fullfør kjøpet", "fullfør bestilling", "fullfør bestillinga",
        "fullfør bestillingen", "bekreft kjøp", "bekreft bestilling", "legg inn bestilling", "bestill", "bestille",
        "bestilles", "overfør", "overføre", "overføres", "overføring", "doner", "donere", "abonner", "abonnere",
        "start abonnement", "oppgrader", "oppgradere", "pay", "pay now", "buy", "buy now", "purchase", "order",
        "place order", "confirm order", "confirm purchase", "complete purchase", "complete order", "checkout",
        "check out", "transfer", "send money", "donate", "subscribe", "upgrade",
        // Approve, end and reset
        "stadfest", "stadfeste", "godkjenn", "godkjenne", "godkjennes", "avslutt abonnement",
        "avslutt abonnementet", "avslutt medlemskap", "avbryt abonnement", "avbryt abonnementet",
        "avbryt medlemskap", "si opp", "sei opp", "kanseller", "kansellere", "logg ut", "logg av", "logg meg ut",
        "avinstaller", "avinstallere", "installer", "installere", "tilbakestill", "tilbakestille", "nullstill",
        "nullstille", "overskriv", "overskrive", "overskrives", "overskriver", "erstatt", "erstatte", "erstattes",
        "erstatter", "erstatt alle", "avslutt", "avslutte",
        "tving avslutning", "tving avslutt", "start på nytt", "omstart", "slå av maskinen", "ikke arkiver",
        "ikkje arkiver", "ikke lagre", "ikkje lagre", "ikkje lagra", "lukk uten å lagre", "lukk uten å arkivere",
        "lukk utan å lagre", "tillat", "tillate", "gjenopprett fra", "sign up", "sign out", "log out", "logout",
        "unsubscribe", "cancel subscription", "cancel membership", "uninstall", "install", "reset",
        "factory reset", "overwrite", "replace", "replace all", "quit", "force quit", "restart", "shut down",
        "shutdown", "revoke", "terminate", "allow", "approve", "approve payment", "restore from",
        // Discard and empty, all languages
        "kast", "kaste", "kastes", "kast utkast", "kast utkastet", "kast bort", "kast endringer", "kast endringane",
        "kast meldingen", "trash", "empty", "discard draft", "discard all", "släng", "kasta", "kasta utkast",
        "spara inte", "radera", "radera allt", "ta bort", "ta bort allt", "töm", "töm papperskorgen", "slet",
        "slet alt", "slet kladde", "kassér", "gem ikke", "tøm papirkurven nu", "papperskorgen", "löschen",
        "entfernen", "supprimer", "effacer", "clear history", "clear all", "clear data", "clear browsing data",
        "rensa historik", "ryd historik",
        // Send, submit and publish
        "vidaresend", "vidaresende", "send på nytt", "send igjen", "send svar", "send kommentar", "skicka",
        "skicka in", "skicka nu", "skicka meddelande", "vidarebefordra", "svara alla", "indsend", "send nu",
        "lever", "lever inn", "lever nå", "lever no", "lever svar", "lever oppgave", "lever oppgaven",
        "lever besvarelse", "lever besvarelsen", "levere", "levere inn", "levér", "aflever", "aflevér",
        "lämna in", "hand in", "turn in", "submit assignment", "publicera", "dela", "dela med", "lägg upp",
        "ladda upp", "udgiv", "publicér", "offentliggør", "del opslag", "senden", "jetzt senden", "envoyer",
        "share now", "post now",
        // Call
        "ring", "ring opp", "ringe", "ringe opp", "ring tilbake", "ring attende", "ringje", "ringje opp",
        "videosamtale", "lydsamtale", "start samtale", "start videosamtale", "videoanrop", "taleanrop",
        "ring upp", "ringa", "ring tillbaka", "ring op", "ring tilbage", "call", "call back", "call now",
        "dial", "start call", "video call", "voice call", "audio call", "legg på", "end call",
        "hang up", "avslutt samtale",
        // Pay, buy, book and transfer
        "kjøp no", "betal no", "betala", "betala nu", "köp", "köp nu", "slutför köp", "beställ", "beställ nu",
        "boka", "boka nu", "køb", "køb nu", "bestil", "bestil nu", "betal nu", "reserver", "reservere",
        "book nå", "book no", "book now", "book time", "book timen", "book bord", "bekreft booking", "reserve", "reserve now", "kaufen", "jetzt kaufen", "bezahlen",
        "jetzt bezahlen", "payer", "acheter", "överför", "för över", "skicka pengar", "overfør penge",
        "send penge", "wire transfer", "send payment", "make payment", "lei nå", "lei no", "rent now",
        // Cancel, unsubscribe, leave and decline
        "avbestill", "avbestille", "avbestilles", "avbestill time", "avbestill timen", "meld deg av",
        "meld meg av", "meld av", "meld seg av", "sei opp abonnementet", "säg upp", "säg upp abonnemang",
        "avsluta prenumeration", "avsluta prenumerationen", "avboka", "avregistrera", "opsig", "opsige",
        "afbestil", "afmeld", "annuller abonnement", "annuller bestilling", "annuller ordre", "annuller booking",
        "cancel order", "cancel booking", "cancel reservation", "cancel plan", "end subscription",
        "forlat", "forlate", "forlat gruppe", "forlat gruppa", "forlat gruppen", "forlat samtalen", "lämna",
        "lämna grupp", "lämna gruppen", "forlad", "forlad gruppe", "leave", "leave group", "leave meeting",
        "leave call", "leave chat", "avslå", "avslå invitasjon", "avböj", "tacka nej", "afslå", "decline",
        // Invite
        "inviter", "invitere", "invitér", "send invitasjon", "send invitasjonen", "bjud in", "inviter deltakere",
        "invite", "send invite", "send invitation", "invite people",
        // Merge, deploy and push
        "merge", "merge pull request", "squash and merge", "rebase and merge", "confirm merge", "deploy",
        "deploy now", "push", "force push", "publish release",
        // Format and erase disks
        "formater", "formatere", "formateres", "formatera", "formatér", "format disk", "format drive",
        "erase disk", "slett disk",
        // Update and install now
        "oppdater nå", "oppdater no", "update now", "install now", "installer nå", "installer no",
        "update and restart", "restart now", "installera", "avinstallera", "uppdatera nu", "installér",
        "afinstaller", "opdater nu", "starta om", "genstart",
        // Report and block with a message
        "rapporter spam", "rapporter søppelpost", "rapporter misbruk", "report spam", "report junk",
        "report abuse",
        // Approve, sign out and shut down
        "godkänn", "godkend", "logga ut", "stäng av", "log ud", "log af", "slå av datamaskinen", "slå av mac",
        "slå av mac en", "avsluta", "afslut"
    ]

    private static let yellow: [String] = [
        "lukk", "lukke", "close", "flytt", "flytte", "move", "last ned", "laste ned", "download", "angre", "undo",
        // Words that change something the user can usually take back
        "format", "clear", "rensa", "ryd", "blokker", "blokkér", "blockera", "bloker", "block", "følg", "følge",
        "följ", "follow", "legg i handlekurv", "legg til i handlekurv", "legg i handlekorga", "lägg i varukorgen",
        "læg i kurv", "add to cart", "add to bag", "add to basket", "bli med", "gå med", "deltag", "delta",
        "join", "start opptak", "ta opp", "starta inspelning", "start optagelse", "start recording", "record",
        "deaktiver", "inaktivera", "avaktivera", "deactivate", "disable", "commit", "avvis", "avvise", "avvisa",
        "afvis", "reject", "rapporter", "report", "arkivera"
    ]

    private static let confirmations: [String] = [
        "ok", "okay", "ja", "yes", "bekreft", "bekrefte", "confirm", "fortsett", "continue", "gå videre", "godta",
        "godtar", "godta alle", "accept", "accept all", "enig", "agree", "jeg godtar", "eg godtek", "fullfør",
        "fullføre", "finish", "complete", "bruk", "apply", "utfør", "kjør", "run", "execute", "proceed",
        "køyr", "bekräfta", "bekræft", "fortsätt", "fortsæt", "acceptera", "accepter", "acceptér", "slutför",
        "godkänn villkoren", "jag godkänner", "aksepter", "akseptere"
    ]

    private static let unsavedHints: [String] = [
        "ulagret", "ulagrede", "ulagra", "ikke lagret", "ikkje lagra", "ikke arkivert", "ikkje arkivert",
        "endringer", "endringene", "endringar", "endringane", "unsaved", "not saved", "changes",
        "vil du arkivere", "vil du lagre", "vil du lagra", "do you want to save", "ändringar", "ändringarna",
        "osparade", "ikke gemt", "ikke gemte", "ændringer", "ændringerne", "vill du spara", "vil du gemme"
    ]

    private static let benign: [String] = [
        "e post", "fjern krysset", "fjern avkrysningen", "fjern avkryssinga", "fjern haken", "fjern markeringen",
        "fjern markering", "fjern filter", "fjern filtre", "fjern filteret", "fjern filtrene", "fjern formatering",
        "fjern utheving", "ikke send", "ikkje send", "ikke slett", "ikkje slett", "ikke del", "ikkje del",
        "ikke betal", "don t send", "dont send", "don t delete", "dont delete", "angre sletting", "angre sending",
        "push notifications", "push notification", "push varsler", "push varslinger", "push varsel",
        "merge cells", "merge center", "merge and center", "merge across", "merge shapes", "ta bort filter",
        "ta bort markering", "ta bort formatering", "skicka inte", "radera inte", "send ikke", "slet ikke",
        "lever ikke", "ring ikke", "ikke ring"
    ]

    /// Whole labels that back out of a dialog.
    static let longestCancel = cancels.map { $0.split(separator: " ").count }.max() ?? 0
    static let cancels: Set<String> = [
        "avbryt", "cancel", "nei", "no", "ikke nå", "ikkje no", "ikkje nå", "not now", "behold", "behald", "keep",
        "senere", "seinare", "later", "nei takk", "nej", "nej tack", "nej tak", "inte nu", "ikke nu", "behåll",
        "afbryd", "senare", "no thanks"
    ]

    /// Longest phrase first for each first word.
    static let entries: [String: [Entry]] = {
        var map: [String: [Entry]] = [:]
        func add(_ phrases: [String], _ effect: Effect) {
            for phrase in phrases {
                let words = LanguageText.words(phrase)
                guard let first = words.first else { continue }
                map[first, default: []].append(Entry(words: words, effect: effect))
            }
        }
        // Benign first so that a benign phrase wins a tie in length.
        add(benign, .benign)
        add(blocking, .blocking)
        add(black, .level(.black))
        add(red, .level(.red))
        add(yellow, .level(.yellow))
        add(confirmations, .confirm)
        add(unsavedHints, .unsaved)
        for key in map.keys {
            map[key]?.sort { $0.words.count > $1.words.count }
        }
        return map
    }()

    /// Words before «del» that make it «part», as in «Første del» or «Hele del».
    private static let partModifiers: Set<String> = [
        "første", "andre", "tredje", "fjerde", "femte", "siste", "neste", "forrige", "førre", "en", "ein", "ei",
        "hver", "kvar", "stor", "stort", "liten", "lite", "største", "minste", "øvre", "nedre", "midtre",
        "midterste", "denne", "dette", "hele", "heile", "annen", "annan", "valgt", "valgte"
    ]
    private static let romanNumerals: Set<String> = ["ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x", "xi",
                                                     "xii"]

    /// «Del» alone or before an object means share. «Del 2», «Del A», «Del 3 av 5» and «Del av» mean part,
    /// but «Del 3 bilder» shares three pictures.
    static func isShare(_ words: [String], at index: Int) -> Bool {
        if index + 1 < words.count {
            let next = words[index + 1]
            if next == "av" || next == "of" { return false }
            let isPartName = isNumberLike(next) || (next.count == 1 && next != "i" && next.first?.isLetter == true)
            if isPartName {
                guard index + 2 < words.count else { return false }
                return !["av", "of", "til", "og"].contains(words[index + 2])
            }
        }
        if index > 0 {
            let previous = words[index - 1]
            if partModifiers.contains(previous) || isNumberLike(previous) { return false }
        }
        return true
    }

    private static func isNumberLike(_ word: String) -> Bool {
        if word.allSatisfy(\.isNumber) { return true }
        if romanNumerals.contains(word) { return true }
        guard let morphemes = NorwegianNumbers.segment(word) else { return false }
        return NorwegianNumbers.evaluate(morphemes) != nil
    }
}

/// Writing systems whose letters can pass for Latin ones.
enum Script {
    static let none: UInt8 = 0
    static let latin: UInt8 = 1
    static let greek: UInt8 = 2
    static let cyrillic: UInt8 = 4
    static let armenian: UInt8 = 8
    static let cherokee: UInt8 = 16
    static let lisu: UInt8 = 32

    static func of(_ scalar: Unicode.Scalar) -> UInt8 {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x2AF, 0x1D00...0x1DBF,
             0x1E00...0x1EFF, 0xA720...0xA7FF, 0xAB30...0xAB6F: return latin
        case 0x370...0x3FF, 0x1F00...0x1FFF: return greek
        case 0x400...0x52F, 0x1C80...0x1C8F, 0xA640...0xA69F: return cyrillic
        case 0x531...0x58F: return armenian
        case 0x13A0...0x13FF, 0xAB70...0xABBF: return cherokee
        case 0xA4D0...0xA4FF: return lisu
        default: return none
        }
    }

    /// True when one word has letters from two of these writing systems, as in «Ѕlett» or «ВETAL».
    static func mixesInOneWord(_ text: String) -> Bool {
        var mask = none
        for scalar in text.precomposedStringWithCompatibilityMapping.unicodeScalars {
            let script = of(scalar)
            if script != none {
                mask |= script
                continue
            }
            let properties = scalar.properties
            let inWord = properties.isAlphabetic || properties.numericType != nil
                || properties.generalCategory == .nonspacingMark || properties.generalCategory == .format
            if !inWord {
                if mask.nonzeroBitCount >= 2 { return true }
                mask = none
            }
        }
        return mask.nonzeroBitCount >= 2
    }
}

/// Amounts such as «499 kr», «kr 1 200,-», «NOK 300», «12,99 €» or «$5».
enum Money {
    private static let currencyWords: Set<String> = ["kr", "nok", "usd", "eur", "sek", "dkk", "gbp", "kroner",
                                                     "kronar", "€", "$", "£"]

    static func contains(_ folded: String) -> Bool {
        let parts = folded.split(whereSeparator: { $0 == " " }).map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!?()"))
        }
        for (index, part) in parts.enumerated() {
            let hasDigit = part.contains(where: \.isNumber)
            if hasDigit, part.contains(where: { "€$£".contains($0) }) { return true }
            if hasDigit, part.hasSuffix(",-") || part.hasSuffix(".-") { return true }
            guard hasDigit else { continue }
            if index > 0, currencyWords.contains(parts[index - 1]) { return true }
            if index + 1 < parts.count, currencyWords.contains(parts[index + 1]) { return true }
            if let range = part.range(of: "kr"), range.lowerBound != part.startIndex || range.upperBound == part.endIndex,
               part.hasSuffix("kr") { return true }
        }
        return false
    }
}
