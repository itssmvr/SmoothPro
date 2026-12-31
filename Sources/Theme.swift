import SwiftUI

// Rang app icon se: cyan, violet, pink
enum Theme {
    static let ink = Color(red: 0.047, green: 0.047, blue: 0.086)
    static let surface = Color.white.opacity(0.055)
    static let line = Color.white.opacity(0.09)
    static let violet = Color(red: 0.72, green: 0.49, blue: 1)
    static let colors = [Color(red: 0, green: 0.91, blue: 1), violet, Color(red: 1, green: 0.34, blue: 0.77)]
    static let flow = LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
}

// Logo wali teen lehrein
struct Waves: View {
    struct Wave: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.midY))
            p.addCurve(to: CGPoint(x: r.maxX, y: r.midY),
                       control1: CGPoint(x: r.width * 0.35, y: r.maxY * 1.6),
                       control2: CGPoint(x: r.width * 0.65, y: -r.maxY * 0.6))
            return p
        }
    }
    var width: CGFloat
    var body: some View {
        VStack(spacing: width * 0.08) {
            ForEach(0..<3, id: \.self) { i in
                Wave().stroke(Theme.colors[i], style: StrokeStyle(lineWidth: width * 0.07, lineCap: .round))
                    .frame(width: width, height: width * 0.14)
                    .shadow(color: Theme.colors[i].opacity(0.8), radius: width * 0.07)
            }
        }.accessibilityHidden(true)
    }
}

struct FlowBar: View {
    var value: Double
    var body: some View {
        VStack(spacing: 8) {
            Text("\(Int(value * 100))%").font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Theme.flow.mask(alignment: .leading) { Capsule().frame(width: max(12, g.size.width * min(1, max(0, value)))) }
                }
            }.frame(height: 12)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}

struct FlowButton: ButtonStyle {
    var primary = true
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(primary ? Theme.ink : Color.white)
            .background {
                if primary { Capsule().fill(Theme.flow) }
                else { Capsule().fill(Theme.surface).overlay(Capsule().stroke(Theme.line)) }
            }
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1)
    }
}
