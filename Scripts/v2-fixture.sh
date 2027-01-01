#!/bin/bash
# Launches Grañipa against an isolated throwaway home so V2 fixture
# screenshots and scroll profiles never touch the production database.
# Debug bundles only: the --v2-fixture seam is compiled out of release
# builds. CFFIXED_USER_HOME isolates FileManager Application Support
# (database and fixture audio). It does not redirect UserDefaults, which go by
# bundle identifier, so what runs is a temporary copy with its own.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Grañipa.app"
BIN="$APP/Contents/MacOS/Granipa"
FIXTURE_ID="com.zertyn.granipa.fixture"

usage() {
  cat <<'EOF'
Usage: Scripts/v2-fixture.sh [--build] <shell|many|empty> [talking|live|quiet|trouble]

Runs a copy of the existing debug bundle with --v2-fixture under a fresh
CFFIXED_USER_HOME created in /private/tmp. The copy and the fixture dataset
(database and placeholder audio) live inside that temp home, which is deleted
when the app exits. The copy has its own identifier, so its settings start
from the defaults, are not the installed app's, and are deleted too. It makes
no sound and keeps API keys in memory. One at a time.

  shell     small dataset: folders, meetings, transcript, notes, tasks,
            dictations, and recordings (tiny placeholder files)
  many      exactly 200 meetings for LazyVStack scroll profiling
  empty     nothing at all: every screen as on the first day

Record, Stop, Dictate and Ask work with invented voices, text and answers:
no microphone, no permissions, no shortcut taken from the keyboard, no AI.
What they play, "talking" unless told otherwise:
  talking   two people talk; the text comes after Stop
  live      the same with live transcription and captions
  quiet     nobody speaks, over an hour in
  trouble   the microphone, the live text, the dictation and the AI fail

Options:
  --build   rebuild the debug bundle first (Scripts/bundle.sh)
  -h, --help  show this help
EOF
}

BUILD=0
FIXTURE=""
SCENE="talking"
for arg in "$@"; do
  case "$arg" in
    -h|--help) usage; exit 0 ;;
    --build) BUILD=1 ;;
    shell|many|empty) FIXTURE="$arg" ;;
    talking|live|quiet|trouble) SCENE="$arg" ;;
    *)
      echo "ERROR: unknown argument '$arg'." >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [ -z "$FIXTURE" ]; then
  echo "ERROR: fixture name required (shell, many or empty)." >&2
  usage >&2
  exit 2
fi

if [ "$BUILD" -eq 1 ]; then
  ./Scripts/bundle.sh
fi

if [ ! -x "$BIN" ]; then
  echo "ERROR: $APP is missing or not runnable." >&2
  echo "       Build it with ./Scripts/bundle.sh, or pass --build." >&2
  exit 1
fi

if ! strings "$BIN" | grep -F -- '--v2-fixture' >/dev/null; then
  echo "ERROR: $APP has no Debug --v2-fixture seam. Rebuild debug (./Scripts/bundle.sh / --build)." >&2
  exit 1
fi

if pgrep -f '^/private/tmp/granipa-v2-fixture\.' >/dev/null; then
  echo "ERROR: a fixture is already open. Quit it first." >&2
  exit 1
fi

forget_settings() {
  defaults delete "$FIXTURE_ID" >/dev/null 2>&1 || true
  # macOS leaves the emptied file behind.
  rm -f -- "$HOME/Library/Preferences/$FIXTURE_ID.plist"
}

ROOT="$(mktemp -d /private/tmp/granipa-v2-fixture.XXXXXX)"
cleanup() {
  forget_settings
  # Delete only the exact directory this run created, and only if it still
  # matches the mktemp pattern.
  case "$ROOT" in
    /private/tmp/granipa-v2-fixture.*) rm -rf -- "$ROOT" ;;
  esac
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

# Ad-hoc signed: it asks for no certificate, and macOS permissions given to the
# installed app are not touched.
COPY="$ROOT/Grañipa.app"
cp -cR "$APP" "$COPY"
plutil -replace CFBundleIdentifier -string "$FIXTURE_ID" "$COPY/Contents/Info.plist"
codesign --force --sign - "$COPY" 2>/dev/null
forget_settings

echo "Fixture '$FIXTURE' home (deleted on exit): $ROOT"
CFFIXED_USER_HOME="$ROOT" "$COPY/Contents/MacOS/Granipa" --v2-fixture "$FIXTURE" --v2-scene "$SCENE"
