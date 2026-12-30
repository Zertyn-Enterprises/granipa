import LogitechKit
import SwiftUI

/// A part of the mouse the person can press, with everything it can trigger.
enum MousePart: CaseIterable {
    case wheelButton, thumbWheel, forward, back, gesture

    var title: String {
        switch self {
        case .wheelButton: "Button behind the wheel"
        case .thumbWheel: "Thumb wheel"
        case .forward: "Forward button"
        case .back: "Back button"
        case .gesture: "Gesture button"
        }
    }

    var controls: [LogitechControl] {
        switch self {
        case .wheelButton: [.wheelButton]
        case .thumbWheel: [.thumbWheel]
        case .forward: [.forward]
        case .back: [.back]
        case .gesture: [.gestureClick, .gestureUp, .gestureDown, .gestureLeft, .gestureRight]
        }
    }

    fileprivate var center: CGPoint {
        switch self {
        case .wheelButton: CGPoint(x: 141, y: 122)
        case .thumbWheel: CGPoint(x: 74, y: 128)
        case .forward: CGPoint(x: 66, y: 170)
        case .back: CGPoint(x: 58, y: 206)
        case .gesture: CGPoint(x: 38, y: 250)
        }
    }

    fileprivate var size: CGSize {
        switch self {
        case .wheelButton: CGSize(width: 18, height: 24)
        case .thumbWheel: CGSize(width: 16, height: 38)
        case .forward, .back: CGSize(width: 15, height: 32)
        case .gesture: CGSize(width: 30, height: 42)
        }
    }

    fileprivate var angle: Angle {
        switch self {
        case .wheelButton: .zero
        case .thumbWheel: .degrees(4)
        case .forward: .degrees(12)
        case .back: .degrees(16)
        case .gesture: .degrees(-8)
        }
    }
}

/// The mouse from above. Every coloured part opens its own menu.
struct MouseDiagram<PartMenu: View>: View {
    @Binding var highlighted: MousePart?
    let parts: [MousePart]
    @ViewBuilder let menu: (MousePart) -> PartMenu

    var body: some View {
        ZStack(alignment: .topLeading) {
            MouseBody()
                .fill(LinearGradient(
                    colors: [Color.white.opacity(0.13), Color.white.opacity(0.05)],
                    startPoint: .topTrailing, endPoint: .bottomLeading))
            MouseBody().stroke(Color.white.opacity(0.2), lineWidth: 1)
            MouseSeams().stroke(Color.white.opacity(0.13), lineWidth: 1)
            Capsule()
                .fill(Color.white.opacity(0.16))
                .overlay(Capsule().stroke(Color.white.opacity(0.24), lineWidth: 1))
                .frame(width: 17, height: 48)
                .position(x: 141, y: 74)
            ForEach(parts, id: \.self, content: hotspot)
        }
        .frame(width: 230, height: 330)
    }

    private func hotspot(_ part: MousePart) -> some View {
        let on = highlighted == part
        return Menu { menu(part) } label: {
            Capsule(style: .circular)
                .fill(on ? Theme.accent : Theme.accent.opacity(0.4))
                .overlay(
                    Capsule(style: .circular)
                        .strokeBorder(Theme.accentLight.opacity(on ? 1 : 0.6), lineWidth: 1))
                .frame(width: part.size.width, height: part.size.height)
                .rotationEffect(part.angle)
                .padding(5)
                .contentShape(Rectangle())
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .onHover { inside in
            if inside { highlighted = part } else if highlighted == part { highlighted = nil }
        }
        .help(part.title)
        .accessibilityLabel(part.title)
        .position(part.center)
    }
}

private struct MouseBody: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 78, y: 66))
        path.addCurve(
            to: CGPoint(x: 142, y: 10), control1: CGPoint(x: 82, y: 26), control2: CGPoint(x: 108, y: 10))
        path.addCurve(
            to: CGPoint(x: 212, y: 88), control1: CGPoint(x: 188, y: 10), control2: CGPoint(x: 209, y: 42))
        path.addCurve(
            to: CGPoint(x: 206, y: 242), control1: CGPoint(x: 217, y: 142), control2: CGPoint(x: 217, y: 196))
        path.addCurve(
            to: CGPoint(x: 128, y: 320), control1: CGPoint(x: 196, y: 292), control2: CGPoint(x: 166, y: 320))
        path.addCurve(
            to: CGPoint(x: 38, y: 290), control1: CGPoint(x: 90, y: 320), control2: CGPoint(x: 58, y: 312))
        path.addCurve(
            to: CGPoint(x: 14, y: 236), control1: CGPoint(x: 22, y: 274), control2: CGPoint(x: 12, y: 256))
        path.addCurve(
            to: CGPoint(x: 60, y: 146), control1: CGPoint(x: 18, y: 200), control2: CGPoint(x: 50, y: 190))
        path.addCurve(
            to: CGPoint(x: 78, y: 66), control1: CGPoint(x: 66, y: 120), control2: CGPoint(x: 74, y: 100))
        path.closeSubpath()
        return path
    }
}

/// The split between the main buttons and the edge of the thumb rest.
private struct MouseSeams: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 141, y: 10))
        path.addLine(to: CGPoint(x: 141, y: 48))
        path.move(to: CGPoint(x: 141, y: 137))
        path.addLine(to: CGPoint(x: 141, y: 158))
        path.move(to: CGPoint(x: 92, y: 158))
        path.addQuadCurve(to: CGPoint(x: 213, y: 158), control: CGPoint(x: 152, y: 172))
        path.move(to: CGPoint(x: 94, y: 70))
        path.addCurve(
            to: CGPoint(x: 70, y: 306), control1: CGPoint(x: 88, y: 160), control2: CGPoint(x: 92, y: 250))
        return path
    }
}
