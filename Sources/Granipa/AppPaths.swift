import Foundation

enum AppPaths {
    static func supportDirectory() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = support.appendingPathComponent("Granipa", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func clipboardDirectory() throws -> URL {
        let dir = try supportDirectory().appendingPathComponent("clipboard", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Returns the root audio directory without creating it on disk.
    static func audioRootURL() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )
        return support
            .appendingPathComponent("Granipa", isDirectory: true)
            .appendingPathComponent("audio", isDirectory: true)
    }

    /// Returns the audio directory path without creating it on disk.
    static func audioDirectoryURL(meetingID: String) throws -> URL {
        try audioRootURL().appendingPathComponent(meetingID, isDirectory: true)
    }

    /// Outside audio/, so audio retention never removes these.
    static func transcriptBackupDirectory(create: Bool = true) throws -> URL {
        let dir = try supportDirectory()
            .appendingPathComponent("transcript-backups", isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func audioDirectory(meetingID: String) throws -> URL {
        let dir = try supportDirectory()
            .appendingPathComponent("audio", isDirectory: true)
            .appendingPathComponent(meetingID, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
