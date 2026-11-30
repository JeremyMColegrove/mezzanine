import SwiftUI
import Testing
@testable import DesignSystem

/// App Store "Sufficient Contrast": text must read at 4.5:1 (WCAG AA) by default. Every text
/// colour is checked against every ground it is drawn on, so a palette change can't slip below.
@Suite struct PaletteContrastTests {
    /// Grounds text sits on. Glass and the player panel are translucent: checked as composited
    /// over the darkest ground behind them (the app background, black video).
    static let grounds: [(String, RGB)] = [
        ("background", RGB(Palette.background)),
        ("surface", RGB(Palette.surface)),
        ("raised", RGB(Palette.raised)),
        ("glass", RGB(Palette.glass).over(RGB(Palette.background))),
        ("panel", RGB(Palette.panel).over(RGB(Palette.videoBackground))),
    ]

    static let texts: [(String, RGB)] = [
        ("text", RGB(Palette.text)),
        ("textBody", RGB(Palette.textBody)),
        ("textSecondary", RGB(Palette.textSecondary)),
        ("textTertiary", RGB(Palette.textTertiary)),
        ("accent", RGB(Palette.accent)),
        ("error", RGB(Palette.error)),
        ("success", RGB(Palette.success)),
    ]

    @Test func everyTextColourReadsOnEveryGround() {
        for (textName, text) in Self.texts {
            for (groundName, ground) in Self.grounds {
                let ratio = text.contrast(with: ground)
                #expect(ratio >= 4.5, "\(textName) on \(groundName): \(ratio)")
            }
        }
    }

    @Test func buttonLabelsReadOnTheirFills() {
        #expect(RGB(Palette.onAccent).contrast(with: RGB(Palette.accent)) >= 4.5)
        #expect(RGB(Palette.onPrimary).contrast(with: RGB(Palette.primaryFill)) >= 4.5)
    }
}

/// An sRGB colour with alpha, for contrast maths.
struct RGB {
    var r, g, b, a: Double

    init(_ color: Color) {
        let resolved = color.resolve(in: EnvironmentValues())
        // `Color.Resolved` components are linear; contrast maths wants gamma-encoded sRGB.
        func encode(_ linear: Float) -> Double {
            let l = Double(linear)
            return l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1 / 2.4) - 0.055
        }
        r = encode(resolved.linearRed); g = encode(resolved.linearGreen); b = encode(resolved.linearBlue)
        a = Double(resolved.opacity)
    }

    init(r: Double, g: Double, b: Double) { (self.r, self.g, self.b, a) = (r, g, b, 1) }

    /// This colour composited over an opaque one.
    func over(_ ground: RGB) -> RGB {
        RGB(r: r * a + ground.r * (1 - a), g: g * a + ground.g * (1 - a), b: b * a + ground.b * (1 - a))
    }

    /// WCAG relative luminance.
    var luminance: Double {
        func channel(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    func contrast(with other: RGB) -> Double {
        let (hi, lo) = (max(luminance, other.luminance), min(luminance, other.luminance))
        return (hi + 0.05) / (lo + 0.05)
    }
}
