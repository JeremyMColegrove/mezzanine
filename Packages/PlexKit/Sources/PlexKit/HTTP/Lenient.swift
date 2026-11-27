import Foundation

/// Decodes `T`, or nil if that one element is malformed, so a single bad item can't fail a whole page.
struct Failable<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

extension Array {
    func compactValues<T>() -> [T] where Element == Failable<T> {
        compactMap(\.value)
    }
}

extension Date {
    /// Plex server timestamps are Unix seconds.
    init?(plexSeconds: Int?) {
        guard let plexSeconds else { return nil }
        self.init(timeIntervalSince1970: TimeInterval(plexSeconds))
    }
}

extension TimeInterval {
    /// Plex durations and offsets are milliseconds.
    init?(plexMilliseconds: Int?) {
        guard let plexMilliseconds else { return nil }
        self = TimeInterval(plexMilliseconds) / 1000
    }
}
