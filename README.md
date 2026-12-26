<p align="center">
  <img src="docs/img/icon.png" width="128" alt="Claudio icon">
</p>

<h1 align="center">Claudio</h1>

<p align="center">
  <a href="https://github.com/gdhios/claudio/actions/workflows/ci.yml"><img src="https://github.com/gdhios/claudio/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
</p>

macOS menu-bar app. Select text in any application, press a shortcut, and Claudio rewrites it through Claude (or a local Ollama model), streams the result in a floating panel, then pastes it back in place of the selection.

Bring your own API key; dictation needs none. Nothing goes through a third-party server: the app talks to the Anthropic API (or your Ollama instance) directly.

**Download**: [claudio.okonoma.com](https://claudio.okonoma.com) or the [latest release](https://github.com/gdhios/claudio/releases/latest). Signed and notarized, macOS 14+, Apple Silicon. Unzip into /Applications.

## Usage

<p align="center">
  <img src="docs/img/palette-en.png" width="560" alt="The action palette, opened with ⌃⌥⌘K over a selection">
</p>

| Shortcut | Action |
|---|---|
| ⌃⌥⌘K | **Action palette**: type to filter, press 1–9 or ⏎ to run. Anything that matches nothing becomes a free instruction. |
| ⌃⌥⌘I | Fix spelling, grammar and phrasing, keeping language and tone |
| ⌃⌥⌘P | Turn a rough idea into a clear prompt |
| ⌃⌥⌘^ | Turn it into a full prompt (role, context, task, constraints, output format) |
| ⌃⌥⌘F | Translate to French |
| ⌃⌥⌘E | Translate to English |
| ⌃⌥⌘T | Rewrite in a professional tone |
| ⌃⌥⌘R | Summarize |
| ⌃⌥⌘L | Explain in plain words |
| ⌃⌥⌘D | Free instruction ("translate to Spanish", "make it bullet points"…). Hold it to say the instruction instead of typing it. With nothing selected it becomes a request ("write a message to move tomorrow's meeting") answered at the cursor; selection or not, the track playing goes along, so it can be asked about |
| ⌃⌥⌘Space | **Dictation**: hold, speak, release — the text lands at the cursor. Tap it to go hands-free. A right-hand modifier held alone, such as right ⌥, can replace it |

The panel opens near the pointer and streams the result. **⏎** pastes it over the selection, or at the cursor when nothing was selected, and restores the clipboard, unless no field took the text: it then stays there, ready for a ⌘V; **Esc** cancels; **⌘C** copies only. The source app keeps focus throughout. Shortcuts and system prompts are editable in Settings.

Dictation takes no selection: hold ⌃⌥⌘Space, speak, release, and the text is pasted where the cursor was — or tap it, and it listens hands-free until the next press. Recognition runs on the Mac: Apple's own by default, or [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra), downloaded once from Settings (600 MB), which punctuates and follows your vocabulary. The “uh”s are dropped and the names of your vocabulary spelled your way (`heard → written` replacements too), on the Mac as well. By default that is all: the text is pasted as the key comes up, with no API key and no model. Whatever is playing pauses while it listens, so music doesn't talk over the voice, and resumes once the microphone closes. A second shortcut listens in another language, each shortcut picks what its dictation becomes — pasted as said, or cleaned up, translated to English or turned into a prompt by a model — and the last 50 dictations are listed in Settings, text only.

Two things on first launch: an Anthropic API key (stored in the Keychain; `ANTHROPIC_API_KEY` overrides it in development), which dictation does without, and the Accessibility permission, which macOS requests on the first shortcut. Dictation adds two more, asked on the first press: Microphone and Speech Recognition.

## Build from source

```bash
Scripts/build_app.sh
open /Applications/Claudio.app
```

Swift Package Manager, Xcode 16+. The script builds in release, signs, and installs the bundle; signing and notarization options are documented in its header.

## How it works

- **Capture** ([Selection/](Sources/Claudio/Selection)): reads the selection through the Accessibility API, falls back to a simulated ⌘C for Chrome and Electron apps, and snapshots the clipboard to restore it once the app has read the pasted text, images and RTF included.
- **Actions** ([AI/ClaudioAction.swift](Sources/Claudio/AI/ClaudioAction.swift)): one enum case per action, carrying its system prompt and token budget. What is actually sent is a [ClaudioRequest](Sources/Claudio/AI/ClaudioRequest.swift), built from a catalog entry or a free instruction. The selected text travels inside a `<texte_source>` tag so that a selection like "summarize my emails" is transformed, not obeyed. With nothing selected, a free instruction goes out as a request under a prompt of its own ([AI/FreeRequest.swift](Sources/Claudio/AI/FreeRequest.swift)), inside a `<consigne>` tag. Whatever is playing follows a free instruction in a `<morceau_en_cours>` block, read alongside the capture and waited for only when the request leaves, and the panel names the track under the answer; catalog actions never receive it.
- **Providers** ([AI/AnthropicClient.swift](Sources/Claudio/AI/AnthropicClient.swift), [AI/OllamaClient.swift](Sources/Claudio/AI/OllamaClient.swift)): SSE streaming, shared `TextStreamClient` protocol. Parsing is separated from transport so it is tested on recorded transcripts. Model is chosen per action: Haiku 4.5 by default, Sonnet 5, Opus 5, or any local Ollama model.
- **Panel** ([UI/ResultPanelView.swift](Sources/Claudio/UI/ResultPanelView.swift)): a floating window that never steals focus. Stream fragments are batched every 60 ms; the window height follows the content.
- **Galette** ([Galette/](Sources/Claudio/Galette)): with the Galette music app installed, a track named in the panel gets Artist and Album buttons that open it there by name, through `galette://` links whose values are percent-encoded byte by byte. A browser's track without an album names a channel rather than an artist, so it only gets the artist of an "Artist – Title" title.
- **Dictation** ([Speech/](Sources/Claudio/Speech), [Coordinator/DictationCoordinator.swift](Sources/Claudio/Coordinator/DictationCoordinator.swift)): the key going down opens the microphone, the key coming up closes it — or, after a tap, the next press does. Recognition is Apple's, on-device (`SpeechAnalyzer` on macOS 26, `SFSpeechRecognizer` pinned to the device below), behind a `SpeechEngine` protocol so the cycle is tested on a fake one. Parakeet stands in for it on the same microphone, through [FluidAudio](https://github.com/FluidInference/FluidAudio), once downloaded and loaded (`ParakeetStatus`); its recording is read again as it grows (`GrowingTranscript`). `HeardText` is all that is done to a transcript before a model, if any, reads it. Pasted as said, nothing leaves the Mac. For another result, only the transcript does, sent to the chosen model — and not even that with a local model. A failed call still pastes the transcript. Playback is paused through the private MediaRemote framework ([Media/](Sources/Claudio/Media)) and resumed only if Claudio paused it: since macOS 15.4 only Apple's own binaries are told what is playing, so the state is read through `osascript` in a child process that the microphone never waits for, while the pause and play commands still go out from the app.
- **Cost** ([Storage/CostLedger.swift](Sources/Claudio/Storage/CostLedger.swift)): billed tokens are read from the stream and totalled per day, locally. Roughly $0.12 per hundred short actions with Haiku.
- **Updates** ([Support/UpdateChecker.swift](Sources/Claudio/Support/UpdateChecker.swift)): a daily read of a `version.json`. No data is sent.

## Tests

```bash
swift test                  # unit tests, seconds
Scripts/test.sh --smoke     # + every screen rendered to PNG, no network
Scripts/test.sh --release   # + real API calls
```

CI runs the first two levels on every push and pull request and publishes the rendered screens as artifacts. [TESTING.md](TESTING.md) describes what each level protects.

## Known limits

- Simulated ⌘C/⌘V use physical key codes: fine on QWERTY and AZERTY, not on Dvorak or Bépo.
- "Launch at login" requires the packaged app in /Applications, not `swift run`.

## License

[MIT](LICENSE). Independent project, not affiliated with Anthropic. Claude is a trademark of Anthropic, PBC.

Parakeet Ultra, by moondream after NVIDIA's Parakeet TDT, is downloaded separately under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). FluidAudio is under the Apache License 2.0. [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) has the details.
