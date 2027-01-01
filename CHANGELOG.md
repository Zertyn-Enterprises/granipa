# Changelog

All notable user-facing changes to **Grañipa** are documented here.

---

## 2.4.0 (build 14)

### What's new since 2.1.0

- **Grañipa stays open when you stop recording.** Fixed a crash on macOS 27
  that could occur when you clicked **Stop**, even with the main window closed.
- **See just the work still open at the end of the meeting.** AI Notes filters
  out finished work and status updates. **For me** lists your tasks, **Waiting on**
  groups other people's commitments by person, and **To sort** collects decisions
  like who owns a task. If someone mentioned a day, you can accept the suggested
  due date or leave it blank. Finished tasks stay under **Filter → Show completed tasks**.
- **Hear your own voice on playback.** If the microphone recorded you too
  quietly, Grañipa raises your voice without changing the original recording.
- **Keep other people's words out of your lines.** When their voices come
  through your speakers and back into the mic, Grañipa checks the sound of
  both tracks as well as the words and their timing to remove echoes from
  **Me** in the transcript.
- **See who said what.** The transcript can split a line when the speaker
  changes. It shows names for people it recognizes and leaves uncertain
  speech without a person's name.

### Around the app

- **Today** brings together your next meeting, your tasks, people you're
  waiting on and recent meetings. Open a meeting for its summary, tasks,
  notes and follow-up draft. Use **Ask AI** there or press ⌘J to ask across meetings.
- In **Tasks**, use **Select** to complete, assign or delete several tasks
  at once. You can undo the change. Regenerating notes respects deleted tasks.
- Write Markdown in **Notes**, save versions and link notes to meetings.
  **Projects** brings the related notes, meetings and open tasks together.
  You can review suggested project groups and give local agents access
  through REST and MCP.
- The recording panel shows audio activity and capture warnings. If AI
  notes fail, the message explains what to check next.
- **Logitech mouse and keyboard control is off by default.** To customize an
  MX Master 3S or MX Keys Mini, go to **Settings → Extras → Mouse**.

## [2.1.0] — 2026-12-09

`v2.1.0` transforms Grañipa into a complete local meeting intelligence studio — introducing **Ask AI (`⌘J`)** with full multi-hour context and manual meeting pinning, granular **Model / Effort / Codex `Ultrafast`** controls, **persistent speaker Voiceprints**, **word-level echo-bleed cleanup & interactive playback**, a refined **matte monochrome UI**, and **HID Caps Lock hold-to-chord shortcuts**.

### ✨ Ask AI Studio (`⌘J` & Per-Meeting)

- **Chat with any meeting or your entire archive (`⌘J`)** — live token-by-token streaming answers grounded in your transcripts, summaries, notes, and action items, powered by your existing `claude`, `codex`, `gemini`, or `grok` CLI login (zero API keys).
- **Full 6.5-hour meeting context** — `Full` mode sends the complete verbatim transcript (up to `400,000` characters) together with Summary, AI Notes, manual notes, Action Items, and up to 6 prior conversation turns so long sessions never lose detail.
- **Manual `+ Meetings` pinning in `Ask AI`** — pick specific meetings in `⌘J` to analyze their complete transcripts together (`400k` char budget) instead of relying only on automatic FTS5 search.
- **Persisted conversation history** — every single-meeting and cross-meeting chat thread is stored locally in SQLite (`v12-ask-history`) with a collapsible searchable history rail.
- **Clickable timestamp & cross-meeting citations** — inline `[12:34]` and `[#1 12:34]` chips jump straight to the cited meeting and exact audio timestamp.
- **1-click deliverables from any answer** — turn responses directly into action with **Add to Notes** / **Save as Note**, **Save `.md`** Markdown export, and **`+N tasks`** (automatically extracting checklists, bullets, and assignees into Action Items).

### ⚡ AI Engine Controls & AI Notes

- **Simple `Fast` / `Full` by default, optional manual controls** — enable **Manual model, effort & speed** in *Settings → AI* to choose exact models, reasoning effort (`Low` → `Max` / `Ultra`), and `Full` vs `Part` transcript scope per chat or globally.
- **Codex `Ultrafast` mode for `gpt-6.2-sol`** — dedicated `⚡ Speed` selector (`Default`, `Standard`, `Fast`, `Ultrafast` via `service_tier="ultrafast"`) and `Max`/`Ultra` effort support for OpenAI Codex `gpt-6.2-sol`.
- **Live model discovery** — automatically lists models from `grok models` and `~/.codex/models_cache.json` alongside curated presets and custom model IDs.
- **Low-latency headless CLI execution** — strips MCP/tool/session startup overhead (`--tools ""`, `--no-session-persistence`, ephemeral Codex exec) with automatic fallback to base flags.
- **Inline AI Notes template & model regeneration** — `AI Notes` inherits your configured model, effort, and Codex `Ultrafast` tier, lets you switch templates (`General`, `1:1`, `Standup`, `Sales`, custom) inline, and offers one-click regeneration with any provider or model.
- **Personal Vocabulary (Glossary)** — shared custom terms in *Settings → AI* bias both Apple on-device Speech recognition (`Speech.AnalysisContext`) and every AI Notes / Ask prompt.

### 🎙 Audio, Transcription, Voiceprints & Playback

- **Word-by-word echo & speaker-bleed filter (`EchoBleedFilter`)** — uses per-word recognizer timings (`v9-transcript-word-timings`) to remove system-speaker bleed from your microphone transcript while saving pre-filter backups in `transcript-backups/`.
- **Persistent Speaker Voiceprints (`v11-voiceprints`)** — renaming a speaker enrolls their local 256-dim `FluidAudio` voice embedding (`vDSP` cosine matching) so returning teammates are named automatically in future meetings.
- **Dual-track `Both` / `Mic` / `System` waveform player** — synchronized two-channel playback (`PlaybackClock`) with coalesced scrubbing and non-wrapping timestamps on `>1h` recordings.
- **Word-level live highlight & click-to-jump in `Transcript`** — highlights the active spoken word smoothly during audio playback (isolated to the active row for 60fps scrolling) and lets you click any word inside a turn to seek straight to that word.
- **Post-meeting transcription progress & language mismatch recovery** — live `%` progress across Overview, Transcript, Sidebar, and Recording HUD; dual-channel voice-activity language probing; and a 1-click **Re-transcribe in…** banner when a language mismatch is detected.
- **High-sample-rate & multi-channel mic resilience** — cleanly downmixes and normalizes `>2ch` / `96 kHz` inputs without CoreAudio format errors.

### 🖥 UI, Exports & Mac Productivity

- **Refined matte monochrome interface** — cohesive dark surface hierarchy, tactile spring/easing micro-interactions respecting macOS *Reduce Motion*, zero hover layout shift on meeting rows, grouped speaker turns in Transcript, and responsive custom Settings panes.
- **Pre-meeting Calendar Briefs & Global `Tasks` view** — `Home` surfaces the previous summary and checkable open tasks for upcoming recurring meetings, plus `All` / `Notes` / `Recordings` / `Tasks` filters and SQLite FTS5 search (`⌘K`, `v10-fts5-search`) with highlighted transcript snippets.
- **Slack, Notion, Subtitle & Mixed Audio exports** — 1-click **Copy for Slack**, **Copy for Notion**, `.md`, `.srt`, `.vtt`, and mixed two-channel `.m4a` export.
- **Audio Disk Manager** — inspect `.m4a` disk usage in *Settings → General* and purge audio older than 30 days, 90 days, or all while keeping transcripts and notes intact.
- **HID Caps Lock hold-to-chord macro key** — remaps Caps Lock to `F18` at the HID level while active so holding Caps Lock triggers global shortcuts without toggling uppercase letters.
- **Stage Manager-aware app-window grid tiling (`⌃⌥A`)** — tiles all windows of the frontmost app into an automatic `2×2` / `3×2` / `4×2` grid alongside smart half/quarter/third snapping.
- **Forgiving dictation tap & dismissible error HUD** — slow silent taps (`< 1.5s`) keep listening in hands-free mode instead of aborting; retryable dictation error overlays can be dismissed directly.

### 🛠 Fixes & Cleanup

- Fixed an AppKit re-entrant constraint crash (`_postWindowNeedsUpdateConstraints` in `NSHostingView`) on fixed-size floating overlays by disabling dynamic window-sizing options (`sizingOptions = []`) and guarding Recording HUD visibility strictly to active recordings.
- Removed legacy battery charge-limit UI and privileged helper (superseded by native macOS charge management and macOS 27 SMC restrictions); `LegacyBatteryHelper` automatically unregisters any older root daemon left by `2.0.0` / `2.0.1`.

---

## [2.0.0] — 2026-11-11

- Redesigned two-destination (`Home` and `Dictation`) native macOS 26 workspace.
- Post-meeting on-device `FileMeetingTranscriber` pipeline (`SpeechAnalyzer`) with optional live ASR and optional Muse computer-audio engine.
- Offline CoreML speaker diarization via `FluidAudio` on the system channel.
- Hold-to-talk global dictation with optional LLM text rewrite and dictation analytics.
- Built-in clipboard history (`⌥⇧V`), Vision screen OCR (`⌥⇧T`), Emoji trigger (`⌥⇧E`), window snapping, local REST API (`127.0.0.1:7799`), and HMAC-signed webhooks.

---

## [1.0.0 – 1.0.4] — 2026-06 to 2026-09

- Initial public notarized releases of Grañipa for macOS 26 (Apple Silicon) with dual-channel Core Audio process-tap recording, live transcription, CLI-powered AI notes, templates, folders, Calendar integration, and Sparkle auto-updates.
