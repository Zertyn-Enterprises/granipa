import Foundation
import Testing

@testable import Granipa

/// Trying the app out never disturbs the person at the Mac. Using it is
/// unchanged.
@Suite struct RehearsalTests {
    private static let app = "/Applications/Grañipa.app/Contents/MacOS/Granipa"

    @Test func theTestSuiteIsARehearsalAndTheAppIsNot() {
        #expect(Rehearsal.isActive)
        #expect(!Rehearsal.isActive(arguments: [Self.app], environment: [:]))
        #expect(!Rehearsal.isActive(arguments: [], environment: [:]))
    }

#if DEBUG
    @Test func onlyAnHonoredLaunchWithInventedDataIsARehearsal() {
        let isolated = ["CFFIXED_USER_HOME": "/private/tmp/granipa-v2-fixture.test"]
        for fixture in V2Fixture.allCases {
            let arguments = [Self.app, V2FixtureRuntime.flag, fixture.rawValue]
            #expect(Rehearsal.isActive(arguments: arguments, environment: isolated))
            #expect(!Rehearsal.isActive(arguments: arguments, environment: [:]))
        }
        #expect(!Rehearsal.isActive(arguments: [Self.app], environment: isolated))
    }

    @Test @MainActor func aPlayerIsBornMutedHereAndAudibleInTheApp() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-rehearsal-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        // Silence, because the second player is the app's and would be heard.
        try TestMeetingAudio.writeSilence(to: url, seconds: 30)

        for (player, muted) in [
            (MeetingPlaybackController(), true),
            (MeetingPlaybackController(isMuted: false), false),
        ] {
            player.load(micPath: url.path, systemPath: nil)
            for _ in 0..<400 where player.state != .ready {
                try await Task.sleep(for: .milliseconds(10))
            }
            player.play()
            for _ in 0..<400 where player.isPlayerMutedForTesting == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(player.isPlayerMutedForTesting == muted)
            player.stopAndRelease()
        }
    }
#endif

    @Test func keysReachTheKeychainOnlyInTheApp() {
        #expect(KeychainStore.vault(rehearsal: false) is SystemKeychain)
        #expect(KeychainStore.vault(rehearsal: true) is MemoryVault)
    }

    @Test func keysSavedInARehearsalWorkAndStayInMemory() {
        let account = "rehearsal-\(UUID().uuidString)"
        #expect(KeychainStore.get(account: account) == nil)
        #expect(KeychainStore.set("invented", account: account))
        #expect(KeychainStore.get(account: account) == "invented")
        KeychainStore.delete(account: account)
        #expect(KeychainStore.get(account: account) == nil)
    }
}
