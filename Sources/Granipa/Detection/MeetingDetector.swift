import CoreAudio
import Foundation
import Observation

enum MeetingApps {
    static let known: [(prefix: String, name: String)] = [
        ("us.zoom", "Zoom"),
        ("com.microsoft.teams", "Microsoft Teams"),
        ("com.cisco.webex", "Webex"),
        ("Cisco-Systems.Spark", "Webex"),
        ("com.google.Chrome", "a browser meeting"),
        ("com.apple.Safari", "a browser meeting"),
        // Safari captures microphone in the WebKit GPU helper, not the Safari process.
        ("com.apple.WebKit.GPU", "a browser meeting"),
        ("org.mozilla.firefox", "a browser meeting"),
        ("com.brave.Browser", "a browser meeting"),
        ("company.thebrowser.Browser", "a browser meeting"),
        ("com.microsoft.edgemac", "a browser meeting"),
    ]

    static func displayName(forBundleID bundleID: String) -> String? {
        known.first { bundleID.hasPrefix($0.prefix) }?.name
    }
}

@MainActor
@Observable
final class MeetingDetector {
    private(set) var detectedApp: String?
    private(set) var meetingAppActive = false
    @ObservationIgnored var onMeetingDetected: ((String) -> Void)?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var lastActive = false
    @ObservationIgnored private var lastAppName: String?

    func start() {
        guard pollTask == nil else { return }
        pollTask = Task {
            while !Task.isCancelled {
                // CoreAudio documents kAudioHardwarePropertyProcessObjectList
                // as a query property with no change notification, so polling
                // is the only supported option. The CoreAudio reads run
                // detached; only the state write hops back to the main actor.
                let name = await Task.detached(priority: .utility) { Self.activeMeetingApp() }.value
                guard !Task.isCancelled else { return }
                apply(active: name)
                try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        if meetingAppActive { meetingAppActive = false }
        if detectedApp != nil { detectedApp = nil }
        lastActive = false
        lastAppName = nil
    }

    func dismiss() {
        if detectedApp != nil { detectedApp = nil }
    }

    private func apply(active: String?) {
        let isActive = active != nil
        // Under @Observable, same-value writes still notify views; guard every
        // assignment so idle polling does not invalidate MainWindow every 5 s.
        if meetingAppActive != isActive {
            meetingAppActive = isActive
        }
        if let name = active {
            if !lastActive || lastAppName != name {
                if detectedApp != name { detectedApp = name }
                onMeetingDetected?(name)
            }
        } else if detectedApp != nil {
            detectedApp = nil
        }
        lastActive = isActive
        lastAppName = active
    }

    private nonisolated static func activeMeetingApp() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
            return nil
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return nil }
        var processes = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr
        else {
            return nil
        }
        let actualCount = min(count, Int(size) / MemoryLayout<AudioObjectID>.size)

        // Check the cheap boolean `IsRunningInput` first so idle processes do
        // not allocate CFString bundle IDs via CoreAudio HAL IPC every 5 s.
        for process in processes.prefix(actualCount) {
            guard boolProperty(process, kAudioProcessPropertyIsRunningInput) else { continue }
            guard
                let bundleID = stringProperty(process, kAudioProcessPropertyBundleID),
                let name = MeetingApps.displayName(forBundleID: bundleID)
            else { continue }
            return name
        }
        return nil
    }

    private nonisolated static func stringProperty(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &ref) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value = ref?.takeRetainedValue() else { return nil }
        return value as String
    }

    private nonisolated static func boolProperty(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else {
            return false
        }
        return value != 0
    }
}
