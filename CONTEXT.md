# CONTEXT — Grañipa

Product state. Agent rules live in `AGENTS.md` (`CLAUDE.md` is a symlink to it).

## What it is

Native macOS 26+ (Apple Silicon) meeting recorder and notes app. No bot joins
the call. Captures microphone (64 kbps mono AAC) and system audio (128 kbps
stereo AAC), transcribes on device after Stop (live ASR opt-in), removes
mic/system echo bleed word-by-word (`EchoBleedFilter`), diarizes remote speakers
offline with FluidAudio, and writes structured AI notes and answers Q&A ("Ask")
via your existing local CLI subscriptions (`claude`, `codex`, `gemini`, `grok` —
no API keys). Also includes hold-to-talk dictation, clipboard history, OCR text
capture, emoji picker trigger, window snapping, and app-window grid tiling.

Local by default. Optional cloud: Muse (system-channel ASR or opt-in dictation),
dictation text rewrite (SpaceXAI or a custom OpenAI-compatible URL).

Bundle id `com.zertyn.granipa`. Data: `~/Library/Application Support/Granipa/`.

## Stack

Swift 6 · SwiftUI · SwiftPM (no Xcode project) · GRDB (SQLite WAL + FTS5) ·
FluidAudio 0.15.2 · Sparkle 2.7+ · executable target `Granipa` plus the no-op
transitional stub `GranipaBatteryHelper`, bundled and Developer ID signed
(`R4V252C833`) by `Scripts/bundle.sh` into `build/Grañipa.app`.

## Current state (2026-12-09, `v2.1.0` / build `9`, `main`)

- **Shell & UI:** Restrained matte monochrome dark UI (`Theme.swift` + shared
  `Components.swift` with tactile spring/easing physics inspired by `zertyn-ui`,
  gated on `accessibilityReduceMotion`, SF Pro throughout, accent `#F05423`
  reserved for primary actions/tabs/playback). Unified `FloatingPanelController`,
  `StatusOverlayHost`, `MeetingRowShell`, `UnderlinedTabStrip`, `ThinProgressBar`,
  `InlineNoticeBanner`, `SearchFieldBar`, `IconActionButton`, `StatefulCopyButton`,
  and `ThinkingShimmer`. Sidebar shows `Home` and `Dictation` only, plus folders
  and embedded Settings. All 7 Settings panes use shared responsive custom
  primitives (`SettingsView.swift`).
- **Home:** `All`, `Notes`, `Recordings`, and global `Tasks` filter (open action
  items grouped by meeting, toggleable inline). Includes automatic expandable
  **pre-meeting briefs** on `HeroEventCard` (matches recurring prior meeting
  summary + inline checkable open tasks), streaming FTS5-ranked cross-meeting
  `Ask` sheet, FTS5 search with transcript snippets & jump-to-line, early AI
  provider auth warning, and sequential batch enhancement for pending recordings.
- **Meeting Detail & Export:** Compact header with inline language menu &
  `Re-transcribe in…`, dual-track `Both` / `Mic` / `System` waveform playback
  bar (synchronized `AVAudioPlayer` tracks via `PlaybackClock`), and tabs:
  `Overview`, `AI Notes` (second-person perspective for `"Me"`, first-person
  `email_draft`, inherits manual Model/Effort/Codex `Ultrafast`, inline template
  picker + one-shot provider/model regeneration; re-enhance runs speaker-bleed
  cleanup first), `Transcript`
  (grouped consecutive speaker turns, live word-by-word playback highlight on
  the active row + 1-click word seek via `TranscriptWordLayout`, 1-click speaker
  rename enrolling persistent voiceprints, search highlighting, language-mismatch
  1-click recovery banner, auto-reloads on `transcriptRevisions`), `Action Items`,
  **live streaming `Ask`** with persisted multi-turn history sidebar (`Fast`/
  `Full` simple toggle by default, plus optional `Settings → AI` manual toggle
  exposing per-chat `Model`, `Effort`, Codex `Speed` (`Ultrafast` / `Fast` /
  `Standard` via `service_tier` on `gpt-6.2-sol`), and `Full` / `Part`
  transcript chips with live model discovery for `grok models` and
  `~/.codex/models_cache.json` + custom model IDs; `Full` sends the complete transcript up to `400k` chars
  [~6.5h] with `Summary`, `AI Notes`, manual notes, `Action Items`, and 6 prior
  turns; cross-meeting `Ask AI` expands up to 20 meetings / `160k` chars or
  manual `+ Meetings` pinning with `400k` chars;
  low-latency CLI flags skipping MCP/tools/session writes with automatic
  fallback, elapsed timer, inline clickable `[MM:SS]`/`[#1 MM:SS]` citations,
  1-click `Add to Notes`/`Save as Note`, `Save .md`, and `+N tasks` deliverable
  extraction, copy, regenerate), and `Notes`. Exports: Markdown, `.srt`, `.vtt`, mixed `.m4a` audio (`AVMutableComposition`),
  plus one-click copy formatted for Slack and Notion.
- **Database & Storage:** Append-only migrations `v1..v12` (exact order):
  - `v9-transcript-word-timings` — `transcriptSegment.words` JSON per-word
    recognizer timing column (plus optimistic `replaceSegments(_:with:)`).
  - `v9-perf-indexes` — 8 query indexes across meetings, segments, webhooks,
    dictation, and clipboard.
  - `v10-fts5-search` — `meeting_fts` and `segment_fts` virtual tables
    (`unicode61 remove_diacritics 2`) with maintenance triggers and cascade cleanup.
  - `v11-voiceprints` — `speakerVoiceprint` and `meetingSpeakerEmbedding`
    (cascade delete) storing local 256-dim Float32 FluidAudio embeddings matched
    via `vDSP` before calling the LLM; manageable in *Settings → AI*.
  - `v12-ask-history` — `askThread` and `askMessage` persisting single-meeting
    (cascade delete) and cross-meeting multi-turn Ask conversations + citations.
  - *Settings → General → Storage & startup* shows live saved audio disk usage
    with one-click cleanup (`30d` / `90d` / `All`) preserving transcripts & notes.
- **Audio, Transcription & Shortcuts:**
  - Multi-channel / 96 kHz mic inputs downmixed and sample-rate normalized
    cleanly without CoreAudio `'fmt?'` failures; `ChannelFileWriter` guards
    against late tap buffers reopening closed files.
  - `EchoBleedFilter` removes leaked system speech from `"Me"` segments using
    per-word recognizer timings (`TranscriptWords`); pre-rewrite backups live in
    `transcript-backups/` and are deleted with their meeting.
  - Dual-channel voice-activity language probe (`0.012` RMS / `0.003` fallback)
    plus one-shot mismatch recovery in `FileMeetingTranscriber`.
  - Real per-channel transcription progress (`%`) surfaced in Overview,
    Transcript, Sidebar, and Recording HUD (floating HUD only opens while
    actively recording, draggable/closable; `host.sizingOptions = []` on fixed
    overlay panels prevents re-entrant AppKit constraint crashes).
  - Shared personal `Glossary` vocabulary passed to both `Speech.AnalysisContext`
    and LLM prompts; `grok` runs `--prompt-file` with `--tools ""` and low
    reasoning effort in fast mode (180 s enhance timeout, cancelable inline).
  - FluidAudio speaker IDs normalized (`"S1"` → `"1"` → `Speaker 1`).
  - `CapsLockRemap` HID-remaps Caps Lock to F18 while active so hold-to-chord
    macros work without toggling capitals (restored on quit).
  - `DictationTrigger` keeps listening on slow silent taps (`< 1.5 s`);
    retryable dictation error overlays are also dismissible (`DictationOverlayAction`).
  - Stage Manager-aware `tileAppWindows` grid tiling added alongside snapping.
- **Removed:** Battery control removed (macOS 27 blocks SMC charge keys and
  includes native charge limiting). `LegacyBatteryHelper` unregisters any root
  daemon registered by earlier 2.0.0/2.0.1 builds using the bundled plist and
  no-op `GranipaBatteryHelper` stub.

## Verification

- `swift test --no-parallel`: 562 tests in 84 suites (all passing; live TCP,
  pasteboard, and AVFoundation playback suites require host access).
- `python3 Tests/Shell/test_bundle_signing.py`: 18/18 passing.
- `./Scripts/bundle.sh release` + `codesign --verify --deep --strict build/Grañipa.app`.

## Pending / Open items

- Remove the transitional `GranipaBatteryHelper` stub and launchd plist once no
  2.0.0/2.0.1 installs can hold a daemon registration.
- Decide whether to keep or remove `Window snapping` and `Emoji` utilities.
- Refresh `docs/home.png` screenshot to match the current UI.
- Push commits / publish updated Sparkle release when ready (human action).
