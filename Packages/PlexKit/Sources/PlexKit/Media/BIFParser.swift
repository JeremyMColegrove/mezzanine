import Foundation
import MediaCore

/// Reads BIF ("base index frames", Roku's format), which Plex serves for video preview thumbnails
/// at `/library/parts/{id}/indexes/sd`.
///
/// Layout (little-endian): 8-byte magic `89 42 49 46 0D 0A 1A 0A`; UInt32 version (0); UInt32
/// picture count; UInt32 timestamp multiplier in ms (0 means 1000); reserved up to byte 64; then
/// count + 1 index entries of (UInt32 timestamp, UInt32 byte offset), the last with timestamp
/// 0xFFFFFFFF and the end offset; then the JPEGs.
enum BIFParser {
    enum ParseError: Error, Equatable {
        case notBIF
        case truncated
        case badIndex
    }

    static let magic: [UInt8] = [0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A]
    static let indexStart = 64

    static func parse(_ data: Data) throws -> PreviewThumbnails {
        let bytes = [UInt8](data)
        guard bytes.count >= indexStart, Array(bytes[0..<8]) == magic else { throw ParseError.notBIF }
        func uint32(_ offset: Int) throws -> UInt32 {
            guard offset >= 0, offset + 4 <= bytes.count else { throw ParseError.truncated }
            return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
        }
        let count = Int(try uint32(12))
        let multiplier = try uint32(16)
        let milliseconds = Double(multiplier == 0 ? 1000 : multiplier)
        // A sane upper bound: one picture a second for 24 hours.
        guard count <= 86_400 else { throw ParseError.badIndex }

        var entries: [(time: UInt32, offset: Int)] = []
        entries.reserveCapacity(count + 1)
        for index in 0...count {
            let position = indexStart + index * 8
            entries.append((try uint32(position), Int(try uint32(position + 4))))
        }
        var frames: [PreviewThumbnails.Frame] = []
        frames.reserveCapacity(count)
        for index in 0..<count {
            let start = entries[index].offset
            let end = entries[index + 1].offset
            guard start <= end, end <= bytes.count, start >= indexStart + (count + 1) * 8 else { throw ParseError.badIndex }
            guard start < end else { continue }
            frames.append(PreviewThumbnails.Frame(time: Double(entries[index].time) * milliseconds / 1000, range: start..<end))
        }
        return PreviewThumbnails(data: data, frames: frames)
    }

    /// Builds a BIF (for tests): `images` at `interval` seconds apart.
    static func make(images: [Data], intervalMilliseconds: UInt32 = 1000) -> Data {
        var data = Data(magic)
        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append(0)
        append(UInt32(images.count))
        append(intervalMilliseconds)
        data.append(Data(count: indexStart - data.count))
        var offset = UInt32(indexStart + (images.count + 1) * 8)
        for (index, image) in images.enumerated() {
            append(UInt32(index))
            append(offset)
            offset += UInt32(image.count)
        }
        append(0xFFFF_FFFF)
        append(offset)
        for image in images { data.append(image) }
        return data
    }
}
