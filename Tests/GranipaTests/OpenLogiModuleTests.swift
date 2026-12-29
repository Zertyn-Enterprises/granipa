import Foundation
import Testing

@testable import Granipa

@Suite struct OpenLogiModuleTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("openlogi-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func alteredDownloadInstallsNothing() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("image.dmg")
        try Data("not OpenLogi".utf8).write(to: image)
        let app = folder.appendingPathComponent("OpenLogi.app")
        #expect(throws: OpenLogiModule.Failure.checksum) {
            try OpenLogiModule.install(image: image, to: app)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["image.dmg"])
    }

    @Test func existingAppIsNeverOverwritten() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: OpenLogiModule.Failure.alreadyExists) {
            try OpenLogiModule.install(image: folder.appendingPathComponent("image.dmg"), to: folder)
        }
    }

    @Test func validSignatureFromAnotherDeveloperIsRejected() {
        #expect(throws: OpenLogiModule.Failure.signature) {
            try OpenLogiModule.verifySignature(
                of: URL(fileURLWithPath: "/System/Applications/Calculator.app"))
        }
    }

    @Test func anotherAppIsNotReportedAsInstalled() {
        #expect(
            OpenLogiModule.installedVersion(
                at: URL(fileURLWithPath: "/System/Applications/Calculator.app")) == nil)
    }
}
