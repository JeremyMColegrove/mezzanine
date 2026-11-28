import Foundation
import MediaCore

extension SubtitleStyle {
    /// mpv properties for this style (mpv's font sizes are in pixels of a 720-line picture).
    var mpvProperties: [(String, String)] {
        let rgb = color.rgb
        func hex(_ value: Double) -> String { String(format: "%02X", Int((value * 255).rounded())) }
        var properties: [(String, String)] = [
            ("sub-font-size", String(Int((size.heightFraction * 720).rounded()))),
            ("sub-color", "#" + hex(rgb.red) + hex(rgb.green) + hex(rgb.blue)),
            ("sub-shadow-color", "#000000"),
        ]
        switch edge {
        case .outline: properties += [("sub-border-size", "2.5"), ("sub-shadow-offset", "0")]
        case .dropShadow: properties += [("sub-border-size", "0.8"), ("sub-shadow-offset", "1.5")]
        case .none: properties += [("sub-border-size", "0"), ("sub-shadow-offset", "0")]
        }
        if background == .none {
            properties += [("sub-border-style", "outline-and-shadow"), ("sub-back-color", "#00000000")]
        } else {
            // #AARRGGBB, FF opaque.
            properties += [("sub-border-style", "background-box"), ("sub-back-color", "#" + hex(background.opacity) + "000000")]
        }
        return properties
    }
}
