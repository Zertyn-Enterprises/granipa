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

**Grañipa 2.4.0 (build 14)** records your microphone and system audio on separate tracks without a bot joining the call. Apple transcribes both tracks on your Mac by default. With AI Notes, you can turn the conversation into a summary, open tasks and a follow-up email draft. AI Notes can also name an untitled meeting.

[Latest public download](https://github.com/Zertyn-Enterprises/granipa/releases/latest) · [What's new since 2.1.0](CHANGELOG.md#240-build-14) · [Workspace guide](docs/Workspace.md) · [What leaves your Mac](#privacy) · [FAQ](#faq)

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

Write Markdown in **Notes**, save versions and link notes to meetings or to one another. In **Projects**, use **Activity → New review note** to gather decisions, open tasks by owner and links to recent meetings. The [organizer](docs/Workspace.md#meeting-organizer) can file clear matches automatically. Use **Find projects** to review suggested groups of older meetings and notes. You can [check later mentions](docs/Workspace.md#commitment-review) before marking a commitment done.

## Record and review a conversation

**Which calls can I record?** Grañipa captures what plays through your Mac, including Zoom, Google Meet, Microsoft Teams, Webex and Slack Huddles. In **Settings → General → Meeting detection**, **Detect calls automatically** is on by default. When Zoom, Teams, Webex or a supported browser (Chrome, Safari, Firefox, Brave, Arc or Edge) starts using the microphone, Grañipa can offer to record. For the Slack desktop app, start recording manually. **When call ends** lets you choose **Ask to stop**, **Stop automatically** or **Do nothing**.

If you use Calendar, **Today** can show **Join and record** for an event with a meeting link. Grañipa uses the event title and can show the previous summary and open tasks for a recurring meeting.

Click **Record** in the sidebar and **Stop** when the meeting ends. Grañipa records AAC files with a target of 64 kbps for the mono microphone and 128 kbps for system audio (up to stereo) via a Core Audio tap. It converts higher sample rates and extra channels automatically. By default, transcription starts after Stop. For text during a call, turn on **Settings → General → Live transcription** and optionally **Live captions overlay**.

<p align="center">
  <img src="docs/transcript.png" width="900" alt="Transcript of a team meeting with separate lines for each speaker">
</p>

- **Hear yourself clearly.** Playback raises a quiet microphone voice relative to the other speakers. The original recording stays unchanged.
- **Keep speaker audio out of your lines.** Echo cleanup compares words, their timing and changes in volume on both tracks. It saves a local backup before removing detected loudspeaker echoes from the **Me** transcript. Short, overlapping replies can still be hard to separate.
- **Identify speakers.** Grañipa separates voices locally and can split a line when the speaker changes. It matches familiar voices against saved voiceprints. Recognized speakers get names and uncertain speech keeps a generic label. You can rename speakers in the transcript. Review **Remembered voices** under **Settings → AI → Speakers**. **Infer speaker names** can use meeting text to suggest names.
- **Correct a language or spelling.** Pick up to three languages for auto-detection in **Settings → General**. If the language is wrong, use **Re-transcribe in…** with the saved audio. Add names and unusual terms to **Settings → AI → Vocabulary** to help with transcription and notes.
- **Revisit a moment.** Use ⌘K to find a transcript line. Click a timed word to jump to its audio and follow the highlight as it plays. Click the speed in the waveform player to choose 1×, 1.5× or 2× and listen to **Both**, **Mic** or **System** when both tracks are available.
- **Share a recap.** Export notes as Markdown, subtitles as SRT or WebVTT, or both tracks as one M4A file. You can also copy a recap for Slack or Notion.
- **Manage storage.** In **Settings → General → Storage & startup**, use **Free space** to remove recordings older than 30 or 90 days, or all saved audio. Transcripts, tasks and notes stay in the library. **Keep audio files** sets automatic cleanup after 7, 30 or 90 days, or keeps recordings indefinitely.

## Ask about your meetings

Open a meeting for **Summary**, **Ask AI**, **Transcript** and **My notes**. Press **⌘J** to ask across meetings. You can choose specific meetings, follow timestamp citations back to the conversation and save an answer as a note.

<p align="center">
  <img src="docs/ask-ai.png" width="900" alt="Ask AI answering a question about a team meeting with clickable timestamps">
</p>

- **One meeting.** **Fast** uses up to 20,000 transcript characters, selecting relevant excerpts for longer calls. **Full** can include up to 400,000 characters, alongside your summary, notes, tasks and previous questions.
- **Several meetings.** With ⌘J, automatic selection covers up to 8 meetings in Fast or 20 in Full. Use **Choose meetings** to pick the sources yourself. Citations such as `[#1 12:34]` link to the recording.
- **Keep an answer.** Read answers as they arrive, then find past conversations in **History → Filter history**. Use **Add to Notes** within a meeting or **Save as Note** across meetings. You can save Markdown files and turn suggested checklist items into tasks.
- **Customize the result.** In **Settings → AI → Templates**, edit a built-in template such as **1:1**, **Standup** or **Sales call**, or create your own with **New template**. Under **Providers**, enable **Choose model and speed** to set a model, reasoning effort, speed and transcript scope where supported. Codex offers **Ultrafast** on compatible models such as `gpt-6.2-sol`.

## Dictation and Mac tools

- **Dictation.** Hold Right ⌥ to speak and release to paste. A quick tap toggles listening and Esc cancels. History shows word counts and estimated typing time saved. **Settings → Dictation → Instant rewrite** can send the text to SpaceXAI or a custom OpenAI-compatible endpoint for cleanup. Apple dictation runs locally by default. **Choosing Muse for dictation sends your microphone audio to Meta.**
- **Clipboard and OCR.** Search local clipboard history, filter by type, preview images, check the source app and paste. History skips items marked concealed or transient. Drag over text on screen to copy it with Apple Vision.
- **Windows and shortcuts.** Snap or tile the front app’s windows with room for the Stage Manager strip. In **Settings → Shortcuts**, choose a macro key such as Right Shift or Caps Lock. Caps Lock stops toggling capitals while used as a macro key.
- **Logitech mouse and keyboard control is off by default.** In **Settings → Extras → Mouse**, enable **Control Logitech devices** for an MX Master 3S or MX Keys Mini over Bluetooth. Quit Logi Options+ or OpenLogi first. Customize buttons, gestures, the actions ring, pointer speed, wheel direction and per-app actions. Device access uses Input Monitoring and actions in other apps need Accessibility. See [OpenLogi attribution](THIRD_PARTY_NOTICES.md).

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

On an Apple Silicon Mac running macOS 26 or later, download the ZIP from the [latest public release](https://github.com/Zertyn-Enterprises/granipa/releases/latest). Unzip it and drag **Grañipa.app** into **Applications**. The downloaded app is signed with Developer ID and notarized by Apple. Use **Check for Updates…** in the menu bar to check for a newer release.

**No AI command-line tool is needed** for recording, Apple transcription, local speaker separation, dictation or the Mac utilities. Apple speech and FluidAudio speaker models may need a download on first use.

### Optional setup for AI Notes and Ask AI

Install **one** of these tools and sign in from Terminal. In **Settings → AI → Providers**, use **Copy install command** for a missing npm tool, or install Grok CLI separately. Click **Rescan** if needed, then select your provider. **Test** sends a short prompt through that tool.

| Tool | Install with npm if available | Sign in |
|---|---|---|
| [Claude Code](https://docs.anthropic.com/claude-code) | `npm install -g @anthropic-ai/claude-code` | `claude` |
| OpenAI Codex (ChatGPT) | `npm install -g @openai/codex` | `codex` |
| Gemini CLI | `npm install -g @google/gemini-cli` | `gemini` |
| Grok CLI | Separate installation | `grok login` |

### Permissions

You can grant access during setup or later in **Settings → Permissions**. Calendar and notification requests can appear at launch. Logitech has its own controls under **Settings → Extras → Mouse**.

| macOS permission | What it enables |
|---|---|
| Microphone | Your side of a meeting and spoken dictation. |
| System Audio Recording | Other participants and any other audio playing on the Mac. |
| Calendars | Upcoming events, recording titles and briefs for recurring meetings. |
| Notifications | Alerts when a call is detected, reminders to stop recording and transcription status. |
| Screen Recording | Capture the region you select to recognize text with OCR. |
| Accessibility | Right ⌥ or Right ⌘ dictation, automatic paste, macro keys, window management and Logitech actions in other apps. |
| Input Monitoring | Communicate with the optional Logitech mouse and keyboard. |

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

The local server and workspace access are off by default. The [agent guide](docs/Workspace.md#enabling-an-agent) covers the separate workspace token and read-only or read/write access. The agent token lives in Keychain. The examples below use the original meeting API and its own token. Use `?folder=ID` to filter meetings, `GET /v1/meetings/ID/notes` to read notes or `POST /v1/meetings/ID/enhance` to request AI Notes.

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

### Signed webhooks

In **Settings → Integrations → Webhooks**, click **Add webhook**, enter a URL, select events and click **Save**. Grañipa queues JSON `POST` requests locally and retries failed deliveries with increasing delays, up to five attempts in total.

| Event | What the receiver gets |
|---|---|
| `meeting.started` | Basic meeting details when recording starts. |
| `meeting.completed` | Meeting details and the transcript. Only send this to a destination you trust with the conversation. |
| `notes.enhanced` | Updated meeting details with the generated notes. |

Use `X-Granipa-Delivery` to recognize retries and `X-Granipa-Event` to identify the event. Verify the HMAC-SHA256 signature against the original request body.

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

## Roadmap

Ideas under consideration include a global ⌥Space command palette, light and automatic appearance, and language detection across more than three languages at once. For Windows support, [vote or join the discussion in #11](https://github.com/Zertyn-Enterprises/granipa/issues/11).

## FAQ

**Why is my transcript empty or missing the other speakers?**

In **Settings → Permissions**, check **Microphone** and **System Audio Recording**. Use **Check** or **Open Settings** as shown. For missing call audio, review **System Settings → Privacy & Security → Screen & System Audio Recording**, then start a new recording while the call is playing sound. If permissions get stuck after changing signing certificates, reset audio capture permissions with `tccutil reset AudioCapture com.zertyn.granipa` and record once to grant them again. For saved audio, check **Languages on this Mac** and use **Re-transcribe in…** if the language was wrong.

**Do I need an API key to connect Claude, ChatGPT, Gemini or Grok?**

Grañipa uses the [signed-in command-line tool](#optional-setup-for-ai-notes-and-ask-ai) for notes and questions. You don't enter a key in Grañipa for either feature. **Installed** means the program was found. Use **Test** to check that it can answer.

**What if AI Notes fails or takes too long?**

Follow the message in the meeting. Check the selected tool's sign-in and run **Test**. You can cancel a slow request, change the model under **Choose model and speed**, then use **Write notes** or **Write again** in **Summary**.

**Why won't a shortcut, paste or window action work?**

Check **Accessibility** and look for another app using the same key combination. Change shortcuts in **Settings → Shortcuts**. The dictation key has its own setting in **Settings → Dictation → Activation**.

**How do I update?**

Sparkle checks GitHub Releases automatically. You can also use **Check for Updates…** in the menu bar. If you build from source, rebuild after updating the code.

**Where is my data and how do I delete it?**

The [library](#privacy) lives outside the app. **Delete meeting** removes the meeting and its tasks. To keep the text and remove only recordings, use **Free space**. Clipboard history has its own **Clear history…** under **Settings → Extras → Clipboard & OCR**.

## Acknowledgments

- [GRDB.swift](https://github.com/groue/GRDB.swift) (MIT) — SQLite WAL & FTS5 persistence.
- [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache-2.0) — offline CoreML speaker diarization & embeddings (derived from [pyannote](https://github.com/pyannote/pyannote-audio), [CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/)).
- [Sparkle](https://sparkle-project.org) (MIT) — signed macOS software updates.
- [AudioCap](https://github.com/insidegui/AudioCap) & Apple's Core Audio process-tap sample — system audio capture reference.

Product names and trademarks belong to their respective owners. Grañipa is an independent open-source project.

## License

[MIT](LICENSE)
