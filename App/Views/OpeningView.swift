import SwiftUI

/// Shown for about a second and a half when the app starts: the icon's portrait sits in shadow,
/// then light sweeps in to finish the icon. Photos load behind it, so it never adds to the wait.
struct OpeningView: View {
    var finished: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var portrait = 0.0
    @State private var light = 0.0

    var body: some View {
        ZStack {
            Color(icon: 0x2B1A1E).ignoresSafeArea()
            IconArtwork(portrait: portrait, light: light)
                .frame(width: 180, height: 180)
                .clipShape(RoundedRectangle(cornerRadius: 40, style: .continuous))
        }
        .accessibilityHidden(true)
        .onTapGesture(perform: finished)
        .task {
            if reduceMotion {
                (portrait, light) = (1, 0.5)
            } else {
                withAnimation(.easeOut(duration: 0.3)) { portrait = 1 }
                withAnimation(.easeInOut(duration: 0.65).delay(0.25)) { light = 0.5 }
            }
            try? await Task.sleep(for: .seconds(reduceMotion ? 0.7 : 1.25))
            finished()
        }
    }
}

/// The app icon, with its light adjustable. Keep the shapes and colors in step with Design/AppIcon.swift.
struct IconArtwork: View {
    var portrait = 1.0
    /// How much of the icon is lit, from the right edge. The finished icon is 0.5.
    var light = 0.5

    var body: some View {
        ZStack {
            half(background: 0x2B1A1E, skin: 0x553229, clothes: 0x4A2B2E, portrait: portrait)
            half(background: 0xF2A65A, skin: 0x9A5530, clothes: 0xFFF1DC, portrait: 1)
                .mask { Rectangle().scaleEffect(x: light, anchor: .trailing) }
        }
    }

    private func half(background: Int, skin: Int, clothes: Int, portrait: Double) -> some View {
        ZStack {
            Color(icon: background)
            Group {
                Head().fill(Color(icon: skin))
                Shoulders().fill(Color(icon: clothes))
            }
            .opacity(portrait)
        }
    }

    private struct Head: Shape {
        func path(in rect: CGRect) -> Path {
            Path(ellipseIn: CGRect(x: 58, y: 36, width: 64, height: 64)).applying(.icon(in: rect))
        }
    }

    private struct Shoulders: Shape {
        func path(in rect: CGRect) -> Path {
            Path { p in
                p.move(to: CGPoint(x: 90, y: 111))
                p.addCurve(to: CGPoint(x: 148, y: 180), control1: CGPoint(x: 126, y: 111), control2: CGPoint(x: 146, y: 138))
                p.addLine(to: CGPoint(x: 32, y: 180))
                p.addCurve(to: CGPoint(x: 90, y: 111), control1: CGPoint(x: 34, y: 138), control2: CGPoint(x: 54, y: 111))
            }
            .applying(.icon(in: rect))
        }
    }
}

private extension CGAffineTransform {
    /// The icon is drawn on a 180-point square.
    static func icon(in rect: CGRect) -> CGAffineTransform { .init(scaleX: rect.width / 180, y: rect.height / 180) }
}

private extension Color {
    init(icon hex: Int) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}
