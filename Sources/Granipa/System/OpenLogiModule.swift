import AppKit
import CryptoKit
import Security

/// Optional Logitech mouse support: installs and removes the OpenLogi app.
/// Nothing is bundled or downloaded until the user asks. The version is pinned
/// to the release that was audited; bump `version` and `sha256` together, and
/// only after reviewing the new release.
@MainActor
@Observable
final class OpenLogiModule {
    static let shared = OpenLogiModule()

    nonisolated static let version = "0.9.0"
    nonisolated static let sha256 =
        "308b676d94be48c8a55f4953cd81699945d0d8740da06881d986a9f289837012"
    nonisolated static let imageURL = URL(
        string: "https://github.com/AprilNEA/OpenLogi/releases/download/v\(version)/OpenLogi-v\(version)-macos-arm64.dmg")!
    nonisolated static let sourceURL = URL(string: "https://github.com/AprilNEA/OpenLogi")!
    nonisolated static let bundleID = "org.openlogi.openlogi"
    nonisolated static let requirement =
        "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"8U3ZJ258K9\""
    nonisolated static let appURL = URL(fileURLWithPath: "/Applications/OpenLogi.app")

    enum Failure: LocalizedError, Equatable {
        case download, checksum, mount, signature, alreadyExists

        var errorDescription: String? {
            switch self {
            case .download: "OpenLogi could not be downloaded from GitHub."
            case .checksum: "The download does not match the reviewed version. Nothing was installed."
            case .mount: "The OpenLogi disk image could not be opened."
            case .signature: "The OpenLogi signature is not valid. Nothing was installed."
            case .alreadyExists: "There is already an OpenLogi.app in Applications."
            }
        }
    }

    private(set) var installedVersion: String?
    private(set) var isInstalling = false
    private(set) var errorMessage: String?

    func refresh() {
        installedVersion = Self.installedVersion(at: Self.appURL)
    }

    func install() async {
        guard !isInstalling else { return }
        isInstalling = true
        errorMessage = nil
        do {
            try await Self.install(to: Self.appURL)
        } catch {
            errorMessage = error.localizedDescription
        }
        isInstalling = false
        refresh()
    }

    func remove() {
        errorMessage = nil
        // The background agent also exits by itself once its app is gone.
        for id in [Self.bundleID, "org.openlogi.agent", "org.openlogi.overlay"] {
            NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .forEach { $0.terminate() }
        }
        do {
            try FileManager.default.trashItem(at: Self.appURL, resultingItemURL: nil)
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }

    /// Two apps cannot drive the same Logitech device at once.
    static var isLogiOptionsRunning: Bool {
        ["com.logi.optionsplus", "com.logi.cp-dev-mgr"].contains {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }
    }

    nonisolated static func installedVersion(at app: URL) -> String? {
        let info = NSDictionary(
            contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleID else { return nil }
        return info?["CFBundleShortVersionString"] as? String
    }

    @concurrent
    nonisolated static func install(to destination: URL) async throws {
        let (image, response) = try await URLSession.shared.download(from: imageURL)
        defer { try? FileManager.default.removeItem(at: image) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.download }
        try install(image: image, to: destination)
    }

    nonisolated static func install(image: URL, to destination: URL) throws {
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else { throw Failure.alreadyExists }
        try verifyChecksum(of: image)

        let work = files.temporaryDirectory.appendingPathComponent("openlogi-\(UUID().uuidString)")
        let mount = work.appendingPathComponent("image")
        try files.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        guard hdiutil(["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
        else { throw Failure.mount }
        defer { _ = hdiutil(["detach", "-force", mount.path]) }

        // Only a complete, verified copy ever reaches the destination folder.
        let staging = work.appendingPathComponent("OpenLogi.app")
        try files.copyItem(at: mount.appendingPathComponent("OpenLogi.app"), to: staging)
        try verifySignature(of: staging)
        try files.moveItem(at: staging, to: destination)
    }

    nonisolated static func verifyChecksum(of file: URL) throws {
        let digest = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
        guard digest.map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw Failure.checksum
        }
    }

    nonisolated static func verifySignature(of app: URL) throws {
        var code: SecStaticCode?
        var rule: SecRequirement?
        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess,
            SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
        else { throw Failure.signature }
    }

    private nonisolated static func hdiutil(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
