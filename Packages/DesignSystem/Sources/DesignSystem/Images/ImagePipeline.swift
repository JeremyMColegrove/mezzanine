import CoreGraphics
import Foundation
import ImageIO
import os

/// Loads artwork: memory cache, then a disk cache (URLCache in Caches, which tvOS may purge), then
/// the network. Images are decoded and downsampled off the main thread, so a scrolling grid of
/// thousands of posters only ever holds screen-sized bitmaps. Requests for the same URL share one load.
///
/// Image URLs may carry a server credential in their query: they are never logged.
public actor ImagePipeline {
    public static let shared = ImagePipeline()

    private let session: URLSession
    // NSCache is thread-safe.
    private nonisolated(unsafe) let memory = NSCache<NSURL, CGImageBox>()
    private var inFlight: [URL: Task<CGImage?, Never>] = [:]
    private static let logger = Logger(subsystem: "app.streamarr", category: "DesignSystem.Images")

    public init(diskCapacity: Int = 512 * 1024 * 1024, memoryCostLimit: Int = 256 * 1024 * 1024) {
        let configuration = URLSessionConfiguration.default
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Artwork", isDirectory: true)
        configuration.urlCache = URLCache(memoryCapacity: 0, diskCapacity: diskCapacity, directory: directory)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: configuration)
        memory.totalCostLimit = memoryCostLimit
    }

    /// The image at `url`, scaled so its longer side is at most `maxPixelSize`; nil if it can't be loaded.
    public func image(for url: URL, maxPixelSize: Int) async -> CGImage? {
        let key = Self.key(url, maxPixelSize)
        if let cached = memory.object(forKey: key as NSURL) { return cached.image }
        if let task = inFlight[key] { return await task.value }
        let session = session
        let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
            do {
                let (data, response) = try await session.data(from: url)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
                return Self.decode(data, maxPixelSize: maxPixelSize)
            } catch {
                return nil
            }
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { memory.setObject(CGImageBox(image), forKey: key as NSURL, cost: image.bytesPerRow * image.height) }
        return image
    }

    /// Starts loading `url` into the memory cache (hero artwork before it shows). Low priority: it
    /// never holds up an image that is on screen.
    public nonisolated func prefetch(_ url: URL, maxPixelSize: Int) {
        guard cachedImage(for: url, maxPixelSize: maxPixelSize) == nil else { return }
        Task(priority: .utility) { _ = await self.image(for: url, maxPixelSize: maxPixelSize) }
    }

    /// The memory-cached image, without waiting (to draw a cached poster in the first frame).
    public nonisolated func cachedImage(for url: URL, maxPixelSize: Int) -> CGImage? {
        memory.object(forKey: Self.key(url, maxPixelSize) as NSURL)?.image
    }

    private static func key(_ url: URL, _ maxPixelSize: Int) -> URL {
        url.appending(queryItems: [URLQueryItem(name: "_px", value: String(maxPixelSize))])
    }

    static func decode(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// NSCache needs a class.
final class CGImageBox: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}
