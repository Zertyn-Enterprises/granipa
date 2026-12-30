import CoreGraphics
import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct ShellNavigationTests {
    @Test func homeTitleStaysHomeUnlessSearchingOrInAFolder() {
        #expect(LibraryCopy.homeTitle(isSearching: false, folderName: nil) == "Today")
        #expect(LibraryCopy.homeTitle(isSearching: true, folderName: nil) == "Search")
        #expect(
            LibraryCopy.homeTitle(isSearching: false, folderName: "Engineering")
                == "Engineering")
    }

    /// Notes and Tasks have dedicated workspaces. 
    @Test func appSidebarShowsBothWorkspacesBeforeDictation() {
        #expect(SidebarDestination.appDestinations.map(\.title) == ["Today", "Tasks", "Notes", "Dictation"])
        #expect(SidebarDestination.appDestinations == [.home, .tasks, .notes, .dictation])
        #expect(AppNavigation.highlight(destination: .notes, selectedFolderID: nil) == .destination(.notes))
        #expect(!SidebarDestination.appDestinations.contains(.settings))
    }

    @Test func libraryExcerptPrefersSummaryThenPlainNotesWithoutMarkdownMarkup() {
        #expect(
            LibraryCopy.excerpt(
                summary: "  Launch is imminent.  ",
                enhancedNotesMarkdown: "## Decisions\n- ignored because summary wins",
                notesMarkdown: "raw notes") == "Launch is imminent.")
        #expect(
            LibraryCopy.excerpt(
                summary: nil,
                enhancedNotesMarkdown: "## Decisions\n- Launch moved to July",
                notesMarkdown: "fallback") == "Decisions\nLaunch moved to July")
        #expect(
            LibraryCopy.excerpt(
                summary: "   ",
                enhancedNotesMarkdown: nil,
                notesMarkdown: "- remember the budget\n\n# Next")
                == "remember the budget\nNext")
        #expect(
            LibraryCopy.excerpt(summary: nil, enhancedNotesMarkdown: nil, notesMarkdown: "  \n")
                == nil)
    }

    @Test func libraryExcerptSkipsLeadingBlanksAndStopsAtTwoPlainLines() {
        let leading = "\n\n  \n- first real\n- second real\n- third ignored\n"
        #expect(
            LibraryCopy.excerpt(
                summary: nil, enhancedNotesMarkdown: leading, notesMarkdown: "fallback")
                == "first real\nsecond real")
        #expect(
            LibraryCopy.excerpt(
                summary: nil, enhancedNotesMarkdown: "  \n\t\n", notesMarkdown: "  \n")
                == nil)
        #expect(
            LibraryCopy.excerpt(
                summary: nil,
                enhancedNotesMarkdown: "\n\n",
                notesMarkdown: "\n# Next\n\nplain closer")
                == "Next\nplain closer")
    }

    @Test func libraryExcerptOnLongNotesMatchesTheFirstTwoPlainLines() {
        var markdown = "## Decisions\n- Launch moved to July\n"
        for index in 0..<5_000 {
            markdown += "- filler \(index) that must not appear in the card excerpt\n"
        }
        #expect(
            LibraryCopy.excerpt(
                summary: nil, enhancedNotesMarkdown: markdown, notesMarkdown: "fallback")
                == "Decisions\nLaunch moved to July")
        #expect(
            LibraryCopy.excerpt(
                summary: "Keep the summary.",
                enhancedNotesMarkdown: markdown,
                notesMarkdown: markdown) == "Keep the summary.")
    }

    @Test func libraryExcerptUsesPersistedMeetingNotesNotASourceString() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        var meeting = Meeting.new(title: "Persisted long note", language: "en-US")
        meeting.notesMarkdown = "\n\n- first real\n- second real\n"
        for index in 0..<2_000 {
            meeting.notesMarkdown += "- stored filler \(index)\n"
        }
        meeting.enhancedNotesMarkdown = "  \n"
        try db.save(meeting)

        let loaded = try #require(try db.fetchMeeting(id: meeting.id))
        #expect(loaded.notesMarkdown.count > 20_000)
        #expect(
            LibraryCopy.excerpt(
                summary: loaded.summary,
                enhancedNotesMarkdown: loaded.enhancedNotesMarkdown,
                notesMarkdown: loaded.notesMarkdown)
                == "first real\nsecond real")

        var empty = Meeting.new(title: "Persisted empty", language: "en-US")
        empty.notesMarkdown = "  \n\n"
        try db.save(empty)
        let loadedEmpty = try #require(try db.fetchMeeting(id: empty.id))
        #expect(
            LibraryCopy.excerpt(
                summary: loadedEmpty.summary,
                enhancedNotesMarkdown: loadedEmpty.enhancedNotesMarkdown,
                notesMarkdown: loadedEmpty.notesMarkdown) == nil)
    }

    @Test func libraryExcerptDoesNotParsePastTheTwoShownLines() {
        var markdown = "Hello\nWorld\n"
        markdown += String(repeating: "- filler line for the card excerpt budget\n", count: 20_000)
        let clock = ContinuousClock()
        func nanos(_ body: () -> Void) -> Int64 {
            (0..<5).map { _ in
                let duration = clock.measure(body)
                let parts = duration.components
                return parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000
            }.min() ?? Int64.max
        }
        var fullBlocks = 0
        let fullNs = nanos { fullBlocks = MarkdownParser.parse(markdown).count }
        var excerpt: String?
        let excerptNs = nanos {
            excerpt = LibraryCopy.excerpt(
                summary: nil, enhancedNotesMarkdown: markdown, notesMarkdown: "")
        }
        let prefix = MarkdownParser.parse(markdown, maxBlocks: 2)
        #expect(fullBlocks == 20_002)
        #expect(excerpt == "Hello\nWorld")
        #expect(prefix.blocks.count == 2)
        #expect(prefix.linesVisited == 2)
        #expect(
            excerptNs * 8 < fullNs,
            "excerpt \(excerptNs)ns vs full parse \(fullNs)ns over \(fullBlocks) blocks")
    }

    @Test func destinationChromeMatchesTheContract() {
        #expect(SidebarDestination.appDestinations.map(\.title) == [
            "Today", "Tasks", "Notes", "Dictation",
        ])
        #expect(SidebarDestination.allCases.map(\.title) == [
            "Today", "Tasks", "Dictation", "Notes", "Settings",
        ])
        #expect(SidebarDestination.home.icon == "sun.max")
        #expect(SidebarDestination.dictation.icon == "mic")
        #expect(SidebarDestination.notes.icon == "square.and.pencil")
        #expect(SidebarDestination.settings.icon == "gearshape")
    }

    @Test func settingsHidesInspectorAtEveryWidthEvenWithAMeetingSelected() {
        for width: CGFloat in [960, 1120, 1280, 1440] {
            #expect(
                AppNavigation.inspectorKind(
                    destination: .settings,
                    dictationShowsInspector: true,
                    windowWidth: width,
                    meetingSelected: true) == .none)
            #expect(
                AppNavigation.inspectorKind(
                    destination: .settings,
                    dictationShowsInspector: false,
                    windowWidth: width) == .none)
        }
    }

    @Test func openingSettingsSnapshotsTheLastAppRouteWithoutClearingIt() {
        let snap = AppNavigation.SettingsReturn.snapshot(
            destination: .notes,
            selectedMeetingID: "m1",
            selectedFolderID: "eng")
        #expect(snap?.destination == .notes)
        #expect(snap?.selectedMeetingID == "m1")
        #expect(snap?.selectedFolderID == "eng")
    }

    @Test func openingSettingsAgainDoesNotReplaceTheReturnSnapshot() {
        let first = AppNavigation.SettingsReturn.snapshot(
            destination: .home, selectedMeetingID: "m1", selectedFolderID: nil)
        let alreadyThere = AppNavigation.SettingsReturn.snapshot(
            destination: .settings, selectedMeetingID: "m1", selectedFolderID: nil)
        #expect(first != nil)
        #expect(alreadyThere == nil)
    }

    @Test func leavingSettingsRestoresDestinationMeetingAndFolder() {
        let snap = AppNavigation.SettingsReturn(
            destination: .notes, selectedMeetingID: "note-1", selectedFolderID: nil)
        let restored = AppNavigation.leaveSettings(snap)
        #expect(restored.destination == .notes)
        #expect(restored.selectedMeetingID == "note-1")
        #expect(restored.selectedFolderID == nil)
        #expect(restored.destination != .settings)
    }

    @Test func leavingSettingsWithoutASnapshotReturnsHome() {
        let restored = AppNavigation.leaveSettings(nil)
        #expect(restored.destination == .home)
        #expect(restored.selectedMeetingID == nil)
        #expect(restored.selectedFolderID == nil)
    }

    @Test func openingAMeetingKeepsTheSourceDestinationHighlighted() {
        #expect(
            AppNavigation.highlight(destination: .home, selectedFolderID: nil)
                == .destination(.home))
        #expect(
            AppNavigation.highlight(destination: .dictation, selectedFolderID: nil)
                == .destination(.dictation))
    }

    @Test func aSelectedFolderWinsOverPrimaryDestinations() {
        let highlight = AppNavigation.highlight(
            destination: .notes, selectedFolderID: "eng")
        #expect(highlight == .folder("eng"))
    }

    @Test func folderCountsIgnoreUnfiledMeetings() {
        var a = Meeting.new(title: "A", language: "auto")
        a.folderID = "eng"
        var b = Meeting.new(title: "B", language: "auto")
        b.folderID = "eng"
        var c = Meeting.new(title: "C", language: "auto")
        c.folderID = "prod"
        let loose = Meeting.new(title: "Loose", language: "auto")
        #expect(MeetingLibrary.folderCounts(from: [a, b, c, loose]) == ["eng": 2, "prod": 1])
    }

    @Test func selectedMeetingHasNoInspectorOccupant() {
        let destinations: [SidebarDestination] = [.home, .notes]
        let widths: [CGFloat] = [1120, 1279, 1280, 1440]
        for destination in destinations {
            for width in widths {
                #expect(
                    AppNavigation.inspectorKind(
                        destination: destination,
                        dictationShowsInspector: false,
                        windowWidth: width) == .none)
                #expect(
                    AppNavigation.inspectorKind(
                        destination: destination,
                        dictationShowsInspector: true,
                        windowWidth: width) == .none)
            }
        }
    }

    @Test func selectedMeetingOpensTheMeetingInspector() {
        let destinations: [SidebarDestination] = [.home, .notes]
        for destination in destinations {
            for width: CGFloat in [960, 1120, 1280] {
                #expect(
                    AppNavigation.inspectorKind(
                        destination: destination,
                        dictationShowsInspector: false,
                        windowWidth: width,
                        meetingSelected: true) == .meeting)
            }
        }
    }

    @Test func dictationDestinationWinsOverASelectedMeeting() {
        #expect(
            AppNavigation.inspectorKind(
                destination: .dictation,
                dictationShowsInspector: false,
                windowWidth: 1440,
                meetingSelected: true) == .dictationIdle)
        #expect(
            AppNavigation.inspectorKind(
                destination: .dictation,
                dictationShowsInspector: true,
                windowWidth: 1440,
                meetingSelected: true) == .dictationLive)
        #expect(
            AppNavigation.inspectorKind(
                destination: .dictation,
                dictationShowsInspector: true,
                windowWidth: 1120,
                meetingSelected: true) == .dictationLive)
    }

    @Test func idleDictationInspectorIsAvailableAtEveryWidth() {
        for width: CGFloat in [1120, 1279, 1280, 1440] {
            #expect(
                AppNavigation.inspectorKind(
                    destination: .dictation,
                    dictationShowsInspector: false,
                    windowWidth: width) == .dictationIdle)
        }
    }

    @Test func liveDictationInspectorIsAvailableAtEveryWidth() {
        for width: CGFloat in [960, 1120, 1279, 1280, 1440] {
            #expect(
                AppNavigation.inspectorKind(
                    destination: .dictation,
                    dictationShowsInspector: true,
                    windowWidth: width) == .dictationLive)
        }
    }

    @Test func inspectorToggleStaysInLibraryTitlebars() {
        for destination in SidebarDestination.appDestinations {
            #expect(AppNavigation.showsInspectorToggle(destination: destination))
        }
        #expect(!AppNavigation.showsInspectorToggle(destination: .settings))
        #expect(AppNavigation.inspectorToggleEnabled(kind: .dictationIdle))
        #expect(AppNavigation.inspectorToggleEnabled(kind: .dictationLive))
        #expect(AppNavigation.inspectorToggleEnabled(kind: .meeting))
        #expect(!AppNavigation.inspectorToggleEnabled(kind: .none))
    }

    @Test func librarySearchPendingIsNotAnEmptyState() {
        #expect(
            LibraryListPhase.resolve(isEmpty: false, isSearching: true, searchInFlight: true)
                == .rows)
        #expect(
            LibraryListPhase.resolve(isEmpty: true, isSearching: true, searchInFlight: true)
                == .pending)
        #expect(
            LibraryListPhase.resolve(isEmpty: true, isSearching: true, searchInFlight: false)
                == .empty)
        #expect(
            LibraryListPhase.resolve(isEmpty: true, isSearching: false, searchInFlight: false)
                == .empty)
    }

    @Test func dictationInspectorPhasesExcludeIdleAndDone() {
        #expect(AppNavigation.dictationShowsInspector(.preparing))
        #expect(AppNavigation.dictationShowsInspector(.listening))
        #expect(AppNavigation.dictationShowsInspector(.processing))
        #expect(AppNavigation.dictationShowsInspector(.failed("mic busy")))
        #expect(!AppNavigation.dictationShowsInspector(.idle))
        #expect(!AppNavigation.dictationShowsInspector(.done))
    }

    @Test func durationLabelIsHonestAboutMissingTimes() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(MeetingLibrary.durationLabel(from: nil, to: start) == nil)
        #expect(MeetingLibrary.durationLabel(from: start, to: start.addingTimeInterval(75)) == "1:15")
        #expect(
            MeetingLibrary.durationLabel(from: start, to: start.addingTimeInterval(3661))
                == "1:01:01")
    }

    @Test func searchUsesLiveResultsOnlyWhileSearchingAndDropsSupersededQueries() {
        let live = Meeting.new(title: "Live library", language: "auto")
        let stale = Meeting.new(title: "Stale search", language: "auto")
        #expect(!MeetingLibrary.isSearching("  \n"))
        #expect(MeetingLibrary.isSearching("ship"))
        #expect(
            !MeetingLibrary.acceptSearch(
                finishedQuery: "old", currentQuery: "new", cancelled: false))
        #expect(
            !MeetingLibrary.acceptSearch(
                finishedQuery: "q", currentQuery: "q", cancelled: true))
        #expect(
            MeetingLibrary.acceptSearch(
                finishedQuery: "q", currentQuery: "q", cancelled: false))
    }

    @Test func emptyCopyMatchesActiveFilterFolderAndSearch() {
        let search = LibraryCopy.emptyCopy(
            isSearching: true, query: "alpha", folderName: "Eng")
        #expect(search.icon == "magnifyingglass")
        #expect(search.title == "No results for \"alpha\"")
        #expect(search.message == nil)
        #expect(!search.showsQuickNote && !search.showsRecord)

        let folder = LibraryCopy.emptyCopy(isSearching: false, query: "", folderName: "Eng")
        #expect(folder.title == "No meetings in this project")

        let home = LibraryCopy.emptyCopy(isSearching: false, query: "", folderName: nil)
        #expect(home.title == "No meetings yet")
        #expect(home.showsQuickNote && home.showsRecord)
    }
}
