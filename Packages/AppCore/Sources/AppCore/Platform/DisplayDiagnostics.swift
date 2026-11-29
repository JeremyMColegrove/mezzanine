#if os(macOS)
import AppKit
#endif
import Foundation

/// The displays and on-screen windows, for the player's diagnostics report (macOS; empty elsewhere).
enum DisplayDiagnostics {
    @MainActor
    static func report() -> String {
        var report = ""
        #if os(macOS)
        // The refresh rate decides how evenly film frames land (23.976 fps on 60 Hz is uneven by nature).
        report += "\n\nDisplays:"
        for screen in NSScreen.screens {
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            let mode = id.flatMap { CGDisplayCopyDisplayMode($0) }
            report += "\n  \(screen.localizedName): \(mode.map { String(format: "%.3f Hz", $0.refreshRate) } ?? "? Hz") now"
                + ", up to \(screen.maximumFramesPerSecond) fps, EDR headroom \(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)"
                + (screen.minimumRefreshInterval != screen.maximumRefreshInterval ? " (variable refresh / ProMotion)" : "")
                + (screen == NSScreen.main ? " [key window]" : "")
        }
        // Anything else on screen (floating windows, banners, overlays) makes the system composite
        // the screen, taking the video off its direct path; frames can drop then.
        report += "\n\nOn-screen windows (front to back):"
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows {
            let owner = window[kCGWindowOwnerName as String] as? String ?? "?"
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            let alpha = window[kCGWindowAlpha as String] as? Double ?? 1
            let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
            let name = window[kCGWindowName as String] as? String
            report += "\n  \(owner)\(name.map { " \"\($0)\"" } ?? ""), layer \(layer), alpha \(alpha), \(bounds)"
        }
        #endif
        return report
    }
}
