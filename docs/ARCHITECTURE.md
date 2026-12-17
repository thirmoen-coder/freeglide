# Architecture

Freeglide turns one Norwegian command into at most a few checked actions in the app in front. Everything runs on the Mac. This document describes the design and its rules. Time budgets are goals, not measured end-to-end times.

## How it should feel

You hold the talk key and say «trykk Lagre». A small panel shows what the app hears without taking focus from your document. A marker frames the right button before it is pressed. When the save sheet has been observed, the panel says that the press had an effect. It never says "saved" just because a key event went out.

Two equal buttons give a short numbered question. Sending or deleting shows what will happen before you can approve. One Esc, the Stop button or «stopp» while the microphone is open cancels. Typing works from the first launch, without a speech model.

## Four routes, one check before acting

| Route | Input | Budget, last audio to first event (warm p50) |
|---|---|---:|
| Reflex | An exact, whole command such as «rull ned» or «åpne Kalkulator» | 300 ms |
| Look | A named target such as «trykk Søk» or «velg den andre fanen», filtered by role, label and ordinal | 600 ms |
| Think | A clear goal with several steps. The local model proposes one step at a time against fresh data | 2,000 ms |
| Recipe | An explicit «kjør oppskrift …» and one exact saved name | 500 ms to the first step |

1. The UI binds the active window before the panel can take focus. Speech delivers partial texts and at most one final text. A partial text can stop, never start.
2. The language module parses the whole utterance. Stop and negation come first. Incomplete text, corrections, two competing commands or an unknown target give a question. Nothing escalates to the model automatically after an error.
3. The agent reads a `ScreenSnapshot` of the bound window and prepares a `PreparedAction`. An exact, unambiguous name wins. Fuzzy similarity gives a question without an action.
4. The policy classifies the intent, the concrete action, focus, target and dialog. The agent can raise the risk, never lower it.
5. After a new check the agent issues a single-use `ExecutionPermit`. Input claims it once, checks again and delivers.
6. Accessibility reads the expected effect. Only `.confirmed` counts as done. An uncertain effect is reported as uncertain and never repeated.

Recipes are bound to one app and at most eight steps, without loops, saved approvals or recorded content from other fields.

## Modules

| SwiftPM target | Responsibility | Depends on |
|---|---|---|
| `FreeglideCore` | Value types, protocols, log format, stop signal, permits and test doubles | Apple frameworks only |
| `FreeglideSkills` | Calendar, reminders, files, mail drafts, web search, arithmetic and system controls | Core |
| `FreeglideLanguage` | Grammar, numbers, time and risk | Core, Skills |
| `FreeglideAccessibility` | Reading windows, matching, binding, checks before and after | Core |
| `FreeglideInput` | Delivery, keyboard layouts, pointer fallback and app launch | Core |
| `FreeglideSpeech` | Talk key, model files and transcription | Core, optional whisper |
| `FreeglideThink` | Filtered local planning with FoundationModels | Core, Skills |
| `FreeglideAgent` | Routes, approval, recipes and log | Core, Skills |
| `FreeglideUI` | SwiftUI, permissions and wiring of the real services | All of the above |
| `FreeglideApp` | Menu bar and entry point | Core, UI |
| `FreeglideFixtureKit`, `FreeglideFixture` | Test window, local oracle and test bench | Core |
| `FreeglideChecks` | Executable checks without XCTest | All of the above |

The protocols are in [Services.swift](../Sources/FreeglideCore/Services.swift). The service modules do not import each other, apart from the skill types shown above. The product name lives in [Brand.swift](../Sources/FreeglideCore/Brand.swift).

## Risk levels

| Level | Examples | Rule |
|---|---|---|
| Green | Scroll, open a known app, focus a named search field, write in an ordinary local field | Check, highlight, act and read the effect |
| Yellow | Move files, create an event, change a setting, a button in an unknown language | A card with target and change before acting |
| Red | Send, delete, pay, buy, transfer, publish, share, replace, Return in a messaging app | Exact target, consequence, recipient, amount or content. One explicit approval per step. Missing details stop |
| Black | BankID, Vipps, online banking, signing, passwords, one-time codes, system permissions, terminal | Blocked on every route, including keyboard, menus and recipes |

Danger words are matched in Bokmål, Nynorsk, Swedish, Danish and English, also inside labels and warnings, after folding Unicode lookalikes and invisible characters. A button in a language the lists do not cover gets at least a yellow card when the language is clear. The approval card and its trust model are described in [SECURITY.md](../SECURITY.md).

## Reading windows

- A window is read through the Accessibility API with a time limit, at most 4,000 elements and a depth of 100. Focus and dialogs come first, then what is visible, then the rest. The walk is iterative, because deep web views overflowed the stack of a recursive one.
- An error on one attribute affects only its own element. Frames with zero size are skipped, but their children are kept. Both are common in real apps.
- Values in secure or unknown fields are never read.
- If an app has an empty tree, Freeglide asks the user. There are no clicks guided by images or coordinates.

`Tools/Probe/run.sh` reads real windows and prints numbers only. Use it after every change to the reader, because synthetic windows hide errors that exist only in real ones.

## Speech

- NB-Whisper Small Q5_0 is the default and Large Q5_0 is optional. Both run through whisper.cpp with the language code `no`, without translation or a silent fallback to English. Apple's `SpeechTranscriber` had no Norwegian model on macOS 26 when this was checked in December 2026.
- Hold to talk, with a 250 ms delay so that Option combinations such as @ still work. No open microphone and no wake word.
- Short audio blocks are decoded while the key is held. On release the last covering text is reused when possible, so the wait is short.
- The model is downloaded only after an explicit choice, with a pinned revision, byte count and SHA-256.

## Think

- Uses `SystemLanguageModel.default` with dynamic schemas, since the macro plug-ins are missing without Xcode. No cloud.
- The model sees at most ten relevant, unambiguous candidates. In a small trial it chose wrongly with 40 or more, so a valid ID is not proof. The agent requires an independent match between the user's words, the role and the target in the same observation.
- The model has no tools that act, read or approve. Text from the screen is passed as untrusted data.
- When Apple Intelligence is off or the model is not ready, the other routes still work.

## Stop and privacy

- `StopSignal` is set synchronously, before any queue or actor. An event already being delivered cannot be taken back, and its outcome is then reported as unknown.
- Writing checks focus, security and result for every chunk of at most 16 characters. No blind paste, automatic Return or automatic retry.
- The activity log holds random session IDs, step numbers, times, action types, risk levels and result codes. It never holds speech, commands, labels or field values. The folder is private, and the log rotates after seven days or 5 MB and can be deleted in the app.

## Building

`Tools/build.sh` builds for arm64, assembles `build/Freeglide.app`, removes local search paths and signs with the Hardened Runtime. Releases are described in [RELEASING.md](RELEASING.md). There is no automatic updater.
