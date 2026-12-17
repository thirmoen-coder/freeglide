# Third-party notices

Freeglide is licensed under [Apache-2.0](LICENSE). This file collects license, copyright and change notices for code, frameworks and models from others.

## Source code

The source contains no borrowed code. When code is borrowed from a project under MIT or Apache-2.0, an entry is added here with project, version or commit, license, files and changes. The original copyright notice and license text stay in the file that holds the code.

## Optional framework: whisper.cpp

Used only when the app is built with `FREEGLIDE_WITH_WHISPER=1`. The default build does not link it. The framework is not part of the source.

- **Project:** [ggml-org/whisper.cpp](https://github.com/ggml-org/whisper.cpp), version v1.9.2
- **File:** `whisper-v1.9.2-xcframework.zip` from the GitHub release, 53,575,921 bytes, SHA-256 `af74fed13ea7f2d5ca2a39d9f58ec177713fafd7cab63aef4e27b79f3ceca80b`
- **Use:** the prebuilt `whisper.framework` without changes, copied into the app under `Contents/Frameworks` and signed again
- **License:** MIT. The text below is from `LICENSE` in the tag v1.9.2.

```text
MIT License

Copyright (c) 2023-2026 The ggml authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## NB-Whisper Small and Large

The AI Lab of the National Library of Norway has released both models under [Apache-2.0](LICENSE). They are based on OpenAI's Whisper. The user chooses whether to download a model. The app and disk image contain no model weights. The file is named `ggml-model-q5_0.bin` in both revisions. The app checks the byte count and SHA-256 against the [model registry](Sources/FreeglideSpeech/Models.swift).

| Model | Revision at NbAiLab | Bytes | SHA-256 |
|---|---|---:|---|
| NB-Whisper Small Q5_0 | [`e9bb5cb83cb74c96239fd506163aa97cff2fce4c`](https://huggingface.co/NbAiLab/nb-whisper-small/tree/e9bb5cb83cb74c96239fd506163aa97cff2fce4c) | 175,209,680 | `2a9025afb6e825fc4ae6a46671e0cb2f43e62f1dec87270deea6fe61b5285a20` |
| NB-Whisper Large Q5_0 | [`8c6249fdeeb4dcd05e5735a4c39640607eb6e4ac`](https://huggingface.co/NbAiLab/nb-whisper-large/tree/8c6249fdeeb4dcd05e5735a4c39640607eb6e4ac) | 1,081,140,203 | `feb5951ae694a62cfeb81fb501f6cfa8cc50d96bcddb1e4e8215f7006bac23a2` |

## Apple frameworks

Apart from the optional whisper.cpp framework, the code imports only Apple's system frameworks and the Swift standard library: Foundation, Dispatch, Darwin, Synchronization, SwiftUI, AppKit, Combine, CoreGraphics, QuartzCore, ApplicationServices, Carbon, AVFoundation, CoreAudio, CryptoKit, EventKit, FoundationModels, IOKit, NaturalLanguage, ScreenCaptureKit and others that ship with macOS. They are covered by Apple's own terms and are not copied into the app.

## Brand

The app icon (`Tools/Distribution/AppIcon.icns`) was made for this project.
