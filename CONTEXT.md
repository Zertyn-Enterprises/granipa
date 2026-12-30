# CONTEXT — Grañipa

Product state. Agent rules live in `AGENTS.md` (`CLAUDE.md` is a symlink to it).

## Local test version · 2026-12-13

Grañipa **2.3.0 (13)** is installed in `/Applications/Grañipa.app` for one
week of normal use. The source is on `perf/library-pipeline`. The user
wants to keep this build in place during the trial. No public release,
push, automatic briefing or additional feature work is planned for this period.

- The signed local archive is `build/audit/Granipa-2.3.0-13.zip`. Its
  SHA-256 is `704b0975c30724e747d99ebcff489f1e436f7e4ebb44faf8d508477846c00895`.
  The restored app passed strict signature verification and both executables
  matched the installed binaries. The visual report is
  `build/audit/Granipa-2.3.0.html`. Both files are local and excluded from Git.
- The previous app and a verified pre-install SQLite snapshot are in
  `~/Library/Application Support/Granipa/Backups/before-2.3.0-20261213-055656/`.
  To revert the app, quit while idle and restore the app from
  `Granipa-2.2.2-12.zip`. Keep the current library. Restoring the database
  snapshot would discard work from the trial. Both builds use schema v16.
- After the trial, check real calls with the main window closed, time from
  Stop to ready, both audio channels, and whether notes and tasks survive
  reopening. Physical capture remains unverified. The recording tests used
  synthetic audio and fixed notes. A separate MCP test generated notes with
  Codex from a fictional meeting. Three old recordings already lacked
  one track each before the installation.
- In Tasks, check date suggestions against the source, distinguish check-ins
  from late deliveries and verify that pins and stars survive relaunch.
  Review historical project suggestions before filing any source.

## What it is

Native macOS 26+ (Apple Silicon) meeting recorder and notes app. No bot joins
the call. Captures microphone (64 kbps mono AAC) and system audio (128 kbps
stereo AAC), transcribes on device after Stop (live ASR opt-in), removes
mic/system echo bleed word-by-word (`EchoBleedFilter`), diarizes remote speakers
offline with FluidAudio, and writes structured AI notes and answers Q&A ("Ask")
via your existing local CLI subscriptions (`claude`, `codex`, `gemini`, `grok` —
no API keys). Also includes hold-to-talk dictation, clipboard history, OCR text
capture, emoji picker trigger, window snapping, and app-window grid tiling.
Settings → Extras → Mouse drives an MX Master 3S / MX Keys Mini over Bluetooth.
`LogitechKit` runs in `GranipaLogitechHelper`, a child process that `LogitechService`
starts, so a fault there cannot end a recording; it gives the devices back when
its stdin closes. Mapping lives in `logitech.json` in the data folder.

Local by default. Optional cloud: Muse (system-channel ASR or opt-in dictation),
dictation text rewrite (SpaceXAI or a custom OpenAI-compatible URL).

Bundle id `com.zertyn.granipa`. Data: `~/Library/Application Support/Granipa/`.

## Stack

Swift 6 · SwiftUI · SwiftPM (no Xcode project) · GRDB (SQLite WAL + FTS5) ·
FluidAudio 0.15.2 · Sparkle 2.7+ · executable target `Granipa` plus the no-op
transitional stub `GranipaBatteryHelper`, bundled and Developer ID signed
(`R4V252C833`) by `Scripts/bundle.sh` into `build/Grañipa.app`.

## Local development since v2.1.0

- UI simplification (2026-12-30). It replaces the older notes below on Home
  filters, the Review tab and the six meeting tabs. Sidebar: Today, Tasks,
  Notes, Dictation, Projects. `TaskScope.tabs` lists the visible lists;
  `.review`, `.day` and the other raw values stay because the REST and MCP
  contract depends on them. `TaskBoard` is shared by Today and projects.
  `MeetingSummaryView` holds the whole meeting page. Asking is never the
  default of Return in search, because it sends text to the AI provider.

- Local build 2.3.0 (13) adds Tasks → Review and a Home shortcut for
  confirmed delays, check-ins, possible delivery, date hints, inactivity
  and repeats. Default inactivity window is 7 days. Grouping reminders keeps
  individual deadlines and completion states. The optional JSON fields
  on PlannedTask need no new migration. Existing organizer decisions override
  the in-memory background scan of unreviewed sources.
- Find projects proposes recurring groups of unfiled meetings and notes.
  Selected sources move atomically. Project Activity surfaces explicit
  decisions and can create a linked review note. Markdown note links support
  backlinks. Related results optionally uses local sentence embeddings.
- Agent review decisions require the current meeting and review revisions.
  The Python MCP SDK exercised all 24 operations on synthetic data, including
  enhance_meeting with Codex. See [docs/Workspace.md](docs/Workspace.md).
- After Stop, previously installed speaker models can load alongside Apple
  file transcription when thermal state is nominal and Low Power Mode is off.
  The app also warns about missing tracks.
- Verified 2.3.0 locally on 2026-12-13 with 587 Swift tests in 92 suites,
  18 bundle signing tests and a signed Release installation. Ten tables in
  the installed library matched the pre-install backup. Four 16-second
  synthetic recording runs reached ready and retained both channels,
  transcript, project, notes and tasks on reopen. The two runs after the
  build took 20.46 s and 7.49 s from Stop. Timing remains load-dependent.
- Local build 2.2.2 (12) adds a horizontal recording bar and a 380 pt
  expanded panel with separate audio meters. Dictation uses a 440 × 132 pt
  panel without a shadow or surrounding padding. Native Retina renders
  with simulated input showed zero visible pixels outside the dictation
  card. The recording panel passed 30 simulated processing cycles.
  Two isolated 16-second tests then drove the panel controls and Stop
  without a main window. Synthetic mic and system streams passed through
  AAC recording, Apple transcription, FluidAudio and project filing. Both
  meetings reached ready and retained their notes and tasks after reopening
  SQLite. Notes used a fixed local CLI response. Physical audio capture
  during a live call remains unverified.
- Local build 2.2.1 (11) reads task rows from the current catalog by ID
  after regrouping. Quick actions use the latest planning fields and reject
  a different commitment. Full editor saves and agent revision checks keep
  their original conflict checks. Task and meeting rows label Set date,
  My day and Important, and show both due dates and follow-ups.
  Verified locally on 2026-12-13 with 584 Swift tests across 91 suites,
  18 signing tests, native task renders, and a signed Release installation.
  The recording panel passed 30 simulated processing cycles. A separate
  on-device transcription ran on two synthetic AAC channels after dismissal.
  A live call is still needed for end-to-end confirmation.
- Local build 2.2.0 (10) replaces the recording window with a capture-only
  AppKit panel. It is detached at Stop before the audio files close. The
  progress UI lives in the main window. Eight crash reports from 2.0.1 and
  2.1.0 showed a re-entrant SwiftUI window constraint update. The two latest
  AppKit logs showed a 95 × 83 window resizing during that failure.
- Organizer under Projects runs locally for new recordings after enhancement.
  Automatic filing is the default. Suggest only and Off are in General settings.
  Home, Tasks and agent task reads can check unscanned history in memory.
  An explicit historical scan saves suggestions without auto-filing. The additive
  `v16-meeting-organizer` migration stores findings per source meeting.
  REST and MCP expose optional `needsReview` and `organizer` fields via the
  existing meeting tools. Task completion remains an explicit action.
- The sidebar now shows Home, Tasks, Notes and Dictation in that order.
  Notes has its own Markdown editor, document search, pinning, archive, tags,
  linked meetings and versions. Import and export use Markdown. Projects are
  the existing folders, shared across notes, tasks and meetings. The navigation
  tests now require the promoted Notes destination and project terminology.
- `v15-note-workspace` adds note metadata, links and title/body snapshots plus
  nullable `personalTask.folderID`. Existing note text stays in place. Local
  checklist items live in Markdown. Use Add task for assignment and follow-up.
- Workspace REST and MCP use a separate user-created Keychain token, off by
  default. The shared catalog supports 24 tools in write mode. See
  [docs/Workspace.md](docs/Workspace.md) for access and compatibility.
- Tasks is a primary workspace between Home and Dictation (2026-12-12).
  The previous Home Tasks filter and the two-destination navigation assertions
  were superseded by this product change. Home keeps All, Notes and Recordings.
  The new workspace combines meeting, note and personal tasks. My day includes
  pinned work and all due or overdue commitments and follow-ups. Waiting on
  groups other assignees by name. Dates are local calendar days. There are no
  automatic deadlines, outbound reminders or messages to assignees.
- `v14-personal-tasks` adds an independent `personalTask` table. No meeting
  data is copied. `PlannedTask` extends the stored action item JSON only when
  edited. Legacy REST, webhooks, exports, Ask and calendar briefs use `ActionItem`.
  Regeneration appends unmatched commitments while retaining user edits and
  completion. Matching uses normalized task text and owner, including the
  original pair after a manual edit. A paraphrase may remain a separate task.
- Home uses cancellable searches with highlighted results, folder and filter
  recovery, current task counts, and per-channel processing progress. Opening
  Overview defers the full transcript until Transcript or Ask needs it.
- SQLite migration `v13-search-keys` adds stable integer keys for both FTS5
  tables and an index on `transcriptSegment(meetingID, startSeconds)`. The
  migration replaces the search triggers, retaining the existing FTS documents.
  Speaker-only edits leave the text index untouched.
- Playback and echo cleanup share `TranscriptTimeline`. API, exports, Ask context,
  inspector and webhook text reads omit per-word JSON. The legacy HTTP shapes are unchanged.
- Local verification (2026-12-12) passed 581 tests across 91 Swift suites,
  18 signing tests, Debug and Release builds, and strict signature checks on
  the local Developer ID bundle. Python MCP SDK 1.30.0 discovered 22 tools
  and ran 21 against disposable SQLite over loopback. AI enhancement was not
  invoked. The subsequent local 2.2.0 installation upgraded the library
  from v12 to v16 after a verified SQLite backup.

## Released state (2026-12-09, `v2.1.0` / build `9`, `main`)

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
    Transcript and Sidebar. The 2.1.0 main window requested dismissal of the
    recording HUD at Stop, but its content-sized scene could still render
    progress and idle states. Only the separate AppKit overlays disabled
    dynamic window sizing.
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

## v2.1.0 verification

- `swift test --no-parallel`: 562 tests in 84 suites (all passing; live TCP,
  pasteboard, and AVFoundation playback suites require host access).
- `python3 Tests/Shell/test_bundle_signing.py`: 18/18 passing.
- `./Scripts/bundle.sh release` + `codesign --verify --deep --strict build/Grañipa.app`.

## Longer-term maintenance

- Remove the transitional `GranipaBatteryHelper` stub and launchd plist once no
  2.0.0/2.0.1 installs can hold a daemon registration.
- Decide whether to keep or remove `Window snapping` and `Emoji` utilities.
