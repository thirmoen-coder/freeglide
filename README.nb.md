# Freeglide

**Styr Mac-en med norsk tale. Lokalt, gratis og åpen kildekode.**

[Read this in English](README.md)

[![Lisens: Apache-2.0](https://img.shields.io/badge/lisens-Apache--2.0-blue.svg)](LICENSE)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black.svg)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1%2B-black.svg)

Si «rull ned», «trykk Lagre» eller «åpne Kalkulator». Du kan også skrive kommandoen. Freeglide viser målet før handlingen og sjekker resultatet i appen.

- Hold høyre Tilvalg alene i et kvart sekund for å snakke. En annen tast underveis avbryter opptaket. Du kan velge høyre Kommando eller Fn/Globe under Generelt.
- Flere eksakte treff med ulik plassering kan gi et nummerert spørsmål. Svar for eksempel «nummer 2» i samme vindu innen 15 sekunder.
- Si «hjelp» for å se hva du kan si.

Freeglide er et uavhengig prosjekt uten tilknytning til OpenAI.

## Personvern

- Tale tolkes på Mac-en med NB-Whisper. Planlegging bruker Apples språkmodell på Mac-en. Ingen konto, API-nøkler eller telemetri.
- Freeglide bruker nett bare når du ber om det:
  - Når du laster ned en talemodell. Filen kontrolleres mot en fast versjon og kontrollsum.
  - Når du ber om et nettsted, for eksempel «åpne YouTube». Kjente nettsteder åpnes med en gang i nettleseren din. Andre adresser, for eksempel «åpne snl.no», viser først et gult kort.
  - Ved nettsøk, når du sier det tydelig, for eksempel «søk på nettet etter …» eller «finn været i Bergen». Søkeordene sendes da til DuckDuckGo, og stedsnavnet til yr.no, i nettleseren din. Du får se et gult kort med det som sendes, og ingenting sendes før du har sagt ja. Et vanlig «søk etter …» bruker søkefeltet i appen foran.
- Avtaler og påminnelser lagres i standardkalenderen din på Mac-en. Freeglide sender ingenting selv, men ligger kalenderen i iCloud, Google eller Exchange, synkroniserer macOS den dit.
- Appene du styrer, kan selv bruke nett, for eksempel når du sender en e-post du har godkjent.
- Loggen ligger lokalt og inneholder bare koder og tider, aldri tale, kommandoer, etiketter eller innhold.
- Tekst skrives i biter på opptil 16 tegn. Før hver bit sjekker Freeglide at det samme feltet fortsatt har fokus, og etter hver bit at teksten kom dit. Flytter fokus seg, stopper skrivingen før neste bit. Det finnes likevel et kort øyeblikk mellom siste sjekk og levering. Flytter et varsel eller en annen app fokuset akkurat da, kan én bit, altså opptil 16 tegn, havne i feil felt. Linjeskift sendes aldri, så biten blir ikke sendt videre. Bytt ikke felt mens Freeglide skriver.

## Status

**Tidlig utviklingsbygg.** Det finnes ennå ingen notarisert utgivelse, så du må bygge appen selv. De automatiske sjekkene kjører mot simulerte vinduer og simulert inndata. Lesing av ekte vinduer er prøvd i blant annet Finder, Safari, Mail, Notater og Outlook, men en full prøve med mikrofon, tastatur og ekte apper gjenstår. Regn med feil, og ikke stol på appen til noe viktig.

## Krav

- Mac med Apple Silicon og macOS 26 eller nyere
- Apple Intelligence slått på for banen «Tenk». Enkle kommandoer virker uten.
- Ca. 200 MB ledig plass til standard talemodell (NB-Whisper Small Q5_0, 175 MB), eller ca. 1,1 GB for den større modellen
- For å bygge: Command Line Tools med Swift 6.2 eller nyere. Xcode trengs ikke.

## Hurtigstart

### Bygg med tale

Hent kildekoden med `git clone https://github.com/thirmoen-coder/freeglide.git`, og kjør fra den mappen. `Tools/Speech/prepare.sh` henter whisper.cpp v1.9.2 (53 MB) fra GitHub og kontrollerer størrelse og SHA-256. Ingen modellvekter følger med. Du velger og laster ned talemodellen i appen.

```sh
Tools/Speech/prepare.sh
FREEGLIDE_WITH_WHISPER=1 Tools/build.sh
open build/Freeglide.app
```

`Tools/build.sh` uten `FREEGLIDE_WITH_WHISPER=1` gir en app med bare skrevne kommandoer. Det bygget trenger ikke nett.

### Sjekker

```sh
export FREEGLIDE_SCRATCH_PATH=.build-local
swift build --scratch-path "$FREEGLIDE_SCRATCH_PATH" -Xswiftc -warnings-as-errors
Tools/test.sh
Tools/test.sh --module Integration
FREEGLIDE_INTEGRATION_PROBE=1 Tools/test.sh --module Integration
```

Den valgfrie prøven med `FREEGLIDE_INTEGRATION_PROBE=1` inkluderer tidsavbrudd for et kort og et notat med lokale FoundationModels hvis språkmodellen er tilgjengelig. Alle vinduer og inndata i prøven er simulerte.

### Installere et bygg uten notarisering

Et bygg du lager selv på din egen Mac, kan du åpne direkte. Det får ikke karantenemerket som filer fra nettet får.

Et bygg fra andre er ad hoc-signert og ikke notarisert av Apple. macOS stopper det første gang. Åpne bare et slikt bygg hvis du stoler på den som laget det:

1. Flytt appen til Programmer og prøv å åpne den. macOS sier at den ikke kan åpnes.
2. Åpne Systeminnstillinger › Personvern og sikkerhet. Rull ned til meldingen om Freeglide og velg **Åpne likevel**.
3. Bekreft med passordet ditt eller Touch ID.

Dette gjelder bare denne appen. Slå ikke av Gatekeeper. Et ad hoc-signert bygg har ingen fast utvikleridentitet, så macOS kan be deg gi Tilgjengelighet og Tastaturovervåking på nytt etter hvert nye bygg. Fjern da den gamle oppføringen i listen og legg til den nye appen.

En utgivelse med Developer ID, Hardened Runtime og notarisering lages med `FREEGLIDE_SIGN_IDENTITY` og `FREEGLIDE_NOTARY_PROFILE`. Se [utgivelsesveiledningen](docs/RELEASING.md).

### Testbenk og testvindu

Testbenken trenger verken tillatelser, nett eller modeller.

```sh
Tools/Bench/bench.sh                  # validerer de 36 oppgavene og spiller av syntetiske logger
Tools/Bench/bench.sh export-tasks     # oppgavene som JSON
Tools/Fixture/package.sh              # testvinduet som egen app i build/bench/
Tools/Distribution/make-dmg.sh "build/bench/Freeglide Test Window.app"   # lokal DMG med hdiutil verify
```

Avspilte og simulerte målinger merkes alltid som det, aldri som ende-til-ende. Se [docs/scenarios/](docs/scenarios/README.md) for scenarioene og hvordan ekte målinger skal kjøres senere.

## Dette kan du si

<!-- command list: generated by AppStrings.readmeCommands -->
Listen er den samme som under Hjelp i appen. Si eller skriv én kommando om gangen. Navnet på en knapp må stå slik det står i vinduet.

| Område | Eksempler |
|---|---|
| Vinduet foran | «rull ned», «rull opp», «trykk Lagre», «trykk den andre Lagre», «velg fanen Generelt», «kryss av for Husk meg», «skriv hei i Søk», «neste fane», «lukk vinduet» |
| Apper og menyer | «åpne Kalkulator», «åpne YouTube», «bytt til Safari», «velg Ny i Fil-menyen» |
| Kalender og påminnelser | «minn meg på tannlegen i morgen klokka ni», «hva har jeg i kalenderen i dag» |
| Filer i hjemmemappen | «finn PDF-ene på skrivebordet», «flytt PDF-ene til mappen Arkiv» |
| Mac-en | «sett volumet til 30 prosent», «skru opp lyden», «demp lyden», «slå på mørk modus», «ta et skjermbilde», «åpne innstillinger for lyd» |
| Regning | «hva er 15 prosent av 2400», «summer 120, 80 og 45» |
| Oppskrifter | «kjør oppskrift Ukesrapport» |
| Stopp | «stopp», «Esc» |

**Virker ikke ennå:** Kopier, lim inn, ny fane, minimer, dra og slipp, høyreklikk og lagre. Gjør dette selv i appen. Lysstyrken på den innebygde skjermen kan ikke styres, fordi macOS ikke har noen offentlig måte å gjøre det på. Bruk lysstyrketastene. Freeglide sier fra når en kommando ikke støttes.
<!-- /command list -->

**Tilganger for enkeltkommandoer:** Kalender, Påminnelser, mørk modus (Automatisering av System Events) og «ta et skjermbilde» (Skjermopptak) trenger egne tilganger. Freeglide spør aldri om dem midt i en kommando, fordi et klikk i en systemdialog ville stoppe den. Gi dem under Innstillinger › Tilganger, og si kommandoen igjen.

## Godkjenning

Handlinger som endrer noe, får et kort med mål og konsekvens. Du svarer ja med et klikk med mus eller styreflate. Uten mus kan du holde mellomrom i ett sekund. Kortet tar imot tastaturet først etter under ett sekund, så en tast du allerede var i ferd med å trykke, havner ikke der. Esc avviser. Tale, Retur, VoiceOver-trykk og klikk fra andre programmer godkjenner aldri. Se [SECURITY.md](SECURITY.md).

- **Gult kort:** å åpne en app Freeglide ikke kjenner eller hele Systeminnstillinger (ett panel, som lyd, åpnes uten kort), OK eller Bekreft når teksten i dialogen kan vises, Enter i et felt med synlig navn, en knapp med tekst på et språk Freeglide ikke kjenner, påminnelser og avtaler, flytting og kopiering av filer, utkast i Mail, mørk modus og nettsøk.
- **Rødt kort:** sending i Mail, sletting av et notat og filer i papirkurven. Kortet vises bare når mottaker, tekst eller filnavn kan leses. Ellers stopper Freeglide uten kort, og du gjør steget selv.
- **Aldri:** passord, BankID, betaling i banken og systemtilganger.
- Et ja gjelder bare dette ene steget i dette vinduet. Endrer vinduet seg før steget sendes, gjøres ingenting.

## Begrensninger

- Ingen klikk styrt av skjermbilde eller koordinater i v1. Har appen du styrer et tomt tilgjengelighetstre, ber Freeglide deg presisere eller gjøre det selv.
- Sending i Mail, sletting av et notat og flytting av en fil til papirkurven krever lesbare opplysninger og ett ja på et kort. Ufullstendige opplysninger eller endringer stopper forsøket. Sending i ekte Mail er ikke prøvd. Betaling er bare simulert i testene. BankID, Vipps, passordfelt og systemtilganger er sperret.
- Stemmestyring og Brytertilgang kan ikke godkjenne kort, fordi trykkene deres ikke kan skilles fra et annet program.
- Talegjenkjenningen er bare målt på syntetisk tale. Dialekttest gjenstår.
- Fareordene finnes på bokmål, nynorsk, svensk, dansk og engelsk, med noen kjerneord på tysk og fransk. En knapp med tekst på et annet språk får minst et gult kort når språket er tydelig, for eksempel polsk, tyrkisk, nederlandsk eller tekst med andre skrifttegn. Korte ord som bare bruker bokstaver vi også har, som «Eliminar» eller «Comprar», kan likevel gå uten kort når resten av vinduet er norsk.

## Bidra

Kildekoden og utviklerdokumentasjonen er på engelsk. Se [veiledningen for bidrag og feilrapporter](CONTRIBUTING.md). Vi trenger særlig hjelp med dialekter, norske fareord og oversettelser. [Meld sikkerhetsfeil privat](SECURITY.md).

Freeglide bruker whisper.cpp (MIT) og kan laste ned NB-Whisper (Apache-2.0). Se [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Lisens

[Apache-2.0](LICENSE).
