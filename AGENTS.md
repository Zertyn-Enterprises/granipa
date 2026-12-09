# Grañipa — agent notes

Native macOS (26+) SwiftUI meeting recorder/transcriber. SPM executable target
`Granipa` (plus the no-op transitional stub `GranipaBatteryHelper` so
`LegacyBatteryHelper` can unregister daemons left by earlier builds), bundled
into `build/Grañipa.app` by `Scripts/bundle.sh`. No Xcode project. Product
state: `CONTEXT.md`.

## Commands

- Build: `swift build`
- Tests: `swift test --no-parallel` (swift-testing, includes live TCP, pasteboard, and AVFoundation playback tests)
- Bundle signing tests: `python3 Tests/Shell/test_bundle_signing.py`
- App bundle: `./Scripts/bundle.sh [release]`

## Architecture (Sources/Granipa/)

- `Audio/` — `SystemAudioTap` (Core Audio process tap of all system output),
  `MicRecorder` (AVAudioEngine + optional voice-processing AEC), `RecordingSession`
  (writes m4a per channel — mic 64 kbps mono AAC, system 128 kbps stereo AAC;
  normalizes >2ch/96 kHz inputs cleanly; pads system-channel gaps with silence so
  file time == meeting time; bounded `AudioChunk` AsyncStreams).
- `Transcription/` — by default `FileMeetingTranscriber` transcribes recorded
  files after Stop, one `SpeechAnalyzer` at a time (mic="Me", system="Them"),
  with dual-channel voice-activity language probing, one-shot language mismatch
  auto-recovery (`LanguageDetection.detectedMismatchLocale`), per-channel
  progress reporting, and `Speech.AnalysisContext` glossary biasing. Live ASR
  during Record is opt-in (`liveMeetingASR`, `MeetingASRPolicy`).
- `Dictation/` — hold-to-talk overlay (`DictationOverlayController` tracks
  `isHosted` explicitly so `NSHostingView` mounts reliably). Mic ASR is Apple
  on-device by default. Optional text rewrite via SpaceXAI (`api.x.ai`) or a
  custom OpenAI-compatible URL. Muse on dictation is opt-in.
- Meetings: mic channel always Apple; system channel can be Apple or Muse
  (computer audio only). Muse diarization skips FluidAudio for that meeting.
- `Diarization/` — `SpeakerMapping`, `VoiceprintStore` (`vDSP` cosine-similarity
  voiceprint matching, conservative `0.72` threshold, greedy 1-to-1 assignment,
  running-mean re-enrollment on manual rename or LLM naming), and
  `DiarizationService` via FluidAudio 0.15.2 (`.maskSimilarity(threshold: 0.95)`,
  reusing `DiarizationResult.speakerDatabase`, speaker ID normalization `"S1"` → `"1"`).
  Offline, post-meeting, system channel only.
- `LLM/` — subprocess adapters for claude/codex/gemini/grok CLIs (subscription
  auth, `--prompt-file` for grok, stdin for others, cached `checkHealth` probe,
  verified low-latency fast/streaming flags with automatic fallback to base args,
  incremental UTF-8 chunk streaming via `LLMRunner` + `LLMStreamDecoder`).
  `Glossary` stores personal vocabulary terms shared by ASR and prompts.
  `EnhancementService` builds one strict-JSON prompt
  (title/summary/enhanced_notes/action_items/email_draft). `MeetingAskService`
  powers single-meeting and cross-meeting streaming Q&A (`Fast`/`Full` modes,
  keyword/FTS5 relevance selection, inline clickable `granipa-cite://` links and
  `[MM:SS]` / `[#1 MM:SS]` chips via `CitationParser`).
- `Export/` — `MeetingExporter` (Markdown, `.srt`, `.vtt`, Slack `mrkdwn`,
  Notion callout Markdown, single-channel APFS copy or two-channel
  `AVMutableComposition` `.m4a` mix, and shared `copyToPasteboard(_:toast:)`).
- `API/` — hand-rolled HTTP server on NWListener (localhost + bearer token),
  `APIRouter` is pure and unit-tested; HMAC-signed webhooks with a persisted
  retry queue.
- `Calendar/`, `Detection/` — EventKit upcoming meetings + `PreMeetingBrief`
  recurring-series matching for `HeroEventCard`; CoreAudio process list polling
  to detect meeting apps using the mic.
- `Storage/` — `AppDatabase.swift` (GRDB `DatabasePool` WAL, append-only
  migrations `v1..v12`: `v9-transcript-word-timings` adding `transcriptSegment.words`,
  `v9-perf-indexes`, `v10-fts5-search`, `v11-voiceprints` for `speakerVoiceprint`
  and `meetingSpeakerEmbedding`, `v12-ask-history` for `askThread` and
  `askMessage` persisted Q&A history; optimistic `replaceSegments(_:with:)`) and
  `AudioStorage.swift` (disk usage inspection + selective `.m4a` purge preserving
  transcripts/notes).
- `AppState.swift` — MainActor orchestrator: recording, meeting list, search/Ask
  transcript jumps (`TranscriptJump`), AI CLI auth status, sequential batch
  enhancement, and thin entry points forwarding to `MeetingProcessor.swift`,
  which runs one job at a time: transcript (with live `%` progress and per-word
  timings via `TranscriptWords`) -> speaker-bleed cleanup (`EchoBleedFilter`,
  backed up to `transcript-backups/`) -> diarize -> enhance -> ready + webhooks.
- `UI/` — minimal matte monochrome shell (`Theme` + shared `Components.swift`:
  `ThinProgressBar`, `InlineNoticeBanner`, `IconActionButton`, `DropdownMenuChip`,
  `SearchFieldBar`, `StatefulCopyButton`, `ThinkingShimmer`, `UnderlinedTabStrip`,
  `HoverTimestampSwap`, `PulsingDot`, `PixelGridLoader`, `AgentLoadingState`,
  `ElapsedClockText`, `AnimatedStatusBadge`, `FloatingPanelController`,
  `StatusOverlayHost`, `TaskSupport`): `MainWindow`, `HomeView` (`All` / `Notes` /
  `Recordings` / `Tasks` filters + expandable pre-meeting briefs + streaming
  cross-meeting `Ask` sheet + pending-enhance bar), Dictation library,
  `MeetingDetailView` (dual-track `Both`/`Mic`/`System` waveform playback,
  `Overview`, `AI Notes`, `Transcript` with grouped speaker turns & 1-click
  rename + voiceprint enrollment, `Action Items`, streaming `Ask` with persisted
  history, `Notes`, export menus, language picker & mismatch recovery),
  responsive custom in-app `SettingsView`. Sidebar destinations remain `Home`
  and `Dictation` only.
- `System/` — hotkeys/macro key (`CapsLockRemap` HID F18 remap so Caps Lock
  works on hold without toggling capitals, `HyperKeyMonitor`, `ShortcutHub`),
  Sparkle, permission health, window manager (snapping + Stage Manager-aware
  app-window grid tiling). Battery control was removed (macOS 27 blocks SMC
  charge keys and macOS includes native charge limiting); `LegacyBatteryHelper`
  unregisters older root daemons using the bundled plist and no-op
  `GranipaBatteryHelper` stub.
- `Fixture/` — DEBUG-only `--v2-fixture`. Refuses to open the production DB.

## Conventions

- Swift 6 strict concurrency; no `@preconcurrency` escapes — fix captures with
  Sendable boxes where AVFoundation callbacks require it.
- Timestamps are meeting-relative seconds everywhere (transcript, diarization, API).
- Migrations are append-only; never reorder.
- TCC pitfalls: ad-hoc signing resets audio grants per rebuild; `UNUserNotificationCenter`
  crashes outside a real .app bundle (guarded in `NotificationManager.isAvailable`).
- macOS 26 menu `.tint` bleed: apply `.neutralBorderlessMenu()` / `.toolbarControl()`
  on borderless menus so controls remain neutral.
