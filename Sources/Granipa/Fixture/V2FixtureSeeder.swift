#if DEBUG
import Foundation

/// Deterministic seed data for `--v2-fixture`. Every row carries a fixed ID
/// and a date derived from `referenceDate`, so screenshots and scroll profiles
/// are reproducible. Tasks and dictations count from today instead: overdue,
/// due today and "Last 7 days" only exist relative to it. One meeting has
/// written notes; the others stay without them, as after a plain recording.
enum V2FixtureSeeder {
    /// 2026-06-15T09:00:00Z.
    static let referenceDate = Date(timeIntervalSince1970: 1_781_514_000)

    static func seed(
        _ fixture: V2Fixture,
        into database: AppDatabase,
        audioDirectory: (String) throws -> URL
    ) throws {
        switch fixture {
        case .shell: try seedShell(into: database, audioDirectory: audioDirectory)
        case .many: try seedMany(into: database)
        case .empty: break
        }
    }

    // MARK: shell — one screen-worth of honest data for every destination

    private static func seedShell(
        into database: AppDatabase,
        audioDirectory: (String) throws -> URL
    ) throws {
        for folder in [
            Folder(id: "fixture-folder-team", name: "Team Meetings", team: nil, position: 0),
            Folder(id: "fixture-folder-projects", name: "Projects", team: nil, position: 1),
            Folder(id: "fixture-folder-personal", name: "Personal", team: nil, position: 2),
        ] {
            try database.save(folder)
        }

        var sync = meeting(
            id: "fixture-mtg-sync", title: "Weekly Team Sync", folderID: "fixture-folder-team",
            dayOffset: 0, duration: 2_700, notes: """
                Agenda:
                - Release timeline
                - Review step

                Follow-ups live in the transcript.
                """)
        sync.summary = """
            The release stays on track, but the review step needs two more days. \
            Staging is blocked until the config change lands.
            """
        sync.enhancedNotesMarkdown = """
            ## Release timeline
            - On track overall; review needs two more days
            - Milestone dates move today

            ## Blockers
            - The staging deploy waits on the config change
            """
        sync.actionItemsJSON = try encode(syncTasks())
        try attachAudio(to: &sync, audioDirectory: audioDirectory)
        try database.save(sync)
        try saveSegments(
            [
                (.mic, "Me", "Let's start with the timeline for the next release."),
                (.system, "Speaker 1", "We are on track, but the review step needs two more days."),
                (.mic, "Me", "Okay. I will update the milestone dates today."),
                (.system, "Speaker 2", "The staging deploy is blocked on the config change."),
                (.mic, "Me", "Noted. I will follow up after the call."),
                (.system, "Speaker 1", "Thanks everyone. Same time next week."),
            ], meetingID: sync.id, into: database)

        var planning = meeting(
            id: "fixture-mtg-planning", title: "Product Planning",
            folderID: "fixture-folder-projects", dayOffset: -1, duration: 1_800, notes: "")
        try attachAudio(to: &planning, audioDirectory: audioDirectory)
        try database.save(planning)
        try saveSegments(
            [
                (.system, "Speaker 1", "The roadmap draft covers the next two quarters."),
                (.mic, "Me", "Let's keep the scope small for the first release."),
                (.system, "Speaker 2", "Agreed. I will trim the checklist."),
                (.mic, "Me", "We can revisit the scope after the beta checkpoint."),
            ], meetingID: planning.id, into: database)

        var review = meeting(
            id: "fixture-mtg-review", title: "Design Review", folderID: "fixture-folder-team",
            dayOffset: -2, duration: 1_200, notes: "")
        try attachAudio(to: &review, audioDirectory: audioDirectory)
        try database.save(review)
        try saveSegments(
            [
                (.mic, "Me", "The new sidebar layout reads much better."),
                (.system, "Speaker 1", "Let's check the contrast on the dark theme."),
            ], meetingID: review.id, into: database)

        let quickNote = meeting(
            id: "fixture-mtg-quicknote", title: "Workshop Ideas", folderID: nil,
            dayOffset: -3, duration: nil, notes: """
                Workshop ideas:
                - Session about note-taking templates
                - Invite the design team
                """)
        try database.save(quickNote)

        var interview = meeting(
            id: "fixture-mtg-interview", title: "User Interview",
            folderID: "fixture-folder-projects", dayOffset: -4, duration: 3_600, notes: """
                Interview notes:
                - Weekly summaries workflow
                - Mentioned the workshop idea for templates
                """)
        interview.actionItemsJSON = try encode(interviewTasks())
        try attachAudio(to: &interview, audioDirectory: audioDirectory)
        try database.save(interview)
        try saveSegments(
            [
                (.system, "Speaker 1", "I mostly use it for weekly summaries."),
                (.mic, "Me", "How long does that take you?"),
                (.system, "Speaker 1", "About ten minutes, sometimes less."),
            ], meetingID: interview.id, into: database)

        // Recorded but never transcribed: keeps the "No transcript" empty
        // state honest in screenshots.
        var personal = meeting(
            id: "fixture-mtg-personal", title: "Budget Check-In",
            folderID: "fixture-folder-personal", dayOffset: -5, duration: 900, notes: "")
        try attachAudio(to: &personal, audioDirectory: audioDirectory)
        try database.save(personal)

        for task in personalTasks() { try database.save(task) }
        for entry in dictations() {
            try database.deleteDictationEntry(id: entry.id)
            try database.insertDictationEntry(entry)
        }
        try seedQuestions(into: database)
    }

    // MARK: Ask AI — enough past questions for the history to have its filter

    /// Long ones on purpose: the list and its filter have to reach their end.
    private static let questions: [(meeting: String?, text: String)] = [
        (nil, """
            Going through every meeting of the last two weeks, which promises did other people make to me \
            that still have no date, and who should I remind first about the consent forms?
            """),
        (nil, "What did we decide about the scope of the first release?"),
        (nil, """
            Compare what was said about the sidebar in the design review with what the person in the user \
            interview told us, and tell me where they disagree on contrast.
            """),
        (nil, "Which open tasks have a deadline?"),
        (nil, "Are there any recurring blockers or risks?"),
        (nil, "Write a short update for the team"),
        (nil, "Summarize the key decisions from this week"),
        ("fixture-mtg-sync", """
            Explain step by step why the staging deploy is blocked, what has to happen before it can go out \
            again, and who told us that they would land the config change?
            """),
    ]

    private static func seedQuestions(into database: AppDatabase) throws {
        try database.writer.write { db in
            for (index, item) in questions.enumerated() {
                let id = "fixture-ask-\(index + 1)"
                let asked = Date.now.addingTimeInterval(TimeInterval(-index * 9 - 2) * 3_600)
                try AskThread(
                    id: id,
                    scopeKey: item.meeting.map(AskThread.meetingScopeKey) ?? AskThread.libraryScopeKey(folderID: nil),
                    meetingID: item.meeting,
                    title: item.text.count > 80 ? item.text.prefix(80) + "…" : item.text,
                    scopeTitle: item.meeting == nil ? "All meetings" : "Weekly Team Sync",
                    createdAt: asked, updatedAt: asked
                ).save(db)
                try AskMessageRecord(
                    id: "\(id)-1", threadID: id, question: item.text,
                    answer: item.meeting == nil ? V2FixtureAI.libraryAnswer : V2FixtureAI.meetingAnswer,
                    citationsJSON: nil, elapsedSeconds: 8, providerID: "claude", createdAt: asked
                ).save(db)
            }
        }
    }

    // MARK: tasks — For me, Waiting on, To sort and Completed all have rows

    private static func day(_ offset: Int) -> TaskDay { TaskDay(.now).adding(days: offset) }

    private static func task(
        _ text: String, _ owner: String?, due: Int? = nil, followUp: Int? = nil,
        important: Bool? = nil, today: Bool? = nil, note: String? = nil
    ) -> PlannedTask {
        PlannedTask(
            text: text, owner: owner, important: important, inMyDay: today,
            due: due.map(day), followUp: followUp.map(day), note: note, addedAt: referenceDate)
    }

    /// Sorted keys: the same seed has to write the same text every time.
    private static func encode(_ tasks: [PlannedTask]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(tasks), as: UTF8.self)
    }

    private static func syncTasks() -> [PlannedTask] {
        var done = task("Share the release checklist with the team", "You")
        done.done = true
        done.completedAt = referenceDate.addingTimeInterval(86_400)
        return [
            task("Update the milestone dates in the release plan", "You", due: 0, important: true),
            task("Unblock the staging deploy by landing the config change", "Jordan Lee", due: -2),
            task("Confirm the two extra days for the review step", "Priya Raman", followUp: 0),
            task("Write down who signs off the release", nil),
            done,
        ]
    }

    /// Long wording and a long name, so a row that does not fit shows up here.
    private static func interviewTasks() -> [PlannedTask] {
        [
            task(
                "Draft a shorter weekly summary template from the three examples in the interview "
                    + "and send it back for comments before the next design review", "You", due: 1),
            task(
                "Send the recordings of the two previous interviews, with the consent forms",
                "Alexandra Papadopoulos-Montgomery", due: 5),
            task("Send the interview recap by Friday", "You"),
            task("Ask the design team to join the workshop", nil),
        ]
    }

    private static func personalTasks() -> [PersonalTask] {
        [
            ("desk", "fixture-folder-personal", task("Renew the desk booking", "You", due: -1)),
            ("agenda", nil, task("Prepare the workshop agenda", "You", today: true, note: "Keep it under an hour.")),
            ("template", "fixture-folder-projects", task("Pick a note-taking template to demo", "You", important: true)),
            ("backlog", nil, task("Tidy the ideas backlog", "You")),
        ].enumerated().map { index, item in
            PersonalTask(
                id: "fixture-task-\(item.0)", createdAt: referenceDate.addingTimeInterval(TimeInterval(-index) * 3_600),
                content: item.2, folderID: item.1)
        }
    }

    // MARK: dictations — today, yesterday and last week, from several apps

    private static func dictations() -> [DictationEntry] {
        let noon = Calendar.current.startOfDay(for: .now).addingTimeInterval(12 * 3_600)
        return [
            (0, 0, "Mail", 6, "Thanks for the draft. I will read it this afternoon and send comments tomorrow."),
            (0, -1, "Notes", 31, """
                Workshop outline
                Start with two real examples, then let everyone fill in a template for their own meeting.
                Leave ten minutes at the end to compare results.
                """),
            (-1, 2, "Messages", 2, "Running five minutes late."),
            (-1, -2, "Safari", 24, """
                The sidebar reads much better now. What I still miss is a clear sign of where a new recording \
                goes, because the first time I looked for it in the project and it was on the front page. Apart \
                from that, the contrast on the dark theme is fine for me, and the larger titles help a lot when \
                the window is narrow and the list and the note are both open.
                """),
            (-5, 0, nil, 4, "Move the design review to Thursday morning."),
        ].enumerated().map { index, item in
            let text = item.4
            return DictationEntry(
                id: "fixture-dictation-\(index + 1)", text: text,
                createdAt: noon.addingTimeInterval(TimeInterval(item.0 * 24 + item.1) * 3_600),
                durationSeconds: item.3, wordCount: DictationStats.wordCount(in: text), sourceApp: item.2)
        }
    }

    // MARK: many — exactly 200 rows for LazyVStack scroll profiling

    private static func seedMany(into database: AppDatabase) throws {
        for index in 1...200 {
            let number = String(format: "%03d", index)
            var meeting = Meeting.new(title: "Meeting \(number)", language: "en-US")
            meeting.id = "fixture-many-\(number)"
            meeting.createdAt = referenceDate.addingTimeInterval(TimeInterval(index - 1) * 1_800)
            try database.save(meeting)
        }
    }

    // MARK: helpers

    private static func meeting(
        id: String,
        title: String,
        folderID: String?,
        dayOffset: TimeInterval,
        duration: TimeInterval?,
        notes: String
    ) -> Meeting {
        var meeting = Meeting.new(title: title, language: "en-US")
        meeting.id = id
        meeting.createdAt = referenceDate.addingTimeInterval(dayOffset * 86_400)
        if let duration {
            meeting.startedAt = meeting.createdAt
            meeting.endedAt = meeting.createdAt.addingTimeInterval(duration)
        }
        meeting.folderID = folderID
        meeting.notesMarkdown = notes
        return meeting
    }

    /// Writes tiny placeholder files so the Files destination has real rows
    /// with real sizes. They are not playable audio and nothing claims they
    /// are; no play control exists in this slice.
    private static func attachAudio(
        to meeting: inout Meeting,
        audioDirectory: (String) throws -> URL
    ) throws {
        let dir = try audioDirectory(meeting.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload = Data("granipa fixture audio placeholder".utf8)
        for name in ["mic.m4a", "system.m4a"] {
            let url = dir.appendingPathComponent(name)
            try payload.write(to: url)
            if name == "mic.m4a" { meeting.audioMicPath = url.path }
            else { meeting.audioSystemPath = url.path }
        }
    }

    private static func saveSegments(
        _ segments: [(channel: AudioChannel, speaker: String, text: String)],
        meetingID: String,
        into database: AppDatabase
    ) throws {
        for (index, segment) in segments.enumerated() {
            let start = TimeInterval(index) * 4.2
            try database.save(
                TranscriptSegment(
                    id: "fixture-seg-\(meetingID)-\(index + 1)",
                    meetingID: meetingID,
                    channel: segment.channel,
                    speaker: segment.speaker,
                    text: segment.text,
                    startSeconds: start,
                    endSeconds: start + 4.0,
                    isFinal: true))
        }
    }
}
#endif
