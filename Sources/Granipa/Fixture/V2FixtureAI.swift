#if DEBUG
import Foundation

/// The AI of an invented launch. The app looks for `claude`, `codex`, `gemini`
/// and `grok` in the home directory before anywhere else, and a fixture's home
/// is a throwaway one: this leaves a stand-in there under each name. The app
/// runs them as it runs the real ones, and no real one is ever reached.
enum V2FixtureAI {
    enum Mood: Equatable {
        /// Seconds of thinking, then a pause between pieces of the answer.
        case answers(thinking: Double, pace: Double)
        case fails(String)
    }

    static func install(home: String, mood: Mood) throws {
        let manager = FileManager.default
        let bin = URL(fileURLWithPath: home).appendingPathComponent(".local/bin")
        let answers = URL(fileURLWithPath: home).appendingPathComponent(".invented-answers")
        for directory in [bin, answers] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for (name, text) in [("meeting", meetingAnswer), ("library", libraryAnswer), ("notes", notes)] {
            try Data(text.utf8).write(to: answers.appendingPathComponent("\(name).txt"))
            try Data(try events(text).utf8).write(to: answers.appendingPathComponent("\(name).ndjson"))
        }
        for name in LLMProviders.all.map(\.executableName) {
            let file = bin.appendingPathComponent(name)
            try Data(script(answers: answers.path, mood: mood).utf8).write(to: file)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        LLMProviders.invalidateExecutableCache()
    }

    /// One streamed event per word, as the CLIs print them.
    private static func events(_ text: String) throws -> String {
        var pieces: [String] = []
        for character in text {
            if pieces.isEmpty || pieces.last?.last?.isWhitespace == true { pieces.append("") }
            pieces[pieces.count - 1].append(character)
        }
        return try pieces.map { piece in
            let event: [String: Any] = ["type": "stream_event", "event": ["delta": ["text": piece]]]
            return String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self) + "\n"
        }.joined()
    }

    private static func script(answers: String, mood: Mood) -> String {
        let reply: String
        switch mood {
        case .fails(let message):
            reply = "echo '\(message)' >&2; exit 1"
        case .answers(let thinking, let pace):
            reply = """
                sleep \(thinking)
                if [ -n "$events" ]; then
                  while IFS= read -r line; do printf '%s\\n' "$line"; sleep \(pace); done < "$answer.ndjson"
                elif [ -n "$output" ]; then cat "$answer.txt" > "$output"
                else cat "$answer.txt"; fi
                """
        }
        return """
            #!/bin/bash
            # Stands in for a real AI in Grañipa's invented launches.
            case "$1" in whoami) echo "Ready"; exit ;; models) exit ;; esac
            previous=""; prompt=""; output=""; events=""
            for argument in "$@"; do
              case "$previous" in --prompt-file) prompt="$(cat "$argument")" ;; -o) case "$argument" in */*) output="$argument" ;; esac ;; esac
              [ "$argument" = "stream-json" ] && events=1
              previous="$argument"
            done
            [ -n "$prompt" ] || prompt="$(cat)"
            case "$prompt" in
              *'"enhanced_notes"'*) answer='\(answers)/notes' ;;
              *'## Meetings'*) answer='\(answers)/library' ;;
              *) answer='\(answers)/meeting' ;;
            esac
            \(reply)

            """
    }

    /// Long enough to scroll, with every shape an answer takes.
    static let meetingAnswer = """
        **The release stays on track**, with two more days for the review step. [0:04]

        ## What was decided
        - The milestone dates move today, so nobody plans against the old ones. [0:08]
        - Staging waits for the config change, and nothing else is deployed until it lands. [0:12]
        - The team meets again next week at the same time. [0:21]

        ## Who does what
        - [ ] You: update the milestone dates in the release plan
        - [ ] Speaker 2: land the config change that blocks the staging deploy
        - [ ] You: follow up after the call

        Nobody said who signs off the release.
        """

    static let libraryAnswer = """
        **Two things are holding work back**, and both come from the same week.

        1. The staging deploy waits on the config change. [#1 0:12]
        2. The review step needs two more days than planned. [#1 0:04]

        The scope of the first release was kept small on purpose, to be looked at again after the \
        beta checkpoint. [#2 0:12]
        """

    private static let notes: String = {
        let result = EnhancementResult(
            title: "Release plan and staging deploy",
            summary: "The release stays on track, but the review step needs two more days. "
                + "Staging is blocked until the config change lands.",
            enhancedNotes: """
                ## Release timeline
                - On track overall; review needs two more days
                - You move the milestone dates today

                ## Blockers
                - The staging deploy waits on the config change
                """,
            actionItems: [
                ActionItem(text: "Update the milestone dates in the release plan", owner: "You"),
                ActionItem(text: "Land the config change that blocks staging", owner: "Speaker 2"),
            ],
            emailDraft: nil)
        return (try? JSONEncoder().encode(result)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }()
}
#endif
