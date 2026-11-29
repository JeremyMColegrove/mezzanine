import os

/// Logger subsystem shared by every Streamarr module; each module uses its own category.
public enum StreamarrLog {
    public static let subsystem = "app.streamarr"
    /// Intervals and events for Instruments' Points of Interest lane (no cost unless recording).
    public static let signposter = OSSignposter(subsystem: subsystem, category: .pointsOfInterest)
}

extension OSSignposter {
    /// `withIntervalSignpost` for async work: one Points of Interest interval around `body`.
    public func interval<T>(_ name: StaticString, isolation: isolated (any Actor)? = #isolation,
                            _ body: () async throws -> T) async rethrows -> T {
        let state = beginInterval(name, id: makeSignpostID())
        defer { endInterval(name, state) }
        return try await body()
    }
}
