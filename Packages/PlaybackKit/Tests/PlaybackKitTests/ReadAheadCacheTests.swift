import Foundation
import Synchronization
import Testing
@testable import PlaybackKit

/// Serves `RangeServer.file` with Range support, in chunks, counting requests.
final class RangeServer: URLProtocol, @unchecked Sendable {
    static let pattern: Data = Data((0..<(3 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
    static var file: Data { pattern }
    /// Files served on other hosts ("fixture.test" for the engine test).
    static let hosts = Mutex<[String: Data]>([:])
    static let requests = Mutex<[String]>([])
    static let ignoresRange = Mutex(false)

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return host == "range.test" || hosts.withLock { $0[host] != nil }
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let range = request.value(forHTTPHeaderField: "Range") ?? "bytes=0-"
        let host = request.url?.host ?? ""
        let other = Self.hosts.withLock { $0[host] }
        if other == nil { Self.requests.withLock { $0.append(range) } }
        let start = Int(range.dropFirst("bytes=".count).split(separator: "-").first ?? "0") ?? 0
        let file = other ?? Self.file
        let ignores = other == nil && Self.ignoresRange.withLock { $0 }
        let from = ignores ? 0 : start
        guard from < file.count else {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 416, httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let headers = ignores ? ["Content-Length": "\(file.count)"]
            : ["Content-Range": "bytes \(from)-\(file.count - 1)/\(file.count)", "Content-Length": "\(file.count - from)"]
        let response = HTTPURLResponse(url: request.url!, statusCode: ignores ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var offset = from
        while offset < file.count {
            let end = min(offset + 64 * 1024, file.count)
            client?.urlProtocol(self, didLoad: file.subdata(in: offset..<end))
            offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct ReadAheadCacheTests {
    static func cache(capacity: Int = 8 << 20) throws -> ReadAheadCache {
        RangeServer.requests.withLock { $0 = [] }
        RangeServer.ignoresRange.withLock { $0 = false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RangeServer.self]
        return try ReadAheadCache(url: URL(string: "https://range.test/file.mkv")!, capacity: capacity,
                                  configuration: configuration, stallTimeout: 5)
    }

    static func readAll(_ cache: ReadAheadCache, chunk: Int = 100_000) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: chunk)
        while true {
            let count = try buffer.withUnsafeMutableBytes { try cache.read(into: $0.baseAddress!, count: chunk) }
            if count == 0 { return result }
            result.append(contentsOf: buffer[0..<count])
        }
    }

    static func read(_ cache: ReadAheadCache, at offset: Int64, count: Int) throws -> Data {
        _ = cache.seek(to: offset, whence: SEEK_SET)
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: count)
        while result.count < count {
            let n = try buffer.withUnsafeMutableBytes { try cache.read(into: $0.baseAddress!, count: count - result.count) }
            if n == 0 { break }
            result.append(contentsOf: buffer[0..<n])
        }
        return result
    }

    @Test func readsTheWholeFileInOrder() throws {
        let cache = try Self.cache()
        defer { cache.close() }
        #expect(try Self.readAll(cache) == RangeServer.file)
        #expect(cache.size() == Int64(RangeServer.file.count))
        #expect(RangeServer.requests.withLock { $0 } == ["bytes=0-"])
    }

    @Test func aSmallRingStillDeliversEverythingByPausingAndResuming() throws {
        let cache = try Self.cache(capacity: 4 << 20)   // the 4 MB minimum: pauses at 3.5 MB ahead
        defer { cache.close() }
        #expect(try Self.readAll(cache, chunk: 32_768) == RangeServer.file)
    }

    @Test func seekingBackInsideTheWindowNeedsNoRequest() throws {
        let cache = try Self.cache()
        defer { cache.close() }
        _ = try Self.read(cache, at: 0, count: 2 << 20)
        let again = try Self.read(cache, at: 1000, count: 5000)
        #expect(again == RangeServer.file.subdata(in: 1000..<6000))
        #expect(RangeServer.requests.withLock { $0 }.count == 1)
    }

    @Test func seekingFarAheadRestartsWithARange() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RangeServer.self]
        RangeServer.requests.withLock { $0 = [] }
        let cache = try ReadAheadCache(url: URL(string: "https://range.test/file.mkv")!, capacity: 4 << 20,
                                       configuration: configuration, stallTimeout: 5)
        defer { cache.close() }
        // Before anything downloads, jump to near the end.
        let tail = try Self.read(cache, at: 3_000_000, count: 10_000)
        #expect(tail == RangeServer.file.subdata(in: 3_000_000..<3_010_000))
        #expect(RangeServer.requests.withLock { $0 }.contains("bytes=3000000-"))
    }

    @Test func seekEndAndSize() throws {
        let cache = try Self.cache()
        defer { cache.close() }
        #expect(cache.size() == Int64(RangeServer.file.count))
        #expect(cache.seek(to: -10, whence: SEEK_END) == Int64(RangeServer.file.count - 10))
        #expect(try Self.read(cache, at: Int64(RangeServer.file.count - 10), count: 10) == RangeServer.file.suffix(10))
    }

    @Test func aServerWithoutRangesFailsOnlyWhenSeeking() throws {
        let cache = try Self.cache()
        RangeServer.ignoresRange.withLock { $0 = true }
        defer { cache.close() }
        #expect(throws: ReadAheadCache.CacheError.self) { try Self.read(cache, at: 2_000_000, count: 100) }
    }

    @Test func reportsSpeedAndBufferAhead() throws {
        let cache = try Self.cache()
        defer { cache.close() }
        _ = try Self.read(cache, at: 0, count: 1000)
        let deadline = Date().addingTimeInterval(5)
        while !cache.reachedEnd, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        #expect(cache.reachedEnd)
        #expect(cache.bytesAhead == Int64(RangeServer.file.count - 1000))
    }

    @Test func holdingStopsReadingAheadButNotReading() throws {
        // The smallest cache: a held read fetches up to 1 MB past the reader, well short of the
        // 3 MB file (with the default 8 MB cache it was 2 MB, and a fast local server sometimes
        // delivered the rest before the download stopped).
        let cache = try Self.cache(capacity: 4 << 20)
        defer { cache.close() }
        cache.setHeld(true)
        // Reads still get their data (and a little beyond), not the whole file.
        #expect(try Self.read(cache, at: 0, count: 100_000) == RangeServer.file.prefix(100_000))
        Thread.sleep(forTimeInterval: 0.3)
        #expect(!cache.reachedEnd)
        cache.setHeld(false)
        let deadline = Date().addingTimeInterval(5)
        while !cache.reachedEnd, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        #expect(cache.reachedEnd, "released: reads ahead to the end")
    }

    @Test func aHeldLeadLimitsWhatAHeldDownloadFetches() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RangeServer.self]
        RangeServer.requests.withLock { $0 = [] }
        let cache = try ReadAheadCache(url: URL(string: "https://range.test/file.mkv")!, capacity: 8 << 20,
                                       configuration: configuration, stallTimeout: 5, heldLead: 256 << 10)
        defer { cache.close() }
        cache.setHeld(true)
        #expect(try Self.read(cache, at: 0, count: 100_000) == RangeServer.file.prefix(100_000))
        Thread.sleep(forTimeInterval: 0.3)
        // Stops within a chunk (64 KB) of the lead past the reader.
        #expect(cache.bytesAhead <= Int64((256 << 10) + (64 << 10)))
        // Reading on past what's held still works, keeping what came before.
        #expect(try Self.read(cache, at: 500_000, count: 10_000) == RangeServer.file.subdata(in: 500_000..<510_000))
        #expect(try Self.read(cache, at: 50_000, count: 1000) == RangeServer.file.subdata(in: 50_000..<51_000))
    }

    @Test func keepsUpOnceDownloadedOrFastEnough() throws {
        let cache = try Self.cache()
        defer { cache.close() }
        cache.setHeld(true)
        _ = try Self.read(cache, at: 0, count: 1000)
        // Part of the file, and playing it would take a second: no download is that fast with
        // 1000 s to spare.
        #expect(!cache.keepsUp(duration: 1, margin: 1000))
        #expect(cache.keepsUp(duration: nil, margin: 1000), "no duration: can't tell, so don't wait")
        cache.setHeld(false)
        let deadline = Date().addingTimeInterval(5)
        while !cache.reachedEnd, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        #expect(cache.keepsUp(duration: 1, margin: 1000), "all here")
    }

    @Test func closeWakesAWaitingRead() async throws {
        let cache = try Self.cache()
        _ = cache.seek(to: Int64(RangeServer.file.count + 10), whence: SEEK_SET)
        cache.close()
        var byte: UInt8 = 0
        #expect(throws: ReadAheadCache.CacheError.stopped) { _ = try cache.read(into: &byte, count: 1) }
    }
}

/// The native engine reading a real file over HTTP through its read-ahead cache.
@MainActor
@Suite(.serialized) struct NativeReadAheadTests {
    @Test func playsAndSeeksOverHTTP() async throws {
        try #require(Fixtures.exists("multi_track.mkv"))
        RangeServer.hosts.withLock { $0["fixture.test"] = try? Data(contentsOf: Fixtures.media("multi_track.mkv")) }
        let previous = NativePipeline.cacheConfiguration
        NativePipeline.cacheConfiguration = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [RangeServer.self]
            return configuration
        }
        defer {
            NativePipeline.cacheConfiguration = previous
            RangeServer.hosts.withLock { $0["fixture.test"] = nil }
        }
        let engine = NativeEngine(muted: true)
        try await engine.load(PlayerSource(url: URL(string: "https://fixture.test/multi_track.mkv?X-Plex-Token=t")!), startAt: 0)
        #expect(engine.duration.map { $0 > 1.5 } == true)
        #expect(engine.availableAudioTracks.count == 2)
        engine.play()
        try await waitUntil("playing past 0.5 s") { engine.currentTime >= 0.5 }
        await engine.seek(to: 0.2)
        #expect(abs(engine.currentTime - 0.2) < 0.15)
        #expect(engine.bufferedAhead == .infinity, "a small file is downloaded whole")
        engine.stop()
    }
}
