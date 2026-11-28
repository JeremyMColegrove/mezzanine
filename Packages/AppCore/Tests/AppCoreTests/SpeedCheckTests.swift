import Foundation
import MediaCore
import Testing
@testable import AppCore

/// A server for the speed check: answers after `answerAfter`, then sends `chunk` bytes every
/// `interval` (never answers when `answerAfter` is nil).
final class TrickleProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answerAfter: TimeInterval? = 0
    nonisolated(unsafe) static var chunk = 1_024
    nonisolated(unsafe) static var interval: TimeInterval = 0.01
    private var stopped = false
    private let queue = DispatchQueue(label: "trickle")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let delay = Self.answerAfter else { return }
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            guard !stopped, let url = request.url else { return }
            let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            send()
        }
    }

    private func send() {
        guard !stopped else { return }
        client?.urlProtocol(self, didLoad: Data(count: Self.chunk))
        queue.asyncAfter(deadline: .now() + Self.interval) { [self] in send() }
    }

    override func stopLoading() { queue.async { [self] in stopped = true } }
}

@Suite(.serialized) struct SpeedCheckTests {
    let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TrickleProtocol.self]
        return URLSession(configuration: configuration)
    }()
    let source = PlaybackSource(url: URL(string: "https://server.test/library/parts/1/file.mkv")!)

    /// Runs the check with a 0.5 s limit; returns the speed and how long it took.
    func measure() async -> (speed: Double?, took: TimeInterval) {
        let start = Date()
        let speed = await NetworkEstimates.measure(source, seconds: 0.5, session: session)
        return (speed, Date().timeIntervalSince(start))
    }

    @Test func aSlowConnectionIsCutOffOnTime() async {
        TrickleProtocol.answerAfter = 0
        TrickleProtocol.chunk = 16_384
        TrickleProtocol.interval = 0.02   // about 6.5 Mbps
        let (speed, took) = await measure()
        #expect(took < 0.8, "the limit, not the data, ends it")
        let mbps = (speed ?? 0) / 1_000_000
        #expect(mbps > 3 && mbps < 10, "measured \(mbps) Mbps")
    }

    @Test func slowConnectingCountsTowardTheLimit() async {
        TrickleProtocol.answerAfter = 0.3
        TrickleProtocol.chunk = 16_384
        TrickleProtocol.interval = 0.01
        let (speed, took) = await measure()
        #expect(took < 0.8)
        let mbps = (speed ?? 0) / 1_000_000
        #expect(mbps > 6, "connecting time isn't counted as slow transfer: \(mbps) Mbps")
    }

    @Test func noAnswerGivesUpOnTimeAsTooSlow() async {
        TrickleProtocol.answerAfter = nil
        let (speed, took) = await measure()
        #expect(speed == 0, "too slow to measure, not unknown")
        #expect(took < 0.8)
    }

    @Test func lessThanASampleInTheTimeIsMeasuredOverTheWholeTime() async {
        TrickleProtocol.answerAfter = 0
        TrickleProtocol.chunk = 1_024
        TrickleProtocol.interval = 0.05   // about 10 KB in the half second
        let (speed, took) = await measure()
        #expect(took < 0.8)
        let kbps = (speed ?? -1) / 1000
        #expect(kbps > 50 && kbps < 250, "measured \(kbps) kbps")
    }
}
