<div align="center">
  <img src="Resources/icon-512.png" width="140" alt="Grañipa icon">

  # Grañipa

  **Record meetings on your Mac and see who promised to do what.**

  ![macOS 26+](https://img.shields.io/badge/macOS-26%2B-blue)
  ![Swift 6](https://img.shields.io/badge/Swift-6-F05423)
  ![License: MIT](https://img.shields.io/badge/License-MIT-green)
  ![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen)

  **English** | [简体中文](README.zh-CN.md) · [Changelog](CHANGELOG.md)
</div>

---

**Grañipa 2.4.0 (build 14)** records your microphone and system audio on separate tracks without a bot joining the call. Apple transcribes both tracks on your Mac by default. With AI Notes, you can turn the conversation into a summary, open tasks and a follow-up email draft.

[Latest public download](https://github.com/Zertyn-Enterprises/granipa/releases/latest) · [What's new since 2.1.0](CHANGELOG.md#240-build-14) · [Workspace guide](docs/Workspace.md) · [What leaves your Mac](#privacy)

**Upgrading from 2.1.0?** This version fixes a crash that could close Grañipa when you stopped recording. Open **Today** to see your next calendar event, your work, what you're waiting for and recent meetings. All screenshots use fictional data.

<p align="center">
  <img src="docs/home.png" width="900" alt="Today with work to do, people to follow up with and recent meetings">
</p>

## Follow up after a meeting

AI Notes looks for commitments still open when the conversation ends. In **Tasks**, use the three tabs to decide what to do next.

| Tab | What you'll find |
|---|---|
| **For me** | Your open tasks, with overdue deadlines first by default. Use the sun to put a task in Today without changing its deadline. |
| **Waiting on** | What others owe you, grouped by person. Schedule a follow-up separately from the due date. |
| **To sort** | Tasks missing an owner, possible duplicates, possible deliveries and suggested dates. If someone said “by Friday,” you can confirm the proposed day or leave the deadline blank. |

<p align="center">
  <img src="docs/tasks.png" width="900" alt="Tasks with For me, Waiting on and To sort tabs">
</p>

Use **Select** to assign, complete or delete several tasks together. **Undo** reverses the bulk change. Find finished work under **Filter → Show completed tasks**.

Write Markdown in **Notes**, save versions and link documents to meetings. **Projects** brings together meetings, notes and tasks. The [workspace guide](docs/Workspace.md) explains how to review project suggestions and check later mentions of a commitment.

## Record and review a conversation

Click **Record** in the sidebar and **Stop** when the meeting ends. By default, transcription starts after Stop. For text during a call, turn on **Settings → General → Live transcription** and optionally **Live captions overlay**.

<p align="center">
  <img src="docs/transcript.png" width="900" alt="Transcript of a team meeting with separate lines for each speaker">
</p>

- **Hear yourself clearly.** Playback raises a quiet microphone voice relative to the other speakers. The original recording stays unchanged.
- **Keep speaker audio out of your lines.** Echo cleanup compares words, their timing and changes in volume on both tracks. It saves a local backup before removing detected loudspeaker echoes from the **Me** transcript. Short, overlapping replies can still be hard to separate.
- **Identify speakers.** Grañipa separates voices locally and can split a line when the speaker changes. It matches familiar voices against saved voiceprints. Recognized speakers get names and uncertain speech keeps a generic label. You can rename speakers in the transcript.
- **Correct a language or spelling.** Pick up to three languages for auto-detection in **Settings → General**. If the language is wrong, use **Re-transcribe in…** with the saved audio. Add names and unusual terms to **Settings → AI → Vocabulary** to help with transcription and notes.
- **Revisit a moment.** Click a timed word to jump to its audio. Export notes as Markdown, subtitles as SRT or WebVTT, or both tracks as one M4A file. You can also copy a recap for Slack or Notion.
- **Manage storage.** In **Settings → General → Storage & startup**, use **Free space** to remove saved audio while keeping transcripts and notes.

## Ask about your meetings

Open a meeting for **Summary**, **Ask AI**, **Transcript** and **My notes**. Press **⌘J** to ask across meetings. You can choose specific meetings, follow timestamp citations back to the conversation and save an answer as a note.

<p align="center">
  <img src="docs/ask-ai.png" width="780" alt="Ask AI across meetings in the example library">
</p>

AI Notes and Ask AI use a signed-in command-line tool on your Mac (`claude`, `codex`, `gemini` or `grok`). Grañipa doesn't need an API key for these features. The **Test** button in **Settings → AI** sends a short test prompt through the chosen tool. If notes fail, the app explains what to check.

For a single meeting, **Fast** uses relevant excerpts and **Full** can include up to 400,000 transcript characters. You can choose a model and reasoning effort where supported, customize note templates and revisit past questions. Save an answer as Markdown or turn suggested action items into tasks.

## Dictation and Mac tools

- **Dictation.** Hold Right ⌥ to speak and release to paste. A quick tap toggles listening. Apple dictation runs locally by default. **Choosing Muse for dictation sends your microphone audio to Meta.**
- **Shortcuts.** Open clipboard history, copy text from the screen with OCR, or snap and tile windows. Configure shortcuts and a macro key in **Settings → Shortcuts**.
- **Logitech mouse and keyboard control is off by default.** In **Settings → Extras → Mouse**, enable **Control Logitech devices** for an MX Master 3S or MX Keys Mini over Bluetooth. Customize buttons, gestures, wheel direction and per-app actions. Device access uses Input Monitoring and actions in other apps need Accessibility. See [OpenLogi attribution](THIRD_PARTY_NOTICES.md).

## Shortcuts

| Shortcut | Action |
|---|---|
| `⌘K` | Full-text search across titles, notes & transcripts |
| `⇧⌘N` | Create a task in Tasks |
| `⌘N` | Create a note in Notes |
| `⌘F` | Search the current task or note list |
| `⌘J` | Ask AI across meetings |
| Hold Right `⌥` | Hold-to-talk dictation into the active app |
| `⌥⇧V` *(or Macro + V)* | Clipboard history panel |
| `⌥⇧T` *(or Macro + T)* | Capture screen text (OCR) |
| `⌥⇧E` *(or Macro + E)* | Emoji & Symbols viewer |
| `⌥⇧H` *(or Macro + H)* | Dictation history |
| `⌃⌥ ←` `→` `↑` `↓` *(or Macro + Arrow)* | Snap window to half |
| `⌃⌥ ⏎` / `⌃⌥ C` | Maximize / center window |
| `⌃⌥ U` `I` `J` `K` | Snap window to quarter |
| `⌃⌥ D` `F` `G` | Snap window to third |
| `⌃⌥ ⌫` | Restore previous window frame |
| `⌃⌥ A` *(or Macro + A)* | Tile all windows of the frontmost app in a grid |

---

## Install and update

On an Apple Silicon Mac running macOS 26 or later, download the ZIP from the [latest public release](https://github.com/Zertyn-Enterprises/granipa/releases/latest). Unzip it and drag **Grañipa.app** into **Applications**. Use **Check for Updates…** in the menu bar to check for a newer release.

Allow microphone and system audio access to record both sides. Calendar access lets Today show upcoming events. Speech and speaker models may need a download on first use. You can review access in **Settings → Permissions**.

## Privacy

The meeting library, transcripts, notes and saved recordings live in `~/Library/Application Support/Granipa/`. Recording, Apple transcription, local speaker separation, project matching and date review run on the Mac.

| Feature | What can leave your Mac |
|---|---|
| AI Notes, Ask AI and speaker name inference | The selected command-line tool can send text, including meeting content, to its provider. |
| Muse for live meetings | System audio goes to Meta. The meeting microphone track stays on your Mac. |
| Muse for dictation | This separate choice sends your dictated audio to Meta. Muse requires a Meta API key. |
| Optional dictation rewrite | The transcribed text goes to the configured endpoint. |
| Webhooks and agents | Enabled webhooks send event data to configured URLs. Authorized agents can read or change workspace data according to their access. |
| Updates | Sparkle checks GitHub Releases for updates. |

## Local REST API, MCP and webhooks

The local server and workspace access are off by default. The [agent guide](docs/Workspace.md#enabling-an-agent) covers the separate workspace token and read-only or read/write access. The examples below use the original meeting API and its own token.

Enable the local server in *Settings → Integrations → API*. Supply the original meeting token through the client environment variable `GRANIPA_API_TOKEN`. Replace the meeting ID with an ID from the list response.

```sh
MEETING_ID='replace-with-meeting-id'
granipa_local_api() {
  printf 'Authorization: Bearer %s\n' "$GRANIPA_API_TOKEN" | curl -fsS -H @- "$@"
}
granipa_local_api http://127.0.0.1:7799/v1/meetings
granipa_local_api "http://127.0.0.1:7799/v1/meetings/$MEETING_ID/transcript"
granipa_local_api http://127.0.0.1:7799/v1/folders
```

Verify the HMAC-SHA256 signature against the original request body.

```python
import hashlib, hmac

expected = "sha256=" + hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()
valid = hmac.compare_digest(expected, request.headers["X-Granipa-Signature"])
```

---

## Build from source

Use the Xcode 26 toolchain.

```sh
git clone https://github.com/Zertyn-Enterprises/granipa.git
cd granipa
swift build --disable-keychain
swift test --disable-keychain --no-parallel
python3 Tests/Shell/test_bundle_signing.py
```

Maintainers can run `./Scripts/bundle.sh release` to create **build/Grañipa.app**. Both debug and release packaging require a **Developer ID Application** certificate for team `R4V252C833`. Set `CODESIGN_ID` to an eligible name or hash to choose one. If the certificate is missing or signing fails, packaging stops. It never falls back to another identity or an ad hoc signature.

[Contributing](CONTRIBUTING.md) · [Release instructions](docs/RELEASING.md) · [Report an issue](https://github.com/Zertyn-Enterprises/granipa/issues)

## Acknowledgments

- [GRDB.swift](https://github.com/groue/GRDB.swift) (MIT) — SQLite WAL & FTS5 persistence.
- [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache-2.0) — offline CoreML speaker diarization & embeddings (derived from [pyannote](https://github.com/pyannote/pyannote-audio)).
- [Sparkle](https://sparkle-project.org) (MIT) — signed macOS software updates.
- [AudioCap](https://github.com/insidegui/AudioCap) & Apple's Core Audio process-tap sample — system audio capture reference.

## License

[MIT](LICENSE)
