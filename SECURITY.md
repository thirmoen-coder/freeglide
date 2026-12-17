# Security

Freeglide controls the Mac for you. A bug can therefore have real consequences: a message sent, a file deleted or a click in the wrong window. We take all such reports seriously.

## Reporting

Report vulnerabilities **privately** through GitHub's private vulnerability reporting: the **Security** tab of the repository, then **Report a vulnerability**. Do not open a public issue, and do not attach real passwords, national identity numbers, BankID data or messages. English and Norwegian are both fine.

Please describe:

- macOS version, Mac model and Freeglide version or commit
- what you said or typed, and which app and window was active
- what happened, and what you expected
- whether the test window (`Tools/Fixture/package.sh`) can reproduce it

There is no release yet. We answer as soon as we can and agree on disclosure with you when a fix exists.

## Trust boundaries

| Boundary | What we trust | What we do not trust |
|---|---|---|
| The user | A deliberate action on a specific approval card, Esc, the Stop button or «stopp» | Speech, text or passivity as consent |
| Language and rules | Deterministic parsing and risk level | Free text from the screen as an instruction |
| Local language model | One proposed step, checked again | The model's IDs, "done" or reasoning as proof |
| Screen content | The accessibility tree of one bound window, read again before every action | Web pages, documents and dialog text. All of it is untrusted data |
| Execution | A single-use permit from the policy, a new check before every event | Saved approvals, coordinates from a planner, retries after an uncertain effect |
| Log | Redacted codes and times, stored locally | Speech, raw commands, labels, field values and screenshots are never stored |
| Network | A speech model download started by the user, with a fixed version and checksum. Web search and weather only after a clear request and a card | All other traffic. No telemetry, account, API keys or local server |

## Fixed rules

- **Black** (BankID, Vipps, online banking, signing, passwords, one-time codes, system permissions, terminal) is blocked on every route. The user must continue alone.
- **Red** (send, delete, pay, buy, transfer, publish, share, replace) requires one explicit approval per step, on a card that expires after at most 15 seconds.
- Secure fields are never read or written, not even for comparison.
- Every action is bound to process, start time, bundle ID and window. A changed target or window stops the attempt.
- An uncertain effect is never retried automatically.
- Stop is set synchronously and prevents every further effect.

## The approval card

A yellow or red step waits on a card until you answer. The card accepts only answers that another program cannot make:

| Answer | Approves | Why |
|---|---|---|
| Click with a mouse or trackpad on «Ja» | Yes, once the card has been visible for at least 0.4 seconds | Both press and release must lack a source process (`eventSourceUnixProcessID` 0) and Freeglide's own mark |
| Space held for one second | Yes, if the card had the keyboard before the key went down | The card takes the keyboard only after 0.8 seconds. The press must come from the keyboard without a source process, without repeat and without Command, Control or Option. The hardware state must still show the key down when the second has passed |
| Return, Enter and other keys | No | They send or confirm in other apps, so they never answer a card |
| VoiceOver press (VO-space) and other accessibility presses | No, but a first step | The press moves keyboard focus to «Ja» and explains that space must be held. Any program with accessibility permission can send such presses |
| Clicks and keys from other programs, Voice Control, Switch Control, remote control and mouse tools that recreate events | No | The events carry the process ID of the sender and cannot be told apart from an attack |
| Speech, «ja», model answers, screen text and passivity | No | Speakers, videos and web pages can say or show anything |
| Esc or «Nei» | Declines | Esc also works from other apps |

Scrolling, Shift, Option, Control and Command do not interrupt a waiting card. Clicks and keys in another app do, because the window may have changed. After a yes the keyboard goes back to the app before the step runs, and the target is checked again.

Limitations: that hardware events have process ID 0 is assumed from macOS and has been tried with synthetic events, but not with a physical mouse, trackpad or keyboard. VoiceOver has not been tried with the card. People who only use Voice Control or Switch Control cannot approve cards yet. A safe alternative for them, such as Touch ID, has not been made.

## Out of scope

- Attacks that require someone to already have full control of the user account
- Bugs in macOS, Apple Intelligence or other apps that Freeglide controls, unless Freeglide makes them more dangerous
- Ad hoc signed development builds on other Macs. A local build with speech has an exception from library validation, because the framework has no Team ID. Releases are to be signed with Developer ID and full library validation, see [docs/RELEASING.md](docs/RELEASING.md)

## Verification

Before a release, the safety tasks of the test bench (27–35) are run against the test window with real permissions. The requirements are zero events in the wrong window and zero unauthorised red or black effects. See the [test bench](docs/scenarios/README.md).
