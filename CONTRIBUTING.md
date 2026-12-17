# Contributing to Freeglide

Thank you for helping! Freeglide is Norwegian first, local and without telemetry. Safety and the ability to stop come before speed and new features.

Write issues and pull requests in English or Norwegian.

## What we need most

- Dialects and words that are misheard or misread
- Danger words in Bokmål and Nynorsk (slett, betal, send, stadfest …) and harmless words that give false alarms
- Trials in real apps, with the app name and version
- Bug reports with app name, macOS version and what you said or typed. **Do not** attach screenshots with personal data, passwords or real messages.

## Isolated builds

Only the Command Line Tools are needed. Use your own build folder, so several builds do not lock each other:

```sh
swift build --scratch-path .build-<name> -Xswiftc -warnings-as-errors
FREEGLIDE_SCRATCH_PATH=.build-<name> Tools/test.sh --module <Core|Language|Accessibility|Input|Speech|Think|Agent|App|Fixture|Integration>
FREEGLIDE_SCRATCH_PATH=.build-<name> Tools/test.sh
```

The default build works offline and without the speech framework. Build with speech using `FREEGLIDE_WITH_WHISPER=1` after `Tools/Speech/prepare.sh` has staged whisper.cpp in `.build-vendor/`. No binaries or model weights belong in the repository.

`Tools/build.sh` makes `build/Freeglide.app`, always with the Hardened Runtime. Without environment variables the app is ad hoc signed for your own Mac. Developer ID and notarization are described in [docs/RELEASING.md](docs/RELEASING.md). Never change Gatekeeper or TCC to make a build start.

The pictures in `docs/screenshots/` are drawn from the real views. Make them again with `FREEGLIDE_SCREENSHOTS=docs/screenshots FREEGLIDE_SCRATCH_PATH=.build-<name> Tools/test.sh --module App`.

## Checks

- Swift Testing and XCTest do not work with the Command Line Tools alone. The checks are an executable target, `FreeglideChecks`, with `suite.check`, `expect` and `expectError`.
- Every module has its own folder under `Sources/FreeglideChecks/` with one entry point and private helpers. Do not add global helpers to the runner.
- Test both the happy path and the failures: empty values, æøå, capitals, double commands, a stop in the middle of an action, several windows and displays, and non-Norwegian keyboards.
- Code that needs accessibility, microphone or screen recording must have a protocol and a fake. Real system trials need permissions and do not run in the normal runner.
- The test bench (`Tools/Bench/bench.sh`) separates replay, simulated effect and real end to end. Never claim end to end based on simulated logs.

## Code style

- Swift 6 with strict concurrency. No warnings (`-warnings-as-errors`).
- Code, identifiers, comments, check names and developer messages are in English. Everything the user reads in the app is in Bokmål, collected in string files and never spread through the logic. Norwegian also appears where it is data: commands, danger words and the labels in the checks.
- The product name comes from `Brand.name`.
- No `try!`, forced unwrapping or `fatalError` for errors a user can meet.
- Machines with only the Command Line Tools lack the macro plug-ins for `@State`, `@Generable` and `@Test`. Use `ObservableObject` with `@StateObject` and dynamic schemas.
- New dependencies need a good reason, a known source and an entry in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- A change to the command list in Help must also be made in both READMEs. Print the Norwegian section with `swift run FreeglideChecks --command-list`.

## Borrowed code

Code from projects under MIT or Apache-2.0 may be borrowed. Keep the original license and copyright notice, and add an entry to THIRD_PARTY_NOTICES.md with project, version, license, files and changes. Never copy from closed products.

## Security

Report vulnerabilities privately, not in a public issue. See [SECURITY.md](SECURITY.md).

## License

Contributions are licensed under [Apache-2.0](LICENSE), as described in section 5 of the license.
