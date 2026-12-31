/// HID++ 2.0, the protocol Logitech devices speak next to their normal input.
/// Wire details follow OpenLogi (MIT, github.com/AprilNEA/OpenLogi).
enum HIDPP {
    static let longReport: UInt8 = 0x11
    static let longLength = 20
    /// "This device", when it is connected directly instead of through a receiver.
    static let deviceIndex: UInt8 = 0xFF
    /// Marks our own requests, so replies to other programs are not mistaken for ours.
    static let softwareID: UInt8 = 0x0B

    enum Feature: UInt16, CaseIterable {
        case controls = 0x1B04
        case reconnected = 0x1D4B
        case wheel = 0x2121
        case thumbWheel = 0x2150
        case dpi = 0x2201
    }

    /// Identifies a request and its reply.
    struct Call: Hashable {
        var feature: UInt8
        var function: UInt8
    }

    enum Message: Equatable {
        case reply(Call, [UInt8])
        case failure(Call)
        case event(Call, [UInt8])
    }

    static func request(_ call: Call, _ parameters: [UInt8]) -> [UInt8] {
        var report = [longReport, deviceIndex, call.feature, call.function << 4 | softwareID]
        report += parameters.prefix(longLength - report.count)
        return report + [UInt8](repeating: 0, count: longLength - report.count)
    }

    /// nil for anything that is not HID++ or answers another program.
    static func parse(_ report: [UInt8]) -> Message? {
        guard report.count == longLength, report[0] == longReport else { return nil }
        if report[2] == 0xFF {
            guard report[4] & 0x0F == softwareID else { return nil }
            return .failure(Call(feature: report[3], function: report[4] >> 4))
        }
        let call = Call(feature: report[2], function: report[3] >> 4)
        let payload = Array(report[4...])
        switch report[3] & 0x0F {
        case softwareID: return .reply(call, payload)
        case 0: return .event(call, payload)
        default: return nil
        }
    }

    static func int16(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(Int16(bitPattern: UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])))
    }

    static func bytes(_ value: UInt16) -> [UInt8] {
        [UInt8(value >> 8), UInt8(value & 0xFF)]
    }

    /// The pressed controls in a "diverted buttons" event.
    static func pressedControls(_ payload: [UInt8]) -> Set<UInt16> {
        Set(stride(from: 0, to: 8, by: 2).map { UInt16(payload[$0]) << 8 | UInt16(payload[$0 + 1]) })
            .subtracting([0])
    }

    /// Parameters that hand a control over to us, or give it back.
    static func controlReporting(_ control: UInt16, diverted: Bool, movement: Bool) -> [UInt8] {
        var flags: UInt8 = diverted ? 0b11 : 0b10
        if movement { flags |= diverted ? 0b11_0000 : 0b10_0000 }
        return bytes(control) + [flags]
    }
}
