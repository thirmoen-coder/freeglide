import Foundation
import FreeglideCore
import FreeglideSkills
import FreeglideSpeech

/// Every string a user can see, in bokmål. Move to a string catalog when adding a locale.
/// Values taken from other apps are passed in already cleaned by `SafeText`.
public enum AppStrings {
    // MARK: Menu

    public static let quit = "Avslutt"
    public static let placeholder = "Under utvikling"
    package static let quitApp = "Avslutt \(Brand.name)"
    package static let write = "Skriv en kommando …"
    package static let stop = "Stopp"
    package static let settings = "Innstillinger …"
    package static let recipesMenu = "Oppskrifter …"
    package static let activityMenu = "Aktivitet …"
    package static let helpMenu = "Hjelp og angre …"
    package static let welcomeMenu = "Kom i gang …"
    package static let settingsTitle = "Innstillinger for \(Brand.name)"
    package static let welcomeTitle = "Kom i gang med \(Brand.name)"

    package static func menuStatus(_ phase: OverlayState.Phase) -> String {
        switch phase {
        case .hidden, .result: "\(Brand.name) er klar"
        case .composing: "Venter på kommandoen din"
        case .listening: "Lytter"
        case .transcribing: "Tolker talen"
        case .working: "Arbeider"
        case .approval: "Venter på svaret ditt"
        }
    }

    // MARK: Overlay

    package static let listening = "Jeg lytter …"
    package static let listeningHint = "Slipp tasten når du er ferdig"
    package static let transcribing = "Tolker det du sa"
    package static let composerPlaceholder = "Hva skal jeg gjøre?"
    package static let composerHint = "Skriv én kommando, for eksempel «rull ned» eller «trykk Lagre»."
    package static let composerWaiting = "Finner vinduet ditt …"
    package static let submit = "Utfør"
    package static let close = "Lukk"
    package static let escape = "esc"
    package static let rewrite = "Skriv på nytt"
    package static let writeInstead = "Skriv i stedet"
    package static let openPermissions = "Vis tilganger"
    package static let openSpeech = "Vis talemodell"
    package static let emptyCommand = "Skriv en kommando først."
    package static let earlierUncertain = "Forrige steg kan ha blitt utført. Sjekk det før du går videre."
    package static let overlayLabel = "\(Brand.name), kommandopanel"
    package static let stopHint = "Stopper oppdraget med en gang. Esc gjør det samme."

    package static func quoted(_ text: String) -> String {
        text.contains("«") && text.contains("»") ? text : "«\(text)»"
    }

    package static func phase(_ phase: AgentPhase) -> String {
        switch phase {
        case .routing: "Forstår kommandoen"
        case .observing: "Leser vinduet"
        case .planning: "Finner neste steg"
        case .previewing: "Viser målet"
        case .awaitingApproval: "Venter på svaret ditt"
        case .executing: "Utfører"
        case .verifying: "Kontrollerer resultatet"
        case .stopped: "Stopper"
        }
    }

    package static func stepStatus(_ status: StepRow.Status) -> String {
        switch status {
        case .active: "pågår"
        case .confirmed: "bekreftet"
        case .failed: "ikke bekreftet"
        case .uncertain: "usikkert"
        }
    }

    // MARK: Steps

    package static func step(_ action: Action, target: String, app: String) -> String {
        switch action {
        case .scroll(.up, _): "Rull opp"
        case .scroll(.down, _): "Rull ned"
        case .scroll(.left, _): "Rull til venstre"
        case .scroll(.right, _): "Rull til høyre"
        case .shortcut(let key): shortcut(key)
        case .openApp: "Åpne \(app)"
        case .menu(let path): "Velg \(path.map { SafeText.label($0) }.joined(separator: " › "))"
        case .press: target.isEmpty ? "Trykk det som er rammet inn" : "Trykk \(quoted(target))"
        case .focus: target.isEmpty ? "Gå til det som er rammet inn" : "Gå til \(quoted(target))"
        case .write: target.isEmpty ? "Skriv tekst" : "Skriv i \(quoted(target))"
        }
    }

    package static func shortcut(_ key: Shortcut) -> String {
        switch key {
        case .nextTab: "Neste fane"
        case .previousTab: "Forrige fane"
        case .back: "Gå tilbake"
        case .forward: "Gå fremover"
        case .zoomIn: "Zoom inn"
        case .zoomOut: "Zoom ut"
        case .undo: "Angre"
        case .closeWindow: "Lukk vinduet"
        case .enter: "Trykk Retur"
        case .commandEnter: "Trykk ⌘Retur"
        case .space: "Trykk mellomrom"
        case .tab: "Trykk Tab"
        case .quit: "Avslutt appen"
        }
    }

    package static func role(_ role: ElementRole) -> String {
        switch role {
        case .button: "Knapp"
        case .textField: "Tekstfelt"
        case .textArea: "Tekstområde"
        case .checkbox: "Avkrysningsboks"
        case .menuItem: "Menyvalg"
        case .link: "Lenke"
        case .tab: "Fane"
        case .list: "Liste"
        case .scrollArea: "Rulleområde"
        case .other: "Element"
        }
    }

    /// Describe only what was observed, never what the button was supposed to do.
    package static func confirmed(_ effect: ExpectedEffect, target: String, app: String) -> String {
        func name(_ label: String, else fallback: String) -> String { label.isEmpty ? fallback : quoted(label) }
        let item = name(target, else: "Målet")
        return switch effect {
        case .frontmost: "\(app) er åpen."
        case .focused: "\(item) er aktivt."
        case .textInserted: "Teksten er skrevet inn."
        case .scrolled: "Innholdet er rullet."
        case .tabChanged: "Fanen er byttet."
        case .windowClosed: "Vinduet er lukket."
        case .zoomChanged: "Størrelsen er endret."
        case .selected(true): "\(item) er valgt."
        case .selected(false): "\(item) er ikke lenger valgt."
        case .appeared(let query): "\(name(SafeText.label(query.label), else: "Et nytt element")) er åpnet."
        case .disappeared(let query): "\(name(SafeText.label(query.label), else: "Elementet")) er borte."
        case .navigationChanged: "Siden er byttet."
        case .documentChanged: "Innholdet er endret."
        case .activationObserved: target.isEmpty ? "Appen reagerte." : "Appen reagerte på \(quoted(target))."
        }
    }

    // MARK: Results

    package static let stopped = "Stoppet"
    package static let stoppedDetail = "Ingen nye steg blir utført."
    package static let finishedBeforeStop = "Stoppet, men siste steg ble ferdig først"
    package static let uncertain = "Jeg fikk ikke bekreftet resultatet"
    package static let uncertainDetail = "Steget kan ha blitt utført. Sjekk før du prøver igjen."
    /// The input reached the app, but no change was seen afterwards. Nothing is sent again.
    package static func unconfirmed(_ action: Action, target: String) -> String {
        switch action {
        case .press where !target.isEmpty: "Trykket \(quoted(target)), men fikk ikke bekreftet det"
        case .menu(let path) where !(path.last ?? "").isEmpty:
            "Valgte \(quoted(SafeText.label(path.last ?? ""))), men fikk ikke bekreftet det"
        default: "Steget ble sendt, men jeg fikk ikke bekreftet det"
        }
    }
    package static let unconfirmedDetail = "Appen tok imot det, men jeg så ingen endring etterpå. "
        + "Jeg gjør det ikke på nytt. Sjekk i appen før du prøver igjen."
    package static let recipeUncertain = "Oppskriften ble ikke bekreftet helt"
    package static func recipeUncertainDetail(confirmed: Int) -> String {
        let count = confirmed == 1 ? "Ett steg ble bekreftet." : "\(confirmed) steg ble bekreftet."
        return count + " Jeg gjentar ingen steg. Sjekk resultatet i appen før du kjører oppskriften igjen."
    }
    package static let blocked = "Dette må du gjøre selv"
    package static let blockedDetail = "Jeg kan ikke utføre denne handlingen i dette vinduet."
    package static let declined = "Avvist"
    package static let declinedDetail = "Dette steget ble ikke gjort."
    package static let expired = "Tiden gikk ut"
    package static let missingBasis = "Jeg kan ikke vise et kort for dette"
    package static let missingBasisDetail = "Steget må godkjennes, men jeg vet for lite om hva som skjer til å forklare det. "
        + "Ingenting er gjort. Gjør steget selv i appen."
    /// The activity log is written before and after every step. Without it nothing more is done.
    package static let storageFailed = "Jeg fikk ikke lest eller lagret aktivitetsloggen"
    package static let storageFailedDetail = "Uten loggen gjør jeg ingen nye steg. Sjekk at Mac-en har ledig plass. "
        + "Hjelper ikke det, kan du slette aktivitetsloggen. Oppskriftene dine blir værende."
    package static let clearActivityLog = "Slett aktivitetsloggen …"
    package static let recipesStorageFailed = "Jeg fikk ikke lest eller lagret oppskriftene. Sjekk at Mac-en har ledig plass."
    package static let targetHidden = "Jeg fikk ikke vist målet på skjermen"
    package static let targetHiddenDetail = "Derfor ble ingenting gjort. Gjør målet synlig og prøv igjen."
    package static let shortTap = "Hold tasten inne mens du snakker"
    package static let ownWindow = "Bytt til appen du vil styre"
    package static let ownWindowDetail = "Kommandoen gjelder et vindu, og \(Brand.name) ligger foran nå."
    package static let noSpeech = "Jeg hørte ingen kommando"
    package static let noSpeechDetail = "Hold tasten inne, snakk og slipp. Du kan også skrive."
    package static let speechTooLong = "Opptaket ble for langt"
    package static let speechTooLongDetail = "Hold tasten i høyst 15 sekunder. Del lange oppgaver i flere kommandoer."
    package static let noMicrophone = "Jeg fant ingen mikrofon jeg kan bruke"
    package static let noMicrophoneDetail = "Koble til eller velg en mikrofon i Systeminnstillinger › Lyd. Du kan skrive kommandoen i mellomtiden."
    package static let helpOpened = "Hjelpen er åpnet"
    package static let commandsTitle = "Dette kan du si"
    package static let commandsBody = "Si eller skriv én kommando om gangen. Navnet på en knapp må stå slik det står i vinduet."
    /// The «Dette kan du si» part of README.nb.md is made from this list by `readmeCommands`. A check fails when they differ.
    package static let commandGroups: [(title: String, examples: [String])] = [
        ("Vinduet foran", ["rull ned", "rull opp", "trykk Lagre", "trykk den andre Lagre", "velg fanen Generelt",
                           "kryss av for Husk meg", "skriv hei i Søk", "neste fane", "lukk vinduet"]),
        ("Apper og menyer", ["åpne Kalkulator", "åpne YouTube", "bytt til Safari", "velg Ny i Fil-menyen"]),
        ("Kalender og påminnelser", ["minn meg på tannlegen i morgen klokka ni", "hva har jeg i kalenderen i dag"]),
        ("Filer i hjemmemappen", ["finn PDF-ene på skrivebordet", "flytt PDF-ene til mappen Arkiv"]),
        ("Mac-en", ["sett volumet til 30 prosent", "skru opp lyden", "demp lyden", "slå på mørk modus", "ta et skjermbilde",
                    "åpne innstillinger for lyd"]),
        ("Regning", ["hva er 15 prosent av 2400", "summer 120, 80 og 45"]),
        ("Oppskrifter", ["kjør oppskrift Ukesrapport"]),
        ("Stopp", ["stopp", "Esc"])
    ]
    package static let notYetTitle = "Virker ikke ennå"
    package static let notYet = "Kopier, lim inn, ny fane, minimer, dra og slipp, høyreklikk og lagre. Gjør dette selv i appen. Lysstyrken på den innebygde skjermen kan ikke styres, "
        + "fordi macOS ikke har noen offentlig måte å gjøre det på. Bruk lysstyrketastene. "
        + "\(Brand.name) sier fra når en kommando ikke støttes."
    /// The «Dette kan du si» part of README.nb.md, between the markers `readmeStart` and `readmeEnd`.
    /// Print it with `swift run FreeglideChecks --command-list`.
    package static var readmeCommands: String {
        var lines = ["Listen er den samme som under Hjelp i appen. " + commandsBody, "", "| Område | Eksempler |", "|---|---|"]
        for group in commandGroups {
            lines.append("| \(group.title) | " + group.examples.map { "«\($0)»" }.joined(separator: ", ") + " |")
        }
        lines += ["", "**\(notYetTitle):** " + notYet]
        return lines.joined(separator: "\n")
    }
    package static let readmeStart = "<!-- command list: generated by AppStrings.readmeCommands -->"
    package static let readmeEnd = "<!-- /command list -->"

    /// Whole utterances only, so «trykk Hjelp» still presses a button called Hjelp.
    package static let helpRequests: Set<String> = [
        "hjelp", "hjelp meg", "hva kan du", "hva kan du gjøre", "hva kan jeg si", "hva kan jeg gjøre",
        "kva kan du", "kva kan du gjere", "kva kan eg seie", "vis hjelp", "åpne hjelp", "opne hjelp", "help"
    ]

    package static func isHelpRequest(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter }).joined(separator: " ")
        return helpRequests.contains(words)
    }

    package static let microphoneMissing = "Mikrofonen er ikke tilgjengelig"
    package static let microphoneMissingDetail = "Gi tilgang til mikrofonen, eller skriv kommandoen."

    package static func done(steps: Int) -> String { steps == 1 ? "1 steg bekreftet" : "\(steps) steg bekreftet" }

    package static func problem(_ error: FreeglideError) -> (title: String, detail: String) {
        switch error {
        case .unavailable: ("Appen svarer ikke", "Prøv igjen når vinduet er klart.")
        case .notImplemented: ("Dette støttes ikke ennå", "Prøv en enklere kommando.")
        case .permissionDenied:
            ("\(Brand.name) mangler en tilgang", "Tilgjengelighet må være slått på for å lese og styre vinduet.")
        case .cancelled: (stopped, stoppedDetail)
        case .busy: ("Forrige oppdrag avsluttes fortsatt", "Vent litt og prøv igjen.")
        case .timeout: ("Det tok for lang tid", "Oppdraget ble stoppet. Prøv igjen når appen svarer.")
        case .invalidCommand: ("Jeg forsto ikke kommandoen", "Si eller skriv hele kommandoen på nytt. Si «hjelp» for å se hva du kan si.")
        case .ambiguous: ("Jeg er ikke sikker på hva du mener",
                          "Flere ting kan passe. Si det mer presist, med hele navnet slik det står i vinduet, "
                          + "eller med rekkefølgen, for eksempel «trykk den andre Lagre».")
        case .noMatch: ("Jeg fant ikke det du ba om", "Sjekk at det er synlig i vinduet, og bruk navnet som står der.")
        case .staleTarget: ("Vinduet endret seg", "Ingenting mer ble gjort. Gi kommandoen på nytt.")
        case .protectedField: (blocked, "Jeg leser og skriver aldri i passordfelt.")
        case .disabled: ("Målet kan ikke brukes nå", "Knappen eller feltet er slått av i appen.")
        case .restricted: (blocked, blockedDetail)
        case .approvalDenied: (declined, declinedDetail)
        case .unsupported: ("Dette kan jeg ikke gjøre her",
                            "\(Brand.name) kan ikke dette ennå, eller appen tillater det ikke. Gjør steget selv, eller si «hjelp» for å se hva du kan si.")
        case .invalidPlan: ("Jeg fant ikke et trygt neste steg", "Del oppgaven i mindre steg.")
        case .noModel: ("Dette krever en modell som ikke er klar", "Prøv en enkel kommando, for eksempel «rull ned».")
        case .invalidChecksum: ("Modellfilen er skadet", "Last den ned på nytt.")
        case .downloadFailed: ("Nedlastingen stoppet", "Sjekk nettet og prøv igjen. Du kan skrive kommandoer i mellomtiden.")
        case .noSpeech: (noSpeech, noSpeechDetail)
        case .limitExceeded: ("Oppgaven ble for stor", "Del den i mindre steg.")
        case .verificationFailed: ("Resultatet ble ikke som ventet", "Sjekk vinduet før du prøver igjen.")
        case .storageFailed: (storageFailed, storageFailedDetail)
        case .unknownCommand: ("Den kommandoen har jeg ikke",
                               "\(Brand.name) kan ikke dette ennå. Gjør det selv i appen, eller si «hjelp» for å se hva du kan si.")
        case .timePassed: ("Det tidspunktet har passert",
                           "Ingenting er lagret. Si et senere tidspunkt, for eksempel «i morgen klokka ni».")
        case .cardUnavailable: (missingBasis, missingBasisDetail)
        }
    }

    // MARK: Risk and approval

    package static func riskName(_ risk: RiskLevel) -> String {
        switch risk {
        case .green: "Grønt nivå"
        case .yellow: "Gult nivå"
        case .red: "Rødt nivå"
        case .black: "Svart nivå"
        }
    }

    package static func riskMeaning(_ risk: RiskLevel) -> String {
        switch risk {
        case .green: "Trygt"
        case .yellow: "Endrer noe"
        case .red: "Vanskelig å angre"
        case .black: "Sperret"
        }
    }

    static let whichTarget = "Hvilken mener du?"
    static func choices(_ options: [Candidate]) -> String {
        let rows = options.enumerated().map { index, option in
            "\(index + 1). \(role(option.role)) \(quoted(SafeText.label(option.label)))"
        }
        return rows.joined(separator: "\n") + "\nSi eller skriv «nummer 2» for å velge det andre treffet. Tell ovenfra og fra venstre."
    }
    /// Near matches with different names. A number would be a guess, so the user says the whole name.
    static func alternatives(_ options: [Candidate]) -> String {
        let rows = options.map { "· \(role($0.role)) \(quoted(SafeText.label($0.label)))" }
        return "Flere passer:\n" + rows.joined(separator: "\n")
            + "\nSi kommandoen på nytt med hele navnet, slik det står i vinduet."
    }

    static let to = "Til"
    static let copy = "Kopi"
    static let subject = "Emne"
    static let amount = "Beløp"
    static let trashedFile = "Du kan hente filen tilbake før papirkurven tømmes."
    static let deletedNote = "Du kan hente notatet tilbake fra Nylig slettet."
    static let irreversible = "Regn med at du ikke kan angre."

    static func question(_ operation: Consequence.Operation) -> String {
        switch operation {
        case .sendMail: "Sende e-posten?"
        case .trashFile(let name): "Flytte filen \(quoted(SafeText.content(name))) til papirkurven?"
        case .deleteNote(let name): "Slette notatet \(quoted(SafeText.content(name)))?"
        case .payment: "Bekrefte betalingen?"
        }
    }

    static func question(_ action: Action, target: String, app: String) -> String {
        switch action {
        case .shortcut(.closeWindow): "Lukke vinduet i \(app)?"
        case .shortcut(.quit): "Avslutte \(app)?"
        case .shortcut(.undo): "Angre siste endring i \(app)?"
        case .shortcut(let key): "Vil du bruke snarveien «\(shortcut(key))»?"
        case .press: "Trykke på \(quoted(target))?"
        case .focus: "Gå til \(quoted(target))?"
        case .write: target.isEmpty ? "Sette inn teksten?" : "Skrive i \(quoted(target))?"
        case .menu(let path): "Velge \(quoted(path.map(SafeText.label).joined(separator: " › ")))?"
        case .openApp: "Åpne \(app)?"
        case .scroll: "Rulle i \(app)?"
        }
    }

    package static let approvalTitle = "Godkjenning"
    package static let approve = "Ja, gjør dette"
    package static let decline = "Nei"
    package static let approveHint = "Klikk med musen eller styreflaten, eller hold mellomrom i ett sekund "
        + "når knappen har fokus. Et trykk fra VoiceOver, Stemmestyring eller et annet program godkjenner ikke."
    package static let app = "App"
    package static let target = "Mål"
    package static let consequence = "Hva skjer"
    package static let content = "Tekst"
    package static let onScreen = "I vinduet"
    package static let clickToApprove = "Klikk for å svare. Esc avviser."
    package static let holdToApproveShort = "Klikk, eller hold mellomrom for ja. Esc avviser."
    package static let holdToApprove = "Hold mellomrom i ett sekund for å svare ja, eller trykk Esc for å avvise."

    package static func frontWindow(of app: String) -> String { "Vinduet foran i \(app)" }

    package static func expires(in seconds: Int) -> String {
        seconds == 1 ? "Avvises om ett sekund" : "Avvises om \(seconds) sekunder"
    }

    package static func approvalAnnouncement(_ title: String, risk: RiskLevel) -> String {
        "\(title) \(riskName(risk)). \(riskMeaning(risk))."
    }

    package static func consequence(_ step: PlanStep, risk: RiskLevel) -> String {
        switch (step.action, step.expected) {
        case (.shortcut(.quit), _): return "Appen avsluttes. Det som ikke er lagret, kan gå tapt."
        case (.write, _): return "Teksten under settes inn i feltet. Den sendes ikke."
        case (.shortcut(.enter), _), (.shortcut(.commandEnter), _):
            return "Tastetrykket kan sende eller bekrefte det som står i vinduet."
        case (_, .windowClosed): return "Vinduet lukkes. Det som ikke er lagret, kan gå tapt."
        case (_, .disappeared(let query)):
            return "\(quoted(SafeText.label(query.label))) fjernes. Du får det kanskje ikke tilbake."
        default:
            return risk == .red
                ? "Handlingen kan påvirke andre eller være umulig å angre."
                : "Handlingen kan endre noe i appen."
        }
    }

    // MARK: Models

    public static func explanation(_ status: ModelStatus) -> String {
        switch status {
        case .available: "Planlegging er tilgjengelig."
        case .disabled: "Apple Intelligence er slått av. Enkle kommandoer og søk etter knapper virker fortsatt."
        case .notReady: "Språkmodellen er ikke klar. Prøv en enkel kommando."
        case .unsupported: "Planlegging er ikke tilgjengelig her. Prøv en enkel kommando."
        }
    }

    package static func explanation(_ status: SpeechStatus) -> String {
        switch status {
        case .backendMissing: "Denne utgaven er bygget uten tale. Du kan skrive alle kommandoer."
        case .modelMissing: "Talemodellen er ikke lastet ned. Du kan skrive kommandoer i mellomtiden."
        case .ready: "Talemodellen er klar på denne Mac-en."
        case .downloading: "Talemodellen lastes ned."
        }
    }

    package static func modelName(_ model: SpeechModel) -> String {
        switch model {
        case .small: "Liten"
        case .large: "Stor"
        }
    }

    package static func modelDetail(_ model: SpeechModel) -> String {
        switch model {
        case .small: "Standardvalg. Krever mindre minne."
        case .large: "Krever mer minne og plass."
        }
    }

    package static let checking = "Sjekker …"
    package static let speechChecking = "Talemodellen sjekkes. Prøv igjen om et øyeblikk, eller skriv kommandoen."
    package static let think = "Planlegging"
    package static let thinkSource = "Apples språkmodell på Mac-en"
    package static let speechModel = "Talemodell"
    package static let speechSource = "NB-Whisper fra Nasjonalbiblioteket"
    package static let download = "Last ned"
    package static let cancelDownload = "Avbryt nedlasting"
    package static let downloadNote = "Modellen hentes fra Hugging Face. Lyd og tekst behandles på Mac-en."

    package static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "nb_NO")))
    }

    package static func progress(_ received: Int64, of total: Int64) -> String { "\(size(received)) av \(size(total))" }
    package static func downloadButton(_ bytes: Int64) -> String { "\(download) \(size(bytes))" }

    // MARK: Permissions

    package static func permission(_ value: Permission) -> String {
        switch value {
        case .accessibility: "Tilgjengelighet"
        case .microphone: "Mikrofon"
        case .inputMonitoring: "Tastaturovervåking"
        }
    }

    package static func reason(_ value: Permission) -> String {
        switch value {
        case .accessibility:
            "Lar \(Brand.name) finne knapper og felt, utføre det du ber om og kontrollere resultatet. Uten den virker ingen kommandoer."
        case .microphone:
            "Brukes bare mens du holder taletasten. Lyden tolkes på Mac-en og lagres ikke."
        case .inputMonitoring:
            "Lar deg bruke taletasten i alle apper. Oppdraget stopper når du trykker Esc eller tar over selv. Tastetrykk lagres ikke."
        }
    }

    package static func permissionState(_ state: PermissionState?) -> String {
        switch state {
        case .granted: "Gitt"
        case .denied: "Ikke gitt"
        case .undecided: "Ikke valgt ennå"
        case nil: checking
        }
    }

    package static let grant = "Gi tilgang …"
    package static let openSystemSettings = "Åpne Systeminnstillinger"
    package static let deniedHint = "Slå på \(Brand.name) i Systeminnstillinger under Personvern og sikkerhet."
    /// Screen recording is only for «ta et skjermbilde», asked from its own button in Settings.
    package static let screenRecordingUse = "\(Brand.name) leser vinduene gjennom Tilgjengelighet, ikke skjermopptak. "
        + "Skjermopptak trengs bare for «ta et skjermbilde», og du gir det under Innstillinger › Tilganger."

    // MARK: Access for skills

    package static let skillAccessTitle = "Til enkeltkommandoer"
    package static let skillAccessBody = "Disse trengs bare for noen kommandoer. \(Brand.name) spør aldri midt i en kommando, "
        + "fordi et klikk i en systemdialog ville stoppe den. Gi tilgang her først, og si kommandoen igjen."

    package static func permission(_ value: SkillPermission) -> String {
        switch value {
        case .calendar: "Kalender"
        case .reminders: "Påminnelser"
        case .automation: "Automatisering av System Events"
        case .screenRecording: "Skjermopptak"
        }
    }

    package static func reason(_ value: SkillPermission) -> String {
        switch value {
        case .calendar:
            "For «hva har jeg i kalenderen i dag» og nye avtaler. \(Brand.name) sender ingenting selv, men ligger kalenderen i iCloud, Google eller Exchange, synkroniserer macOS den."
        case .reminders:
            "For «minn meg på …». Ligger påminnelsene i iCloud, synkroniserer macOS dem."
        case .automation:
            "For mørk og lys modus. \(Brand.name) ber bare System Events om å bytte utseende."
        case .screenRecording:
            "For «ta et skjermbilde». Bildet lagres på skrivebordet og sendes ingen steder."
        }
    }

    package static func skillAccessState(_ state: SkillAccessState?) -> String {
        switch state {
        case .granted: "Gitt"
        case .denied: "Ikke gitt"
        case .notDetermined: "Ikke valgt ennå"
        case .unavailable: "Ikke mulig i dette bygget"
        case nil: checking
        }
    }

    /// macOS cannot tell «not asked» from «said no» for screen recording, and shows its prompt only once.
    package static let screenRecordingHint = "Kom det ingen dialog, slår du på \(Brand.name) under Skjermopptak i Systeminnstillinger."

    // MARK: Onboarding

    package static let next = "Fortsett"
    package static let back = "Tilbake"
    package static let begin = "Sett i gang"
    package static let finish = "Ferdig"
    package static let skipSpeech = "Skriv i stedet"
    package static let welcomeHeading = "Styr Mac-en på norsk"
    package static let welcomeBody = "Skriv eller si hva du vil gjøre. \(Brand.name) finner riktig knapp i appen du bruker."
    package static let localTitle = "Alt skjer på Mac-en"
    package static let localBody = "Ingen konto og ingen sporing. Talemodellen hentes bare hvis du velger tale. "
        + "Nettsøk går til DuckDuckGo og været til yr.no, i nettleseren og først etter at du har sagt ja på et kort."
    package static let previewTitle = "Du ser målet først"
    package static let previewBody = "Det blir rammet inn før noe skjer. Større endringer må du godkjenne."
    package static let stopTitle = "Esc stopper"
    package static let stopBody = "Du kan avbryte når som helst. Et klikk i en annen app eller et tastetrykk stopper oppdraget."
    package static let modeHeading = "Hvordan vil du gi kommandoer?"
    package static let modeBody = "Du kan bytte når som helst. Du kan alltid skrive, også når du velger tale."
    package static let permissionHeading = "Tilganger"
    package static let permissionBody = "macOS spør deg om hver tilgang. Gi dem én om gangen, bare når du er klar."
    package static let modelHeading = "Last ned talemodellen"
    package static let modelBody = "Modellen er trent på norsk og kjører på Mac-en. Du kan skrive kommandoer mens den lastes ned."
    package static let readyHeading = "Da er du klar"
    package static let almostReadyHeading = "Nesten klar"
    package static let readyBody = "Prøv en av disse i et vindu du har åpent."
    package static let readyMissing = "Tilgjengelighet er ikke gitt ennå. Kommandoer virker først når den er slått på."
    package static let examples = ["rull ned", "neste fane", "åpne Kalkulator"]

    package static func pageCount(_ page: Int, of total: Int) -> String { "Steg \(page) av \(total)" }

    package static func modeTitle(_ mode: InputMode) -> String {
        switch mode {
        case .text: "Skriv"
        case .voice: "Snakk eller skriv"
        }
    }

    package static func modeDetail(_ mode: InputMode) -> String {
        switch mode {
        case .text: "Ingen mikrofon og ingen nedlasting."
        case .voice: "Hold taletasten alene i et kvart sekund før du snakker. En annen tast avbryter."
        }
    }

    // MARK: Settings

    package static func section(_ section: SettingsSection) -> String {
        switch section {
        case .general: "Generelt"
        case .permissions: "Tilganger"
        case .models: "Modeller"
        case .recipes: "Oppskrifter"
        case .activity: "Aktivitet"
        case .help: "Hjelp"
        }
    }

    package static let commands = "Kommandoer"
    package static let inputMode = "Gi kommandoer"
    package static let keys = "Taster"
    package static let writeKey = "Skriv en kommando"
    package static let writeShortcut = "Snarvei for å skrive"
    package static let writeShortcutKeys = "⌃⇧ Mellomrom"
    package static let writeShortcutTaken = "Snarveien er i bruk av noe annet. Bruk menylinjen i stedet."
    package static let talkKey = "Hold for å snakke"
    /// Matches the key read by `GlobalHotkey`.
    package static func talkKeyName(_ key: TalkKey) -> String {
        switch key {
        case .rightOption: "Høyre Tilvalg ⌥"
        case .rightCommand: "Høyre Kommando ⌘"
        case .function: "Fn/Globe"
        }
    }
    package static let stopKey = "Stopp"
    package static let escapeKey = "Esc"
    package static let talkKeyOff = "Velg tale og gi tilgang til tastaturovervåking for å bruke taletasten."
    package static let monitoringOff = "Jeg får ikke registrert taletasten. Bruk menylinjen eller snarveien for å skrive."
    package static let retryKeyboard = "Prøv igjen"

    /// The tap failed even though access is given. macOS often applies a new grant only to a new process.
    package static func monitoringProblem(_ error: FreeglideError?) -> String {
        switch error {
        case nil: monitoringOff
        case .permissionDenied?:
            "Taletasten virker ikke ennå. macOS gir ofte tastaturovervåking først når appen startes på nytt. "
                + "Trykk Prøv igjen, eller avslutt \(Brand.name) og åpne den igjen."
        default:
            "Taletasten kunne ikke startes. Trykk Prøv igjen. Hjelper ikke det, avslutt \(Brand.name) og åpne den igjen. "
                + "Du kan skrive kommandoer i mellomtiden."
        }
    }

    // MARK: Recipes

    package static let recipesIntro = "En oppskrift er en fast rekke steg i én app. Start den med «kjør oppskrift» og navnet."
    package static let recipesEmpty = "Ingen oppskrifter ennå"
    package static let recipesEmptyBody = "Lag en når du gjør de samme stegene ofte."
    package static let newRecipe = "Ny oppskrift"
    package static let editRecipe = "Rediger oppskrift"
    package static let edit = "Rediger"
    package static let delete = "Slett"
    package static let save = "Lagre"
    package static let cancel = "Avbryt"
    package static let recipeName = "Navn"
    package static let recipeNamePrompt = "For eksempel ukesrapport"
    package static let recipeApp = "App"
    package static let chooseApp = "Velg en åpen app"
    package static let steps = "Steg"
    package static let addStep = "Legg til steg"
    package static let removeStep = "Fjern steget"
    package static let recipeSafety = "Hvert steg kontrolleres på nytt når oppskriften kjører. Godkjenninger lagres aldri."
    package static let recipeNoText = "Oppskrifter kan ikke skrive tekst, åpne apper eller lagre passord."

    package static func recipeSummary(app: String, steps: Int) -> String { "\(app) · \(steps) steg" }
    package static func recipeStart(_ name: String) -> String { "kjør oppskrift \(name)" }
    package static let deleteRecipe = "Slette oppskriften?"

    package static func draftKind(_ kind: StepDraft.Kind) -> String {
        switch kind {
        case .press: "Trykk på en knapp"
        case .focus: "Gå til felt"
        case .menu: "Velg fra menyen"
        case .shortcut: "Snarvei"
        case .scroll: "Rull"
        }
    }

    package static func draftPrompt(_ kind: StepDraft.Kind) -> String {
        switch kind {
        case .press: "Navnet på knappen"
        case .focus: "Navnet på feltet"
        case .menu: "Arkiv › Lagre"
        case .shortcut, .scroll: ""
        }
    }

    package static func direction(_ direction: Direction) -> String {
        switch direction {
        case .up: "Opp"
        case .down: "Ned"
        case .left: "Venstre"
        case .right: "Høyre"
        }
    }

    package static func draftProblem(_ problem: RecipeDraft.Problem) -> String {
        switch problem {
        case .name: "Gi oppskriften et navn på høyst 80 tegn."
        case .duplicateName: "Du har allerede en oppskrift med dette navnet."
        case .app: "Velg hvilken app oppskriften gjelder."
        case .stepCount: "En oppskrift må ha mellom 1 og 8 steg."
        case .step(let number): "Fyll ut steg \(number)."
        }
    }

    // MARK: Activity

    package static let activityIntro = "Bare tidspunkt, type handling og resultat lagres. Aldri hva du sa, skrev eller så på skjermen."
    package static let activityEmpty = "Ingen aktivitet"
    package static let activityEmptyBody = "Oppdragene dine vises her. De slettes automatisk etter sju dager."
    package static let clearActivity = "Slett all aktivitet"
    package static let clearQuestion = "Slette all aktivitet? Oppskriftene dine blir værende."
    package static let reload = "Last inn på nytt"
    package static let earlier = "Tidligere"

    package static func outcome(_ outcome: ActivityRun.Outcome) -> String {
        switch outcome {
        case .confirmed: "Bekreftet"
        case .stopped: "Stoppet"
        case .declined: "Avvist"
        case .blocked: "Sperret"
        case .uncertain: "Usikkert"
        case .notDone: "Ikke utført"
        case .unfinished: "Ikke fullført"
        }
    }

    package static func route(_ route: Route) -> String {
        switch route {
        case .reflex: "Enkel kommando"
        case .look: "Søk i vinduet"
        case .think: "Planlagt oppgave"
        case .recipe: "Oppskrift"
        }
    }

    package static func action(_ kind: ActionKind) -> String {
        switch kind {
        case .scroll: "rulling"
        case .shortcut: "snarvei"
        case .openApp: "appstart"
        case .menu: "menyvalg"
        case .press: "knappetrykk"
        case .focus: "bytte av felt"
        case .write: "skriving"
        case .skill: "lokal ferdighet"
        }
    }

    package static func duration(_ seconds: Double) -> String {
        Duration.milliseconds(Int64((seconds * 1000).rounded())).formatted(
            .units(allowed: [.minutes, .seconds], width: .abbreviated,
                   fractionalPart: .show(length: seconds < 60 ? 1 : 0)).locale(Locale(identifier: "nb_NO")))
    }

    package static func clock(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(identifier: "nb_NO")))
    }

    // MARK: Help

    package static let undoTitle = "Angre noe som er gjort"
    package static let undoBody = "\(Brand.name) trykker aldri ⌘Z uten at du ber om det, for det kan angre noe annet enn du tror. "
        + "Du kan angre selv i appen."
    package static let undoSteps = [
        "Gå til appen der endringen skjedde.",
        "Åpne Rediger-menyen. Der står det hva som blir angret.",
        "Velg Angre, eller trykk ⌘Z. Sjekk resultatet før du gjør det igjen."
    ]
    package static let undoLimit = "Meldinger som er sendt og betalinger som er gjort, kan ikke angres herfra."
    package static let levelsTitle = "Når jeg spør deg"
    package static let approvalHelpTitle = "Dette kan du godkjenne, og slik gjør du det"
    /// Shown in Help and in README.nb.md under Godkjenning. Keep them in step.
    package static let approvalHelp = [
        "Gult kort: å åpne en app jeg ikke kjenner eller hele Systeminnstillinger (ett panel, som lyd, åpnes uten kort), "
            + "OK eller Bekreft når teksten i dialogen kan vises, Enter i et felt med synlig navn, "
            + "en knapp med tekst på et språk jeg ikke kjenner, "
            + "påminnelser og avtaler, flytting og kopiering av filer, utkast i Mail, mørk modus og nettsøk.",
        "Rødt kort: sending i Mail, sletting av et notat og filer i papirkurven. Kortet vises bare når jeg kan lese "
            + "mottaker, tekst eller filnavn. Ellers stopper jeg uten kort, og du gjør steget selv.",
        "Aldri: passord, BankID, betaling i banken og systemtilganger. Det gjør du alltid selv.",
        "Slik svarer du: klikk «\(approve)» med mus eller styreflate, eller hold mellomrom i ett sekund når knappen "
            + "har fokus. Esc eller «\(decline)» avviser. Tale, Retur, VoiceOver-trykk og klikk fra andre programmer "
            + "godkjenner aldri.",
        "Et ja gjelder bare dette ene steget i dette vinduet. Endrer vinduet seg før steget sendes, gjør jeg ingenting."
    ]
    package static let stopHelpTitle = "Stoppe et oppdrag"
    package static let stopHelpBody = "Trykk Esc, klikk Stopp eller si «stopp» mens du holder taletasten. "
        + "Et steg som allerede er på vei til appen, kan ikke trekkes tilbake."

    package static func levelHelp(_ risk: RiskLevel) -> String {
        switch risk {
        case .green: "Rulle, åpne en app eller gå til et felt. Skjer etter at målet er vist."
        case .yellow: "Lukke et vindu eller endre en innstilling. Du må godkjenne med et klikk."
        case .red: "Sending og sletting krever et klikk for hvert steg. Mangler opplysninger, stopper jeg."
        case .black: "Passord, BankID, betaling i banken og systemtilganger. Det gjør du alltid selv."
        }
    }
}
