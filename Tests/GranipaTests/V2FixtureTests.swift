#if DEBUG
import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct V2FixtureTests {
    private static let shellMeetingIDs = Set([
        "fixture-mtg-sync", "fixture-mtg-planning", "fixture-mtg-review",
        "fixture-mtg-quicknote", "fixture-mtg-interview", "fixture-mtg-personal",
    ])
    private static let recordedMeetingIDs = Set([
        "fixture-mtg-sync", "fixture-mtg-planning", "fixture-mtg-review",
        "fixture-mtg-interview", "fixture-mtg-personal",
    ])

    private func makeDatabase() throws -> AppDatabase {
        try AppDatabase(writer: DatabaseQueue())
    }

    private func makeTempRoot(_ base: String) throws -> URL {
        let root = URL(fileURLWithPath: base)
            .appendingPathComponent("granipa-v2-fixture-tests.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func seedShell(database: AppDatabase, audioRoot: URL) throws {
        try V2FixtureSeeder.seed(.shell, into: database, audioDirectory: { meetingID in
            audioRoot.appendingPathComponent(meetingID, isDirectory: true)
        })
    }

    // MARK: argument parser

    @Test func parserWithoutTheFlagStaysOff() {
        #expect(V2FixtureRuntime.parseArguments([]) == .off)
        #expect(V2FixtureRuntime.parseArguments(["Granipa"]) == .off)
        #expect(V2FixtureRuntime.parseArguments(["-v2", "--dock", "extra"]) == .off)
    }

    @Test func parserAcceptsEveryFixture() {
        #expect(V2FixtureRuntime.parseArguments(["--v2-fixture", "empty"]) == .run(.empty))
        #expect(V2FixtureRuntime.parseArguments(["--v2-fixture", "shell"]) == .run(.shell))
        #expect(V2FixtureRuntime.parseArguments(["--v2-fixture", "many"]) == .run(.many))
        #expect(
            V2FixtureRuntime.parseArguments(["Granipa", "--v2-fixture", "shell", "--other"])
                == .run(.shell))
    }

    @Test func parserRefusesUnknownOrMissingFixtureName() {
        guard case .refuse = V2FixtureRuntime.parseArguments(["--v2-fixture", "sandbox"]) else {
            Issue.record("unknown fixture name must be refused")
            return
        }
        guard case .refuse = V2FixtureRuntime.parseArguments(["--v2-fixture"]) else {
            Issue.record("missing fixture name must be refused")
            return
        }
    }

    // MARK: isolated-root gate

    @Test func gateFailsClosedWithoutAnIsolatedRoot() throws {
        let safeRoot = try makeTempRoot("/private/tmp")
        defer { try? FileManager.default.removeItem(at: safeRoot) }
        let isolated = ["CFFIXED_USER_HOME": safeRoot.path]

        #expect(V2FixtureRuntime.resolve(arguments: [], environment: [:]) == .off)
        #expect(V2FixtureRuntime.resolve(arguments: [], environment: isolated) == .off)

        guard case .refuse = V2FixtureRuntime.resolve(
            arguments: ["--v2-fixture", "shell"], environment: [:])
        else {
            Issue.record("fixture request without CFFIXED_USER_HOME must be refused")
            return
        }
        guard case .refuse = V2FixtureRuntime.resolve(
            arguments: ["--v2-fixture", "shell"],
            environment: ["CFFIXED_USER_HOME": safeRoot.path + "/.."])
        else {
            Issue.record("parent of the temp root must be refused")
            return
        }
    }

    @Test func gateRefusesRootsOutsideTheSystemTempArea() {
        for root in [
            "", "  ", "~/tmp", "/Users/Shared", NSHomeDirectory(),
            "/private/tmp", "/tmp", "/private/tmpfoo/x", "/private/tmp/../Users/x",
            "/var/folders/zz/xy/T/",
        ] {
            #expect(!V2FixtureRuntime.isIsolatedTempRoot(root), "refused unexpectedly: \(root)")
        }
    }

    @Test func gateAcceptsCanonicalAndSymlinkedTempRoots() throws {
        let root = try makeTempRoot("/private/tmp")
        defer { try? FileManager.default.removeItem(at: root) }
        let symlinkForm = String(root.path.dropFirst("/private".count))

        #expect(V2FixtureRuntime.isIsolatedTempRoot(root.path))
        #expect(V2FixtureRuntime.isIsolatedTempRoot(symlinkForm))
        #expect(
            V2FixtureRuntime.resolve(
                arguments: ["--v2-fixture", "many"],
                environment: ["CFFIXED_USER_HOME": root.path]) == .run(.many))
    }

    @Test func gateRefusesTheAppsOwnSettings() throws {
        let root = try makeTempRoot("/private/tmp")
        defer { try? FileManager.default.removeItem(at: root) }
        func launch(as identifier: String?) -> V2FixtureLaunch {
            V2FixtureRuntime.resolve(
                arguments: ["--v2-fixture", "shell"],
                environment: ["CFFIXED_USER_HOME": root.path], bundleIdentifier: identifier)
        }
        #expect(launch(as: "com.zertyn.granipa") == .refuse(V2FixtureRuntime.sharedSettingsRefusal))
        #expect(launch(as: "com.zertyn.granipa.fixture") == .run(.shell))
        #expect(
            V2FixtureRuntime.resolve(
                arguments: [], environment: [:], bundleIdentifier: "com.zertyn.granipa") == .off)
    }

    // MARK: shell seed

    @Test func shellSeedCountsIDsAndFolderClassification() throws {
        let db = try makeDatabase()
        let audioRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-v2-fixture-tests.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: audioRoot) }
        try seedShell(database: db, audioRoot: audioRoot)

        let meetings = try db.fetchMeetings()
        #expect(meetings.count == 6)
        #expect(Set(meetings.map(\.id)) == Self.shellMeetingIDs)

        #expect(try db.fetchFolders().map(\.id) == [
            "fixture-folder-team", "fixture-folder-projects", "fixture-folder-personal",
        ])
        #expect(try db.folderMeetingCounts() == [
            "fixture-folder-team": 2, "fixture-folder-projects": 2,
            "fixture-folder-personal": 1,
        ])

        let notesIDs = Set(
            meetings.filter {
                !$0.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.map(\.id))
        #expect(
            notesIDs == ["fixture-mtg-sync", "fixture-mtg-quicknote", "fixture-mtg-interview"])
        let recordingIDs = Set(
            meetings.filter { $0.audioMicPath != nil || $0.audioSystemPath != nil }.map(\.id))
        #expect(recordingIDs == Self.recordedMeetingIDs)
    }

    @Test func shellSeedSearchMatchesTheRealDatabaseSemantics() throws {
        let db = try makeDatabase()
        let audioRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-v2-fixture-tests.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: audioRoot) }
        try seedShell(database: db, audioRoot: audioRoot)

        #expect(try db.searchMeetings(query: "milestone").map(\.id) == ["fixture-mtg-sync"])
        #expect(try db.searchMeetings(query: "checkpoint").map(\.id) == ["fixture-mtg-planning"])
        #expect(try db.searchMeetings(query: "contrast").map(\.id) == ["fixture-mtg-review"])
        #expect(
            Set(try db.searchMeetings(query: "workshop").map(\.id))
                == ["fixture-mtg-quicknote", "fixture-mtg-interview"])
    }

    @Test func shellSeedTranscriptIsFinalAndHonest() throws {
        let db = try makeDatabase()
        let audioRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-v2-fixture-tests.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: audioRoot) }
        try seedShell(database: db, audioRoot: audioRoot)

        let segments = try db.fetchSegments(meetingID: "fixture-mtg-sync", finalOnly: true)
        #expect(segments.count == 6)
        let allFinal = segments.allSatisfy(\.isFinal)
        #expect(allFinal)
        #expect(segments.map(\.speaker) == [
            "Me", "Speaker 1", "Me", "Speaker 2", "Me", "Speaker 1",
        ])
        #expect(segments.map(\.channel) == [.mic, .system, .mic, .system, .mic, .system])

        let allSegmentCounts = try db.fetchMeetings().map { meeting in
            try db.fetchSegments(meetingID: meeting.id).count
        }
        #expect(allSegmentCounts.sorted() == [0, 0, 2, 3, 4, 6])

        let meetings = try db.fetchMeetings()
        #expect(meetings.filter { $0.summary != nil }.map(\.id) == ["fixture-mtg-sync"])
        #expect(meetings.filter { $0.enhancedNotesMarkdown != nil }.map(\.id) == ["fixture-mtg-sync"])
        #expect(
            Set(meetings.filter { $0.actionItemsJSON != nil }.map(\.id))
                == ["fixture-mtg-sync", "fixture-mtg-interview"])
        #expect(meetings.allSatisfy { $0.emailDraft == nil })
    }

    /// Each list of Tasks, and Dictation, has something to show.
    @Test func shellSeedFillsTasksAndDictation() throws {
        let db = try makeDatabase()
        let audioRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-v2-fixture-tests.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: audioRoot) }
        try seedShell(database: db, audioRoot: audioRoot)
        try seedShell(database: db, audioRoot: audioRoot)

        let personal = try db.fetchPersonalTasks()
        #expect(personal.count == 4)
        let tasks = try db.fetchMeetings().flatMap { try PlannedTask.read($0.actionItemsJSON) }
            + personal.map(\.content)
        let open = tasks.filter { $0.done != true }
        #expect(open.contains { $0.owner == "You" })
        #expect(open.contains { $0.owner != nil && $0.owner != "You" })
        #expect(open.contains { $0.owner == nil })
        #expect(tasks.contains { $0.done == true })
        #expect(open.contains { $0.due.map { $0 < TaskDay(.now) } == true })

        let dictations = try db.fetchDictationEntries()
        #expect(dictations.count == 5)
        #expect(dictations.allSatisfy { !$0.text.isEmpty && $0.wordCount > 0 })
    }

    @Test func emptySeedLeavesNothing() throws {
        let db = try makeDatabase()
        try V2FixtureSeeder.seed(.empty, into: db, audioDirectory: { _ in
            struct UnexpectedAudioWrite: Error {}
            throw UnexpectedAudioWrite()
        })
        #expect(try db.fetchMeetings().isEmpty)
        #expect(try db.fetchFolders().isEmpty)
        #expect(try db.fetchPersonalTasks().isEmpty)
        #expect(try db.fetchDictationEntries().isEmpty)
    }

    @Test func shellSeedWritesTinyFilesOnlyUnderTheAudioRoot() throws {
        let db = try makeDatabase()
        let audioRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-v2-fixture-tests.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: audioRoot) }
        try seedShell(database: db, audioRoot: audioRoot)

        let meetings = try db.fetchMeetings()
        for meeting in meetings {
            let paths = [meeting.audioMicPath, meeting.audioSystemPath].compactMap { $0 }
            #expect(paths.allSatisfy { $0.hasPrefix(audioRoot.path) })
            if Self.recordedMeetingIDs.contains(meeting.id) {
                #expect(paths.count == 2)
                for path in paths {
                    let size = try FileManager.default.attributesOfItem(atPath: path)[.size]
                    #expect((size as? Int ?? Int.max) < 1_024)
                }
            } else {
                #expect(paths.isEmpty)
            }
        }
    }

    @Test func seedingTwiceLeavesOneDeterministicCopy() throws {
        let db = try makeDatabase()
        let audioRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-v2-fixture-tests.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: audioRoot) }
        try seedShell(database: db, audioRoot: audioRoot)
        try seedShell(database: db, audioRoot: audioRoot)

        #expect(try db.fetchMeetings().count == 6)
        #expect(try db.fetchFolders().count == 3)
        #expect(try db.fetchSegments(meetingID: "fixture-mtg-sync").count == 6)
    }

    @Test func shellSeedIsIdenticalAcrossDatabases() throws {
        let audioRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-v2-fixture-tests.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: audioRoot) }
        let first = try makeDatabase()
        try seedShell(database: first, audioRoot: audioRoot)
        let second = try makeDatabase()
        try seedShell(database: second, audioRoot: audioRoot)

        let firstMeetings = try first.fetchMeetings()
        let secondMeetings = try second.fetchMeetings()
        #expect(firstMeetings == secondMeetings)
        let firstFolders = try first.fetchFolders()
        let secondFolders = try second.fetchFolders()
        #expect(firstFolders == secondFolders)
        let firstSegments = try first.fetchSegments(meetingID: "fixture-mtg-sync")
        let secondSegments = try second.fetchSegments(meetingID: "fixture-mtg-sync")
        #expect(firstSegments == secondSegments)
    }

    // MARK: many seed

    @Test func manySeedsExactlyTwoHundredMeetingsAndNothingElse() throws {
        let db = try makeDatabase()
        try V2FixtureSeeder.seed(.many, into: db, audioDirectory: { _ in
            struct UnexpectedAudioWrite: Error {}
            throw UnexpectedAudioWrite()
        })
        try V2FixtureSeeder.seed(.many, into: db, audioDirectory: { _ in
            struct UnexpectedAudioWrite: Error {}
            throw UnexpectedAudioWrite()
        })

        let meetings = try db.fetchMeetings()
        #expect(meetings.count == 200)
        #expect(meetings.first?.id == "fixture-many-200")
        #expect(meetings.last?.id == "fixture-many-001")
        #expect(meetings.allSatisfy { $0.status == .ready })
        #expect(Set(meetings.map(\.title)).count == 200)
        #expect(try db.fetchFolders().isEmpty)
        #expect(try db.fetchSegments(meetingID: "fixture-many-001").isEmpty)
    }

    // MARK: onboarding presentation

    @Test func onboardingPresentsOnlyWhenIncompleteAndFixtureInactive() {
        #expect(MainWindow.shouldPresentOnboarding(completed: false, fixtureActive: false))
        #expect(!MainWindow.shouldPresentOnboarding(completed: true, fixtureActive: false))
        #expect(!MainWindow.shouldPresentOnboarding(completed: false, fixtureActive: true))
        #expect(!MainWindow.shouldPresentOnboarding(completed: true, fixtureActive: true))
    }
}
#endif
