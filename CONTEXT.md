# CONTEXT — Grañipa

Product state. Agent rules live in `AGENTS.md` (`CLAUDE.md` is a symlink to it).

## What it is

Native macOS 26+ (Apple Silicon) meeting recorder and notes app. No bot joins
the call. Captures microphone (64 kbps mono AAC) and system audio (128 kbps
stereo AAC), transcribes on device after Stop (live ASR opt-in), diarizes
remote speakers offline with FluidAudio, and writes structured AI notes and
answers Q&A ("Ask") via your existing local CLI subscriptions (`claude`,
`codex`, `gemini`, `grok` — no API keys). Also includes hold-to-talk dictation,
clipboard history, OCR text capture, emoji picker trigger, and window snapping.

Local by default. Optional cloud: Muse (system-channel ASR or opt-in dictation),
dictation text rewrite (SpaceXAI or a custom OpenAI-compatible URL).

Bundle id `com.zertyn.granipa`. Data: `~/Library/Application Support/Granipa/`.

## Stack

Swift 6 · SwiftUI · SwiftPM (no Xcode project) · GRDB (SQLite WAL + FTS5) ·
FluidAudio 0.15.2 · Sparkle 2.7+ · single executable target `Granipa` bundled
and Developer ID signed (`R4V252C833`) by `Scripts/bundle.sh` into
`build/Grañipa.app`.

## Current state (2026-12-08, `main`)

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
  `Re-transcribe in…`, streamlined playback waveform bar, and tabs: `Overview`,
  `AI Notes`, `Transcript` (grouped consecutive speaker turns, 1-click speaker
  rename enrolling persistent voiceprints, search highlighting, language-mismatch
  1-click recovery banner), `Action Items`, **live streaming `Ask`** (`Fast`/`Full`
  mode, low-latency CLI flags skipping MCP/tools/session writes with automatic
  fallback, keyword-ranked context slices, elapsed timer, inline clickable
  `[MM:SS]`/`[#1 MM:SS]` citations, copy, regenerate), and `Notes`. Exports:
  Markdown, `.srt`, `.vtt`, mixed `.m4a` audio (`AVMutableComposition`), plus
  one-click copy formatted for Slack and Notion.
- **Database & Storage:** Append-only migrations `v1..v12`:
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
- **Audio & Transcription:**
  - Multi-channel / 96 kHz mic inputs downmixed and sample-rate normalized
    cleanly without CoreAudio `'fmt?'` failures.
  - Dual-channel voice-activity language probe (`0.012` RMS / `0.003` fallback)
    plus one-shot mismatch recovery in `FileMeetingTranscriber`.
  - Real per-channel transcription progress (`%`) surfaced in Overview,
    Transcript, Sidebar, and Recording HUD.
  - Shared personal `Glossary` vocabulary passed to both `Speech.AnalysisContext`
    and LLM prompts.
  - FluidAudio speaker IDs normalized (`"S1"` → `"1"` → `Speaker 1`).
- **Removed:** Legacy `Battery` charge limiter and `GranipaBatteryHelper`
  privileged daemon removed (macOS 26 provides native battery charge limiting).

## Verification

- `swift test --no-parallel`: 485 tests in 77 suites (all passing; live TCP,
  pasteboard, and AVFoundation playback suites require host access).
- `python3 Tests/Shell/test_bundle_signing.py`: 16/16 passing.
- `./Scripts/bundle.sh release` + `codesign --verify --deep --strict build/Grañipa.app`.

## Pending / Open items

- Decide whether to keep or remove `Window snapping` and `Emoji` utilities.
- Refresh `docs/home.png` screenshot to match the current UI.
- Push commits / publish updated Sparkle release when ready (human action).
