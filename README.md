<div align="center">
  <img src="Resources/icon-512.png" width="140" alt="Grañipa icon">

  # Grañipa

  **An open-source macOS workspace for meetings, tasks, notes, projects and dictation.**

  ![macOS 26+](https://img.shields.io/badge/macOS-26%2B-blue)
  ![Swift 6](https://img.shields.io/badge/Swift-6-F05423)
  ![License: MIT](https://img.shields.io/badge/License-MIT-green)
  ![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen)

  **English** | [简体中文](README.zh-CN.md) · [Changelog](CHANGELOG.md)
</div>

---

Grañipa records your meetings **without a bot joining the call**, transcribes them on-device, separates speakers and remembers recurring voices, turns rough notes into structured deliverables, lets you **chat with one meeting or your entire meeting archive (`⌘J`)**, and replaces the Mac utilities you keep paying separate subscriptions for — hold-to-talk dictation, clipboard history, screen OCR, and window tiling.

**Local by default.** Recording, Apple transcription, speaker separation and commitment review run on your Mac. For AI notes and questions, Grañipa calls the configured `claude`, `codex`, `gemini` or `grok` CLI, which can send meeting content to the provider.

> **Local test build 2.3.0 (13)** includes the dedicated Tasks and Notes workspaces, project organizer and agent tools described in the [workspace guide](docs/Workspace.md). The [public 2.1.0 download](../../releases/tag/v2.1.0) predates these changes. See the [changelog](CHANGELOG.md).

<p align="center">
  <img src="docs/home.png" width="760" alt="Grañipa home — meetings organized by day">
</p>

## At a Glance

| Pillar | What you get |
|---|---|
| **🎙 Meetings & Transcripts** | Bot-free dual-channel capture (`Mic` + `System`), post-meeting or live on-device transcription, word-level echo/bleed removal, offline speaker diarization + persistent **Voiceprints**, synchronized `Both`/`Mic`/`System` waveform player, and word-by-word playback highlight & click-to-jump. |
| **✨ Ask AI (`⌘J`) & AI Notes** | Live streaming Q&A on a single meeting (up to **6.5 hours** of full verbatim context) or across your archive with **`+ Meetings` manual pinning**, persisted conversation history, clickable `[12:34]` citations, 1-click deliverables (`Add to Notes`, `Save .md`, `+N tasks`), templates, and optional per-provider **Model, Reasoning Effort & Codex `Ultrafast` (`gpt-6.2-sol`)** controls. |
| **Notes, tasks and projects** | Dedicated Notes and Tasks workspaces, linked meetings, Markdown, versions and project summaries. Use Tasks → Review for confirmed delays, check-ins, date suggestions and forgotten commitments. Follow up by person in Waiting on. See the [workspace and agent guide](docs/Workspace.md). |
| **⌨️ Hold-to-Talk Dictation** | Hold Right `⌥` anywhere on macOS to speak and paste straight into the front app. On-device by default, optional instant LLM text rewrite, WPM & time-saved stats. |
| **🧰 Mac Productivity** | Clipboard history (`⌥⇧V`), Vision screen OCR (`⌥⇧T`), Emoji viewer (`⌥⇧E`), Stage Manager-aware window snapping & automatic app-window grid tiling (`⌃⌥A`), and a hardware-level **Caps Lock hold macro key** that never toggles capitals by accident. |

---

## Features Explained Simply

### 🎙 Meetings, Audio & Interactive Transcripts

<p align="center">
  <img src="docs/transcript.png" width="760" alt="Grañipa interactive transcript — dual-track waveform player and live word-level highlight">
</p>

- **Bot-free dual-channel recording** — captures your microphone (`64 kbps` mono AAC) and computer audio (`128 kbps` stereo AAC) as two separate tracks via a Core Audio process tap. Works with Zoom, Google Meet, Microsoft Teams, Webex, Slack Huddles, or any app that plays sound. High-sample-rate (`96 kHz`) and multi-channel audio interfaces are normalized automatically.
- **On-device transcription (post-meeting or live)** — by default, Grañipa records with near-zero CPU impact and transcribes both channels right after you click **Stop** using Apple's on-device `SpeechAnalyzer`, showing live `%` progress. Prefer real-time text while talking? Turn on **Live transcription** and optional floating **Live captions** in Settings. Optional **Muse** cloud ASR is available for the *system* channel only — your microphone always stays on-device.
- **Word-by-word echo & speaker-bleed cleanup** — if your speakers bleed into your microphone without headphones, `EchoBleedFilter` compares per-word timestamps across both channels and strips leaked remote speech from your `"Me"` lines automatically (keeping a local backup before rewriting).
- **Smart language detection & 1-click recovery** — pick up to 3 languages (`15+` supported). Grañipa probes active speech across both channels to pick the right language, and if a meeting was ever transcribed in the wrong language, offers a 1-click **Re-transcribe in…** banner.
- **Personal Vocabulary (Glossary)** — add names, acronyms, companies, or domain terms once in *Settings → AI*; Grañipa biases both Apple Speech recognition and every AI prompt with your exact spelling.
- **Offline speaker diarization & persistent Voiceprints** — splits remote participants into `Speaker 1`, `Speaker 2`, etc. locally with CoreML (`FluidAudio`), infers names from context, and **remembers voices across meetings**: rename a speaker once and their local 256-dim voiceprint automatically labels them in future calls.
- **Dual-track waveform player & word-level transcript** — listen to **`Both`** channels synchronized together or isolate **`Mic`** / **`System`** at `1×`, `1.5×`, or `2×`. Consecutive lines by the same speaker are grouped into clean dialogue turns; as audio plays, the **exact spoken word highlights live**, and clicking any word inside a turn jumps playback straight to that word's timestamp.
- **Calendar briefs, Global Tasks & FTS5 search (`⌘K`)** — upcoming Calendar events appear on **Home** with an automatic **Pre-meeting Brief** (the previous summary and open tasks from that recurring series). Filter Home by `All`, `Notes` or `Recordings`. Open the dedicated Tasks workspace for commitments across meetings. Jump straight to any matching transcript line via SQLite FTS5 instant search.

### Following up after a meeting

Open **Tasks → Review** to check overdue commitments, unconfirmed dates and work with no recent update. **Waiting on** groups delegated work by person. A matching statement can take you back to the conversation. Use **My day** to pin today's priorities without changing their deadlines.

Use **Notes** for independent documents and link them to the relevant meetings. In a project, **Activity → New review note** collects open tasks by owner, decisions and recent meeting links. See [commitment review](docs/Workspace.md#commitment-review) for the controls.

### Project organization

**Projects → Organizer** checks completed meetings against existing projects, linked documents and open commitments. Clear matches can be filed automatically. Review ambiguous suggestions, follow the evidence into the transcript, and confirm any completion yourself. Find projects suggests groups of past meetings and notes for you to review before filing. See [the organizer guide](docs/Workspace.md#meeting-organizer).

### ✨ Ask AI (`⌘J`) & Structured AI Notes — Zero API Keys

<p align="center">
  <img src="docs/ask-ai.png" width="760" alt="Grañipa Ask AI studio — inline citations, 1-click deliverables, and Codex Ultrafast controls">
</p>

- **Powered by the subscriptions you already have** — drives `claude` (Claude Code), `codex` (OpenAI Codex), `gemini` (Gemini CLI), or `grok` (Grok CLI) in clean headless mode with low-latency streaming flags (skipping heavy MCP/tool startup so answers begin streaming immediately).
- **Simple `Fast` / `Full` mode or full manual engine control** — out of the box, one chip toggles **`Fast`** (quick targeted answers) vs **`Full`** (deep synthesis). Flip **Manual model, effort & speed** in *Settings → AI* whenever you want inline per-chat selectors for:
  - **Provider & Model** — live-discovered from `grok models` and `~/.codex/models_cache.json` (plus presets and custom model IDs).
  - **Reasoning Effort** — `Low`, `Medium`, `High`, `X-High`, `Max`, and Codex `Ultra`.
  - **Codex `Ultrafast` speed tier** — dedicated `⚡ Ultrafast` (`service_tier="ultrafast"`), `Fast`, or `Standard` selector for **`gpt-6.2-sol`** in both `Ask` and `AI Notes`.
  - **Transcript Scope (`Full` vs `Part`)** — choose whether to send the complete verbatim transcript or relevant keyword-ranked excerpts.
- **Full context for 1–6 hour meetings** — in `Full` mode, single-meeting `Ask` sends the **entire verbatim transcript** (up to `400,000` characters ≈ **6.5 hours** of speech) together with the meeting's Summary, AI Notes, manual notes, Action Items, and prior Q&A turns — ideal for drafting comprehensive documents, grant proposals, or technical specs from long sessions.
- **Cross-meeting `Ask AI` (`⌘J`) + `+ Meetings` pinning** — query across your whole archive or active folder (up to 20 FTS5-ranked meetings automatically), or click **`+ Meetings`** to pin exact meetings and analyze their full transcripts together with clickable `[#1 12:34]` citations that jump straight to that moment.
- **Persisted conversation history** — every single-meeting and cross-meeting chat thread is saved locally in SQLite so you can revisit, continue, or search past Q&A anytime.
- **1-click deliverables from any answer** — every `Ask` response includes one-click actions to **Add to Notes** (or **Save as Note** from `⌘J`), **Save `.md`** as a Markdown file, or **`+N tasks`** to extract checklist items (including assignee names) straight into the meeting's **Action Items**.
- **AI Notes & customizable Templates** — generates a title, executive summary, structured notes (written naturally in second person for your side), action items with owners, and a ready-to-send first-person follow-up email. Switch templates (`General`, `1:1`, `Standup`, `Sales`, or custom) or regenerate with a specific provider/model/`Ultrafast` in one click.

### 📤 Exports & Disk Control

- **Export anywhere** — one-click **Copy for Slack** (`mrkdwn`) and **Copy for Notion** (callout header + to-do blocks), plus file exports for **Markdown (`.md`)**, **SubRip (`.srt`)**, **WebVTT (`.vtt`)**, and mixed two-channel **`.m4a` audio**.
- **Selective audio cleanup** — *Settings → General* displays how much disk space saved `.m4a` recordings use and lets you purge audio older than **30 days**, **90 days**, or **All** in one click while keeping every transcript, summary, action item, and note safe.

### ⌨️ Hold-to-Talk Dictation

- **Hold to talk anywhere** — hold Right `⌥` (configurable), speak, and release to paste directly into the active app. A quick tap toggles hands-free listening (with a forgiving 1.5s silent-tap window); `Esc` cancels.
- **On-device & private** — runs on Apple `SpeechAnalyzer` locally, with optional instant text cleanup/rewrite via SpaceXAI or any custom OpenAI-compatible URL (Ollama, vLLM, local server). Dictation history (`⌥⇧H`) tracks WPM, word counts, apps, and typing time saved.

### 🧰 Built-in Mac Productivity

- **Caps Lock hold-to-chord macro key** — turn Caps Lock (or Right Shift) into a conflict-free hyper/macro key. Grañipa remaps Caps Lock at the HID level while running so holding Caps Lock + key triggers shortcuts cleanly **without toggling uppercase letters**, restoring normal Caps Lock behavior on quit.
- **Clipboard history (`⌥⇧V`)** — instant local floating panel with search, type filters, image previews, source app badges, and direct paste. Respects password-manager confidential markers.
- **Logitech mouse and keyboard (optional)** — Settings → Extras → Mouse controls an MX Master 3S and an MX Keys Mini over Bluetooth without Logi Options+: buttons, gestures, thumb wheel, actions ring, pointer speed and wheel direction, with different buttons per app. Needs Accessibility and Input Monitoring. Protocol details come from [OpenLogi](https://github.com/AprilNEA/OpenLogi).
- **Screen OCR (`⌥⇧T`)** — drag to select any region on screen and copy recognized text straight to your clipboard via Apple Vision.
- **Emoji & Symbols (`⌥⇧E`)** — quick trigger for the native macOS character viewer.
- **Stage Manager-aware window management** — snap windows to halves, quarters, or thirds (smartly filling remaining space when a window is already parked on one side), or press `⌃⌥A` to **tile all windows of the frontmost app into an automatic grid** (`2×2`, `3×2`, `4×2`) without covering Stage Manager.

### 🔌 Local REST API, MCP & Signed Webhooks

- **[Workspace agents](docs/Workspace.md)** — an optional separate token grants read-only or read/write access to notes, tasks, projects and meetings. MCP and REST share one catalog. Both are off by default.

- **Local REST API** — opt-in localhost server (`127.0.0.1:7799`) with bearer-token auth to list meetings, read transcripts/notes, filter by folder, or trigger AI enhancement from your own scripts and agents.
- **Signed Webhooks** — HMAC-SHA256-signed `POST` events on `meeting.started`, `meeting.completed` (with full transcript), and `notes.enhanced`, backed by a persisted retry queue with exponential backoff.

---

## Shortcuts

| Shortcut | Action |
|---|---|
| `⌘K` | Instant full-text search across titles, notes & transcripts |
| `⇧⌘N` | Create a task in Tasks |
| `⌘N` | Create a note in Notes |
| `⌘F` | Search the current task or note list |
| `⌘J` | Open cross-meeting **Ask AI** studio |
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

## Requirements

- **macOS 26+** on **Apple Silicon**.
- Xcode 26 toolchain (only if building from source).
- Optional — at least one AI CLI installed and signed in for `AI Notes` and `Ask AI` (recording, transcription, speaker separation, dictation, and utilities all work offline without any CLI):
  - [Claude Code](https://docs.anthropic.com/claude-code) (`claude`)
  - OpenAI Codex (`codex`)
  - Gemini CLI (`gemini`)
  - Grok CLI (`grok`)

## Install & Updates

### Download (recommended)

1. Download **`Granipa-v2.1.0.zip`** from **[the 2.1.0 release](../../releases/tag/v2.1.0)**.
2. Unzip and drag **Grañipa.app** into `/Applications`.
3. The public package is signed and notarized. To check for updates, choose **Check for Updates…** from the menu bar.

### Build from source

```sh
git clone https://github.com/Zertyn-Enterprises/granipa.git
cd granipa
swift build
swift test --no-parallel
```

Maintainers can create a signed app bundle with the following commands.

```sh
./Scripts/bundle.sh release
open "build/Grañipa.app"
```

`Scripts/bundle.sh` requires a Developer ID Application certificate for team `R4V252C833` in both configurations. Set `CODESIGN_ID` to an eligible identity name or hash to select it explicitly. The script stops if the certificate is unavailable. See [signing and release instructions](docs/RELEASING.md).

### First-run permissions

| Permission | Why it's needed | When requested |
|---|---|---|
| Microphone | Capture your voice in meetings & dictation | First recording / dictation |
| System Audio Recording | Capture remote participants' audio | First recording |
| Calendars | Upcoming meetings & pre-meeting briefs on Home | Launch |
| Notifications | "Meeting detected — start recording?" prompt | Launch |
| Screen Recording | Screen text OCR (`⌥⇧T`) | First OCR capture |
| Accessibility | Auto-paste dictation/clipboard & window tiling | First use |

On your first recording per language, macOS downloads the Apple on-device speech model once. FluidAudio downloads its speaker models on first use and then runs locally.

---

## Local REST API & Webhooks

For agent access use [the workspace guide](docs/Workspace.md). The examples below use the original meeting API and its own token.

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


Verify HMAC-SHA256 webhook signatures just like GitHub webhooks:

```python
import hashlib, hmac

expected = "sha256=" + hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()
valid = hmac.compare_digest(expected, request.headers["X-Granipa-Signature"])
```

---

## Privacy

- The library, transcripts, notes and recordings live in `~/Library/Application Support/Granipa/`. The agent token is stored separately in Keychain.
- The meeting organizer, date hints, inactivity review and optional related search run locally. Local agents you authorize can access workspace content within the permissions you grant.
- AI notes, Ask and speaker naming can send meeting text to the configured provider. Enabled webhooks send event data to the configured URLs.
- The optional Muse meeting engine receives system audio. Choosing Muse separately for dictation sends dictation audio. Optional dictation rewriting sends text to the configured endpoint.
- Sparkle can check GitHub Releases for updates.

## Development

```sh
swift build                          # compile
swift test --no-parallel             # full Swift Testing suite (storage, ASR, Ask, playback, API…)
python3 Tests/Shell/test_bundle_signing.py
./Scripts/bundle.sh                  # build signed build/Grañipa.app
```

Architecture guide: [AGENTS.md](AGENTS.md) · Current product state: [CONTEXT.md](CONTEXT.md) · Release history: [CHANGELOG.md](CHANGELOG.md) · Contributions: [CONTRIBUTING.md](CONTRIBUTING.md).

## Roadmap

- **`⌥Space` command palette** — search meetings, ask AI, paste clipboard items, and trigger actions from one global launcher.
- **Light & auto appearance theme** alongside the default matte dark shell.
- **Expanded audio language auto-ID** beyond 3 simultaneous probe locales.
- **Windows support** — [vote and discuss in #11](../../issues/11).

## FAQ

**The transcript is empty, or only my microphone is transcribed.**
Make sure **System Audio Recording** is enabled in *System Settings → Privacy & Security → Screen & System Audio Recording*, then start a new recording. If permissions got stale after changing signing certificates, reset audio capture permissions with `tccutil reset AudioCapture com.zertyn.granipa` and record once to re-grant.

**How do I connect Claude, ChatGPT/Codex, Gemini, or Grok? Do I need an API key?**
No API keys needed. Install the official CLI for the subscription you already have (`claude`, `codex`, `gemini`, or `grok`), run it once in Terminal to sign in via your browser, and check *Settings → AI* — Grañipa detects it automatically and provides a one-click **Test** button.

**"Enhancement failed" or AI Notes takes too long.**
Check *Settings → AI* to confirm your selected CLI is signed in. You can cancel or re-run enhancement anytime, or enable **Manual model, effort & speed** in *Settings → AI* to pick a faster model or **`Ultrafast`** on Codex `gpt-6.2-sol`.

**How do updates work?**
Installed builds check GitHub Releases automatically via Sparkle (*Menu Bar → Check for Updates…* → *Install and Relaunch*). Your database and recordings live in `~/Library/Application Support/Granipa/`, so updates never touch your data.

## Acknowledgments

- [GRDB.swift](https://github.com/groue/GRDB.swift) (MIT) — SQLite WAL & FTS5 persistence.
- [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache-2.0) — offline CoreML speaker diarization & embeddings (derived from [pyannote](https://github.com/pyannote/pyannote-audio), CC-BY-4.0).
- [Sparkle](https://sparkle-project.org) (MIT) — signed macOS software updates.
- [AudioCap](https://github.com/insidegui/AudioCap) & Apple's Core Audio process-tap sample — system audio capture reference.

Granola, Raycast, Rectangle, TextSniper, and all other product names mentioned are trademarks of their respective owners. Grañipa is an independent open-source project, not affiliated with or endorsed by any of them.

## License

[MIT](LICENSE)
