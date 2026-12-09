import AppKit

enum AppRelocator {
    // Pure decision so it stays testable: offer only for the launch locations
    // that actually break updates/permissions (Downloads, or the read-only
    // App Translocation mount), never for dev builds running from a checkout.
    static func shouldOffer(bundlePath: String, downloadsPath: String, declined: Bool) -> Bool {
        guard !declined, bundlePath.hasSuffix(".app") else { return false }
        if bundlePath.hasPrefix("/Applications/") { return false }
        return bundlePath.contains("/AppTranslocation/")
            || bundlePath.hasPrefix(downloadsPath + "/")
    }

    @MainActor
    static func offerMoveIfNeeded() {
        let bundleURL = Bundle.main.bundleURL
        let downloads =
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)
            .first?.path ?? "/var/empty"
        guard
            shouldOffer(
                bundlePath: bundleURL.path,
                downloadsPath: downloads,
                declined: UserDefaults.standard.bool(forKey: "declinedMoveToApplications"))
        else { return }
        let translocated = bundleURL.path.contains("/AppTranslocation/")

        let alert = NSAlert()
        alert.messageText = "Move Grañipa to the Applications folder?"
        alert.informativeText =
            "Grañipa is running from \(translocated ? "a temporary location" : "your Downloads folder"). "
            + "Apps can only keep their permissions and update automatically from the Applications folder."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else {
            UserDefaults.standard.set(true, forKey: "declinedMoveToApplications")
            return
        }

        do {
            let appsDir = URL(fileURLWithPath: "/Applications", isDirectory: true)
            let destination = appsDir.appendingPathComponent(bundleURL.lastPathComponent)
            // Copy to a sibling staging path first so a failed copy (disk full,
            // permission error) never deletes the user's previous /Applications copy.
            let staging = appsDir.appendingPathComponent(
                ".\(bundleURL.lastPathComponent).staging-\(UUID().uuidString)")
            defer {
                if FileManager.default.fileExists(atPath: staging.path) {
                    try? FileManager.default.removeItem(at: staging)
                }
            }
            try FileManager.default.copyItem(at: bundleURL, to: staging)
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(
                    destination,
                    withItemAt: staging,
                    backupItemName: nil,
                    options: [.usingNewMetadataOnly])
            } else {
                try FileManager.default.moveItem(at: staging, to: destination)
            }
            // The translocated mount hides the original path, so only clean up
            // the Downloads copy when we can actually see it.
            if !translocated {
                try? FileManager.default.trashItem(at: bundleURL, resultingItemURL: nil)
            }
            relaunch(at: destination)
        } catch {
            let failure = NSAlert()
            failure.messageText = "Could not move Grañipa"
            failure.informativeText =
                "\(error.localizedDescription)\n\nDrag Grañipa.app to the Applications folder manually, then relaunch it."
            failure.runModal()
        }
    }

    @MainActor
    private static func relaunch(at url: URL) {
        // A detached shell outlives this process; pass the path as positional
        // parameter $1 so special characters in bundle names are never interpreted.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.5; exec /usr/bin/open \"$1\"", "_", url.path]
        try? process.run()
        NSApp.terminate(nil)
    }
}
