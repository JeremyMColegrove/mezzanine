import CoreGraphics
import Foundation
import Testing
@testable import PlaybackKit

/// libass rendering (the native engine's styled ASS). The sidecar fixture is one yellow line at
/// the top (`\an8`) from 0.2 s to 1.8 s, with an italic word.
@Suite struct ASSSubtitlesTests {
    static let canvas = CGSize(width: 1280, height: 720)

    func sidecar() throws -> ASSSubtitles {
        let subtitles = ASSSubtitles()
        subtitles.prepare(fonts: [], videoSize: Self.canvas)
        try subtitles.addSidecar("x", data: Data(contentsOf: Fixtures.media("sidecar.en.ass")))
        return subtitles
    }

    @Test func drawsTheLineWhereAndHowTheScriptSays() throws {
        let subtitles = try sidecar()
        let images = try #require(subtitles.render(.sidecar("x"), at: 1, canvas: Self.canvas))
        #expect(!images.isEmpty)
        let frame = images.map(\.frame).reduce(images[0].frame) { $0.union($1) }
        #expect(frame.minY < 0.2, "top aligned, not at the bottom: \(frame)")
        #expect(abs(frame.midX - 0.5) < 0.1, "centred: \(frame)")
        #expect(frame.width > 0.2, "a full line of text: \(frame)")
        // Drawn at the canvas's pixel size (sharp), not scaled.
        let picture = images[0]
        #expect(abs(CGFloat(picture.image.width) - picture.frame.width * Self.canvas.width) < 1)
        #expect(Self.hasYellow(picture.image), "the style's yellow fill")
    }

    @Test func nothingOutsideTheEventAndNoRedrawWhenNothingChanged() throws {
        let subtitles = try sidecar()
        #expect(subtitles.render(.sidecar("x"), at: 0.1, canvas: Self.canvas) == [])
        #expect(subtitles.render(.sidecar("x"), at: 0.15, canvas: Self.canvas) == nil, "unchanged")
        #expect(subtitles.render(.sidecar("x"), at: 1, canvas: Self.canvas)?.isEmpty == false)
        #expect(subtitles.render(.sidecar("x"), at: 1.2, canvas: Self.canvas) == nil, "the same line")
        #expect(subtitles.render(.sidecar("x"), at: 1.2, canvas: Self.canvas, force: true)?.isEmpty == false)
        #expect(subtitles.render(.sidecar("x"), at: 1.2, canvas: CGSize(width: 1920, height: 1080))?.isEmpty == false,
                "a new size redraws")
        #expect(subtitles.render(.sidecar("x"), at: 2, canvas: CGSize(width: 1920, height: 1080)) == [])
    }

    @Test func embeddedEventsFromChunks() throws {
        let subtitles = ASSSubtitles()
        let header = try String(contentsOf: Fixtures.media("sidecar.en.ass"), encoding: .utf8)
            .components(separatedBy: "[Events]")[0] + "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
        subtitles.prepare(fonts: [], videoSize: Self.canvas)
        subtitles.addEmbedded(3, header: Data(header.utf8))
        #expect(subtitles.hasEmbedded(3))
        let chunk = Array("0,0,Default,,0,0,0,,Hello there".utf8)
        for _ in 0..<2 {   // read again after a seek: not doubled
            chunk.withUnsafeBufferPointer { subtitles.process(3, data: $0.baseAddress!, size: $0.count, start: 5, duration: 2) }
        }
        #expect(subtitles.render(.embedded(3), at: 4, canvas: Self.canvas) == [])
        let images = try #require(subtitles.render(.embedded(3), at: 6, canvas: Self.canvas))
        #expect(!images.isEmpty)
        #expect(subtitles.render(.embedded(3), at: 7.5, canvas: Self.canvas) == [])
    }

    @Test func aBrokenSidecarThrows() {
        #expect(throws: PlaybackError.self) {
            try ASSSubtitles().addSidecar("bad", data: Data())
        }
    }

    @Test func masksThatTouchAreDrawnTogether() {
        let rects = [CGRect(x: 100, y: 600, width: 400, height: 50),   // bottom line, fill
                     CGRect(x: 98, y: 598, width: 404, height: 54),    // its outline
                     CGRect(x: 100, y: 20, width: 300, height: 50),    // a sign at the top
                     CGRect(x: 105, y: 656, width: 380, height: 50)]   // second bottom line, 4 px below
        let groups = ASSSubtitles.groups(rects)
        #expect(groups.map(\.members) == [[0, 1, 3], [2]])
    }

    static func hasYellow(_ image: CGImage) -> Bool {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        return stride(from: 0, to: pixels.count, by: 4).contains { index in
            pixels[index + 3] > 200 && pixels[index] > 200 && pixels[index + 1] > 200 && pixels[index + 2] < 60
        }
    }
}
