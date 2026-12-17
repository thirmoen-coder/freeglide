# Freeglide

**Control your Mac with spoken Norwegian. Local, free and open source.**

[Les dette på norsk](README.nb.md)

[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black.svg)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1%2B-black.svg)

Say «rull ned» (scroll down), «trykk Lagre» (press Save) or «åpne Kalkulator» (open Calculator). You can also type the command. Freeglide shows the target before it acts and checks the result in the app.

<img src="docs/screenshots/panel-04-showing-target-light.png" width="420" alt="The panel shows the command «trykk Lagre» and the step it is about to perform"> <img src="docs/screenshots/card-2-red-light.png" width="420" alt="A red approval card asks before the note «Leiekontrakt 2027» is deleted">

- Hold right Option alone for a quarter of a second to talk. Another key on the way cancels the recording. Right Command or Fn/Globe can be chosen in the settings.
- Several exact matches in different places can give a numbered question. Answer for example «nummer 2» in the same window within 15 seconds.
- Say «hjelp» to see what you can say.

The commands and the interface are in Norwegian. The source code and documentation are in English. Freeglide is an independent project with no connection to OpenAI.

## Status

**Early development build.** There is no notarized release yet, so you build it yourself. The automated checks run against simulated windows and input. Reading real windows has been tried in Finder, Safari, Mail, Notes, Outlook and others, but a full trial with microphone, keyboard and real apps remains. Expect bugs, and do not rely on it for anything important.

## Privacy

- Speech is transcribed on the Mac with NB-Whisper. Planning uses Apple's on-device language model. No account, API keys or telemetry.
- Freeglide uses the network only when you ask for it:
  - When you download a speech model. The file is checked against a fixed version and checksum.
  - When you ask for a web page, such as «åpne YouTube». Well-known sites open at once in your browser. Other addresses, such as «åpne snl.no», show a yellow card first.
  - For a web search, when you say so clearly, such as «søk på nettet etter …» or «finn været i Bergen». The search words go to DuckDuckGo and the place name to yr.no, in your browser. A yellow card shows what will be sent, and nothing is sent before you say yes.
- Events and reminders are saved in your default calendar. Freeglide sends nothing itself, but if the calendar lives in iCloud, Google or Exchange, macOS syncs it there.
- The apps you control may use the network themselves, for example when you send an email you approved.
- The log is local and holds only codes and times, never speech, commands, labels or content.
- While writing text, focus and window are checked before every chunk of up to 16 characters. If another app takes focus in the instant between the last check and delivery, one chunk can land in the wrong field. Newlines are never sent.

## Requirements

- A Mac with Apple Silicon and macOS 26 or later
- Apple Intelligence turned on for tasks with several steps. Simple commands work without it.
- About 200 MB of disk space for the default speech model (NB-Whisper Small Q5_0, 175 MB), or about 1.1 GB for the larger one
- To build: Command Line Tools with Swift 6.2 or later. Xcode is not needed.

## Quick start

```sh
git clone https://github.com/thirmoen-coder/freeglide.git
cd freeglide
Tools/Speech/prepare.sh
FREEGLIDE_WITH_WHISPER=1 Tools/build.sh
open build/Freeglide.app
```

`Tools/Speech/prepare.sh` downloads whisper.cpp v1.9.2 (53 MB) from GitHub and checks its size and SHA-256. No model weights are included. You choose and download the speech model in the app. `Tools/build.sh` without `FREEGLIDE_WITH_WHISPER=1` gives an app with typed commands only, and that build needs no network.

Freeglide lives in the menu bar. macOS asks for Accessibility, Microphone and, depending on your setup, Input Monitoring.

### Which speech model?

Start with **Small**. Measured with 68 synthetic commands on a MacBook Pro M5 with 16 GB:

| Model | Exactly right | Typical wait after release (p50) | Slow cases (p95) | Peak memory |
|---|---:|---:|---:|---:|
| Small Q5_0 | 58 of 68 | 0.24 s | 1.3 s | 0.6 GB |
| Large Q5_0 | 57 of 68 | 3.0 s | 4.4 s | 2.6 GB |

Times vary with other load on the Mac. Neither model has been tested systematically with human voices and dialects yet.

### Opening a build from someone else

A build you made yourself opens directly. A build from someone else is ad hoc signed and not notarized by Apple, so macOS stops it the first time. Open it only if you trust whoever made it:

1. Move the app to Applications and try to open it. macOS says that it cannot be opened.
2. Open System Settings › Privacy & Security. Scroll down to the message about Freeglide and choose **Open Anyway**.
3. Confirm with your password or Touch ID.

Do not turn Gatekeeper off. An ad hoc signed build has no fixed developer identity, so macOS may ask for Accessibility and Input Monitoring again after every new build. Remove the old entry from the list and add the new app. Releases with Developer ID and notarization are described in [docs/RELEASING.md](docs/RELEASING.md).

## What you can say

One command at a time. The name of a button must be said as it appears in the window.

| Area | Examples |
|---|---|
| The window in front | «rull ned» (scroll down), «rull opp» (scroll up), «trykk Lagre» (press Save), «trykk den andre Lagre» (press the second Save), «velg fanen Generelt» (choose the General tab), «kryss av for Husk meg» (tick Remember me), «skriv hei i Søk» (write hi in Search), «neste fane» (next tab), «lukk vinduet» (close the window) |
| Apps and menus | «åpne Kalkulator» (open Calculator), «åpne YouTube» (open YouTube in the browser), «bytt til Safari» (switch to Safari), «velg Ny i Fil-menyen» (choose New in the File menu) |
| Calendar and reminders | «minn meg på tannlegen i morgen klokka ni» (remind me of the dentist tomorrow at nine), «hva har jeg i kalenderen i dag» (what is in my calendar today) |
| Files in the home folder | «finn PDF-ene på skrivebordet» (find the PDFs on the desktop), «flytt PDF-ene til mappen Arkiv» (move the PDFs to the folder Arkiv) |
| The Mac | «sett volumet til 30 prosent» (set the volume to 30 percent), «skru opp lyden» (turn the sound up), «demp lyden» (mute), «slå på mørk modus» (turn on dark mode), «ta et skjermbilde» (take a screenshot), «åpne innstillinger for lyd» (open sound settings) |
| Arithmetic | «hva er 15 prosent av 2400» (what is 15 percent of 2400), «summer 120, 80 og 45» (sum 120, 80 and 45) |
| Recipes | «kjør oppskrift Ukesrapport» (run the recipe Ukesrapport) |
| Stop | «stopp», «Esc» |

**Not working yet:** copy, paste, new tab, minimise, drag and drop, right click and save. The brightness of the built-in display cannot be controlled, because macOS has no public way to do it.

Calendar, Reminders, dark mode (Automation of System Events) and screenshots (Screen Recording) need their own permissions. Freeglide never asks for them in the middle of a command. Grant them in its settings under Tilganger.

## Approval

Actions that change something get a card with target and consequence. You say yes with a click of a mouse or trackpad, or by holding space for one second. Esc declines. Speech, Return, VoiceOver presses and clicks from other programs never approve. See [SECURITY.md](SECURITY.md).

- **Yellow card:** for example opening an unknown app, OK or Confirm when the dialog text can be shown, a button in a language Freeglide does not know, reminders and events, moving and copying files, drafts in Mail, dark mode and web searches.
- **Red card:** sending in Mail, deleting a note and moving files to the Trash. It appears only when the recipient, text or file name can be read. Otherwise Freeglide stops and you do the step yourself.
- **Never:** passwords, BankID, bank payments and system permissions.
- A yes applies to this one step in this one window. If the window changes before the step is sent, nothing is done.

## Limitations

- No clicks guided by screenshots or coordinates. If an app has an empty accessibility tree, Freeglide asks you to be more precise or do it yourself.
- Sending in real Mail has not been tried. Payment is only simulated in the checks.
- Voice Control and Switch Control cannot approve cards, because their presses cannot be told apart from another program.
- Speech recognition has only been measured with synthetic speech. Dialect testing remains.
- The danger words cover Bokmål, Nynorsk, Swedish, Danish and English, with some core words in German and French. Short words that only use letters Norwegian also has, such as «Eliminar», can pass without a card when the rest of the window is Norwegian.

## Development

```sh
export FREEGLIDE_SCRATCH_PATH=.build-local
swift build --scratch-path "$FREEGLIDE_SCRATCH_PATH" -Xswiftc -warnings-as-errors
Tools/test.sh
Tools/test.sh --module Integration
Tools/Bench/bench.sh
```

The checks and the bench need no permissions, network or models. Replayed and simulated measurements are always labelled as such, never as end to end. See the [architecture](docs/ARCHITECTURE.md), the [test bench](docs/scenarios/README.md) and the [contribution guide](CONTRIBUTING.md). We especially need help with dialects, Norwegian danger words and trials in real apps.

## License

[Apache-2.0](LICENSE). Freeglide uses whisper.cpp (MIT) and can download NB-Whisper from the National Library of Norway (Apache-2.0). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
