import Foundation
import MediaCore
import os

/// Debug builds: logs every time the main thread is blocked for longer than `threshold`
/// ("Main thread blocked 4870 ms"), in the Xcode console under AppCore.Hangs. While the player is
/// open, so a slow menu or focus move on Apple TV shows at once whether the app's own thread was
/// busy (a hang here) or the drawing was (no hang logged, but the screen stuttered).
///
/// A background timer asks the main queue to answer every 50 ms; an answer that comes late is the
/// length of the block. Does nothing in Release.
final class HangMonitor: @unchecked Sendable {   // `pendingSince` and `timer` are confined to `queue`.
    static let shared = HangMonitor()

    static let threshold: Duration = .milliseconds(150)
    private let queue = DispatchQueue(label: "app.mezzanine.hang-monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var pendingSince: ContinuousClock.Instant?
    private var reportedLong = false
    private static let logger = Logger(subsystem: AppLog.subsystem, category: "AppCore.Hangs")

    func start() {
        #if DEBUG
        queue.async { [self] in
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(50), leeway: .milliseconds(10))
            timer.setEventHandler { [weak self] in self?.check() }
            self.timer = timer
            timer.resume()
        }
        #endif
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            pendingSince = nil
        }
    }

    private func check() {
        let now = ContinuousClock.now
        if let since = pendingSince {
            // Still waiting: say so once if it goes on (a block that never ends is never answered).
            if !reportedLong, now - since > .seconds(2) {
                reportedLong = true
                Self.logger.error("Main thread blocked for more than 2 s (still blocked)")
            }
            return
        }
        pendingSince = now
        DispatchQueue.main.async { [weak self] in
            let answered = ContinuousClock.now
            guard let self else { return }
            queue.async { [self] in
                guard let since = pendingSince else { return }
                pendingSince = nil
                reportedLong = false
                let waited = answered - since
                if waited > Self.threshold {
                    Self.logger.error("Main thread blocked \(Int(waited / .milliseconds(1)), privacy: .public) ms")
                }
            }
        }
    }
}
 
