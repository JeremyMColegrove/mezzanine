import Foundation
import Testing
@testable import PlaybackKit

@Suite struct SubtitleParserTests {
    func cues(_ text: String, _ format: String, encoding: String.Encoding = .utf8) throws -> [SubtitleCue] {
        try SubtitleParser.parse(try #require(text.data(using: encoding)), format: format)
    }

    @Test func srtFixture() throws {
        let cues = try SubtitleParser.parse(Data(contentsOf: Fixtures.media("sidecar.en.srt")), format: "srt")
        #expect(cues == [SubtitleCue(start: 0.2, end: 1.8, text: SubtitleText(plain: "Sidecar SRT subtitle"))])
    }

    @Test func vttFixture() throws {
        let cues = try SubtitleParser.parse(Data(contentsOf: Fixtures.media("sidecar.en.vtt")), format: "vtt")
        #expect(cues.map(\.text.plain) == ["Sidecar WebVTT subtitle"])
        #expect(cues.first?.start == 0.2)
    }

    @Test func srtMultilineCRLFAndMissingIndex() throws {
        let cues = try cues("1\r\n00:00:01,000 --> 00:00:02,500\r\nLine one\r\nLine two\r\n\r\n00:01:00.000 --> 00:01:01.000\r\nNo index\r\n", "srt")
        #expect(cues.map(\.text.plain) == ["Line one\nLine two", "No index"])
        #expect(cues.map(\.start) == [1, 60])
        #expect(cues[0].end == 2.5)
    }

    @Test func srtTagsKeepItalicAndBoldAndDropTheRest() throws {
        let cue = try #require(try cues("1\n00:00:00,000 --> 00:00:01,000\n{\\an8}<i>Hello</i> <b>there</b> <font color=\"red\">you</font>\n", "srt").first)
        #expect(cue.text.plain == "Hello there you")
        let italic = cue.text.attributed.runs.first { $0.inlinePresentationIntent == .emphasized }
        #expect(italic.map { String(cue.text.attributed[$0.range].characters) } == "Hello")
        #expect(cue.text.attributed.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
    }

    @Test func vttHeaderNotesSettingsVoicesAndEntities() throws {
        let vtt = """
        WEBVTT - with a title

        NOTE this is a comment

        STYLE
        ::cue { color: yellow }

        intro
        00:05.000 --> 00:07.000 line:0 position:20%
        <v Roger>Tom &amp; Jerry &lt;3</v>

        01:00:00.000 --> 01:00:01.000
        <c.loud>Hour</c> <00:00:00.500>mark
        """
        let cues = try cues(vtt, "vtt")
        #expect(cues.map(\.text.plain) == ["Tom & Jerry <3", "Hour mark"])
        #expect(cues.map(\.start) == [5, 3600])
    }

    @Test func vttWithoutHeaderIsEmpty() throws {
        #expect(try cues("00:01.000 --> 00:02.000\nNo header", "vtt").isEmpty)
    }

    @Test func malformedCuesAreSkipped() throws {
        let cues = try cues("1\n00:00:05,000 --> 00:00:04,000\nBackwards\n\n2\nnot a time\nText\n\n3\n00:00:01,000 --> 00:00:02,000\nGood\n", "srt")
        #expect(cues.map(\.text.plain) == ["Good"])
    }

    @Test func legacyEncodings() throws {
        let latin = try cues("1\n00:00:00,000 --> 00:00:01,000\nCafé crème, déjà vu, naïve façade\n", "srt", encoding: .windowsCP1252)
        #expect(latin.first?.text.plain == "Café crème, déjà vu, naïve façade")
        let utf16 = try cues("1\n00:00:00,000 --> 00:00:01,000\n字幕\n", "srt", encoding: .utf16)
        #expect(utf16.first?.text.plain == "字幕")
        var bom = Data([0xEF, 0xBB, 0xBF])
        bom.append(Data("WEBVTT\n\n00:01.000 --> 00:02.000\nBOM\n".utf8))
        #expect(try SubtitleParser.parse(bom, format: "vtt").first?.text.plain == "BOM")
    }

    @Test func unsupportedFormat() {
        #expect(throws: SubtitleParseError.unsupportedFormat("ass")) { try SubtitleParser.parse(Data(), format: "ass") }
    }
}

@Suite struct SubtitleTimelineTests {
    static func cue(_ start: TimeInterval, _ end: TimeInterval, _ text: String) -> SubtitleCue {
        SubtitleCue(start: start, end: end, text: SubtitleText(plain: text))
    }

    let timeline = SubtitleTimeline([cue(5, 6, "C"), cue(1, 2, "A"), cue(1.5, 10, "Long"), cue(3, 4, "B")])

    @Test func activeCues() {
        #expect(timeline.text(at: 0.5) == nil)
        #expect(timeline.text(at: 1.2)?.plain == "A")
        #expect(timeline.text(at: 1.7)?.plain == "A\nLong", "overlapping cues stack, earliest first")
        #expect(timeline.text(at: 2)?.plain == "Long", "end is exclusive")
        #expect(timeline.text(at: 5.5)?.plain == "Long\nC")
        #expect(timeline.text(at: 11) == nil)
    }

    @Test func offsetShowsLaterOrEarlier() {
        #expect(timeline.text(at: 1.2, offset: 1) == nil)
        #expect(timeline.text(at: 2.7, offset: 1)?.plain == "A\nLong")
        #expect(timeline.text(at: 0.2, offset: -1)?.plain == "A")
    }

    @Test func emptyTimeline() {
        #expect(SubtitleTimeline([]).text(at: 1) == nil)
    }
}
