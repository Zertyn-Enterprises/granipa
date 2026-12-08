import Foundation

struct AudioStorageSummary: Equatable, Sendable {
    let totalBytes: Int64
    let fileCount: Int
    let meetingCount: Int

    static let empty = AudioStorageSummary(totalBytes: 0, fileCount: 0, meetingCount: 0)

    var formattedSize: String {
        AudioStorage.formatBytes(totalBytes)
    }

    var descriptionText: String {
        guard fileCount > 0 else { return "No saved audio files" }
        let countLabel = meetingCount == 1 ? "1 recording" : "\(meetingCount) recordings"
        return "\(formattedSize) across \(countLabel)"
    }
}

enum AudioStorage {
    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func inspect(rootDirectory: URL) -> AudioStorageSummary {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDirectory.path),
            let enumerator = fm.enumerator(
                at: rootDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey],
                options: [.skipsHiddenFiles])
        else { return .empty }

        let rootComponents = rootDirectory.standardizedFileURL.pathComponents.count
        var totalBytes: Int64 = 0
        var fileCount = 0
        var meetingDirs = Set<String>()

        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey]),
                values.isRegularFile == true
            else { continue }
            let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            totalBytes += max(0, size)
            fileCount += 1
            let parts = url.standardizedFileURL.pathComponents
            if parts.count > rootComponents {
                meetingDirs.insert(parts[rootComponents])
            }
        }
        return AudioStorageSummary(
            totalBytes: totalBytes,
            fileCount: fileCount,
            meetingCount: meetingDirs.count)
    }

    /// Removes `.m4a` directories for ready meetings older than `olderThanDays`
    /// (`nil` or `<= 0` removes all ready meetings' saved audio). Clears DB audio
    /// paths only when removal succeeds so transcripts and notes remain intact.
    @discardableResult
    static func purge(
        olderThanDays: Int?,
        meetings: [Meeting],
        activeMeetingID: String?,
        now: Date = .now,
        audioDirectoryForMeeting: (String) throws -> URL = AppPaths.audioDirectoryURL(meetingID:)
    ) -> (purgedIDs: [String], freedBytes: Int64) {
        let cutoff: Date? = olderThanDays.flatMap { days in
            days > 0 ? now.addingTimeInterval(-Double(days) * 86_400) : nil
        }
        let fm = FileManager.default
        var purgedIDs: [String] = []
        var freedBytes: Int64 = 0

        for meeting in meetings {
            guard meeting.status == .ready,
                meeting.id != activeMeetingID,
                meeting.audioMicPath != nil || meeting.audioSystemPath != nil
            else { continue }
            if let cutoff, (meeting.endedAt ?? meeting.createdAt) >= cutoff {
                continue
            }
            guard let dir = try? audioDirectoryForMeeting(meeting.id) else { continue }
            if fm.fileExists(atPath: dir.path) {
                let bytes = inspect(rootDirectory: dir).totalBytes
                do {
                    try fm.removeItem(at: dir)
                    freedBytes += bytes
                } catch {
                    // Keep DB pointers if removal fails so files are never orphaned.
                    continue
                }
            }
            purgedIDs.append(meeting.id)
        }
        return (purgedIDs, freedBytes)
    }
}
