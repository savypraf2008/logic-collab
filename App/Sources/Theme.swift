import AppKit
import SwiftUI

/// Black, dark grey and "gamer" purple.
enum Theme {
    static let background = Color(hex: 0x07070A)     // near-black window background
    static let surface = Color(hex: 0x141419)        // cards, panels
    static let surfaceRaised = Color(hex: 0x1D1D25)  // inputs, tracks of meters/faders
    static let border = Color(hex: 0x2A2A36)
    static let purple = Color(hex: 0x9B4DFF)         // primary accent
    static let purpleBright = Color(hex: 0xC08BFF)   // hover/glow/highlights
    static let purpleDeep = Color(hex: 0x5B21B6)
    static let textSecondary = Color(hex: 0xA1A1AA)

    static let nsBackground = NSColor(srgbRed: 0x07 / 255, green: 0x07 / 255, blue: 0x0A / 255, alpha: 1)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// Dark grey rounded card with a hairline border.
struct Card: ViewModifier {
    var radius: CGFloat = 12
    var glow = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: radius)
                .strokeBorder(glow ? Theme.purple.opacity(0.7) : Theme.border, lineWidth: 1))
            .shadow(color: glow ? Theme.purple.opacity(0.35) : .clear, radius: 10)
    }
}

extension View {
    func card(radius: CGFloat = 12, glow: Bool = false) -> some View { modifier(Card(radius: radius, glow: glow)) }

    /// Applies the app theme to a window's root view.
    func themedWindow() -> some View {
        self
            .tint(Theme.purple)
            .preferredColorScheme(.dark)
            .groupBoxStyle(ThemedGroupBoxStyle())
            .background(Theme.background.ignoresSafeArea())
            .background(WindowBackgroundSetter())
    }
}

struct ThemedGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            configuration.label.font(.headline).foregroundStyle(Theme.purpleBright)
            configuration.content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// Makes the NSWindow itself black (title bar area included).
private struct WindowBackgroundSetter: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let w = view.window, w.backgroundColor != Theme.nsBackground, w.isOpaque else { return }
            w.backgroundColor = Theme.nsBackground
            w.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
