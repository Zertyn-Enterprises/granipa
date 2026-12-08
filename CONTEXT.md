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

- **Shell & UI:** Restrained matte monochrome dark UI (`Theme.swift`, SF Pro
  throughout, accent `#F05423` reserved for primary actions/tabs/playback).
  Sidebar shows `Home` and `Dictation` only, plus folders and embedded Settings.
  All 7 Settings panes use shared responsive custom primitives (`SettingsView.swift`).
- **Home:** `All`, `Notes`, `Recordings`, and global `Tasks` filter (open action
  items grouped by meeting, toggleable inline). Includes cross-meeting `Ask`
  sheet, FTS5 search with transcript snippets & jump-to-line, early AI provider
  auth warning, and sequential batch enhancement for pending recordings.
- **Meeting Detail:** Compact header with inline language menu & `Re-transcribe in…`,
  streamlined playback waveform bar, and tabs: `Overview`, `AI Notes`, `Transcript`
  (grouped consecutive speaker turns, 1-click speaker rename, search highlighting,
  language-mismatch 1-click recovery banner), `Action Items`, `Ask` (clickable
  `[MM:SS]` citations), and `Notes`.
- **Database:** Append-only migrations `v1..v10`:
  - `v9-perf-indexes` — 8 query indexes across meetings, segments, webhooks,
    dictation, and clipboard.
  - `v10-fts5-search` — `meeting_fts` and `segment_fts` virtual tables
    (`unicode61 remove_diacritics 2`) with maintenance triggers and cascade cleanup.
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

- `swift test --no-parallel`: 476 tests in 77 suites (all passing; live TCP,
  pasteboard, and AVFoundation playback suites require host access).
- `python3 Tests/Shell/test_bundle_signing.py`: 16/16 passing.
- `./Scripts/bundle.sh release` + `codesign --verify --deep --strict build/Grañipa.app`.

## Pending / Open items

- Decide whether to keep or remove `Window snapping` and `Emoji` utilities.
- Refresh `docs/home.png` screenshot to match the current UI.
- Push commits / publish updated Sparkle release when ready (human action).
