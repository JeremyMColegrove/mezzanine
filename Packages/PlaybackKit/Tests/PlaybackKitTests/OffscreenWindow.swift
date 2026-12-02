#if os(macOS)
import AppKit
import Testing

/// A window for tests that need the window server to composite a layer (an
/// AVSampleBufferDisplayLayer only shows frames inside a window), placed far outside every screen:
/// nothing appears, it never takes focus, and the test process gets no Dock icon.
@MainActor
enum OffscreenWindow {
    static func hosting(_ layer: CALayer, size: CGSize = CGSize(width: 640, height: 360)) -> NSWindow {
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -40_000, y: -40_000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
        window.contentView?.wantsLayer = true
        layer.frame = window.contentView?.bounds ?? .zero
        window.contentView?.layer?.addSublayer(layer)
        window.orderFrontRegardless()
        if NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) {
            Issue.record("test window \(window.frame) is on a screen")
        }
        return window
    }
}
#endif
