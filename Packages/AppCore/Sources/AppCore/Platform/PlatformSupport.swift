#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CoreGraphics
import Foundation

/// A CGImage as the platform's image type (Now Playing artwork).
enum PlatformImage {
    #if os(macOS)
    nonisolated static func make(_ image: CGImage) -> NSImage {
        NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
    }
    #else
    nonisolated static func make(_ image: CGImage) -> UIImage {
        UIImage(cgImage: image)
    }
    #endif
}

/// Keeps the screen on while a video plays: the Apple TV screen saver (and the iPhone's auto-lock,
/// the Mac's display sleep) otherwise starts mid-film, because the app draws video itself rather
/// than through a system player that would hold the screen on.
@MainActor
enum ScreenAwake {
    #if os(macOS)
    private static var activity: NSObjectProtocol?
    #endif

    static func hold(_ hold: Bool) {
        #if os(macOS)
        if hold, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated],
                                                             reason: "Playing a video")
        } else if !hold, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
        #else
        UIApplication.shared.isIdleTimerDisabled = hold
        #endif
    }
}
