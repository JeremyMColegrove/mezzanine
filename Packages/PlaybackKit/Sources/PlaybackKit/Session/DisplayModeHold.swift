import Foundation

/// The TV mode while the server's conversion plays: the mode the original stream asked for
/// (Dolby Vision, HDR10, its frame rate) is kept, so switching quality doesn't make the TV change
/// mode and go black for a few seconds. A conversion is SDR (Plex can't keep Dolby Vision, and
/// HDR10 would switch the TV just the same); tvOS shows SDR inside an HDR or Dolby Vision signal
/// correctly. Every title asks for the original's mode at once (`expect`), before its file opens,
/// so the TV switches while it loads rather than after the film has started.
///
/// A plain value over any mode type (`AVDisplayCriteria` on tvOS), so the rule is testable on the Mac.
struct DisplayModeHold<Mode> {
    /// The original stream's mode, kept while a conversion plays.
    private(set) var held: Mode?

    /// The original's mode, known before it has played (worked out from the file's facts): a title
    /// starting on a conversion.
    mutating func expect(original mode: Mode?) {
        held = mode
    }

    /// The stream is about to change. Call it before the playing stream stops (an engine forgets its
    /// mode then).
    /// - Parameters:
    ///   - playing: the mode the playing stream asks for (nil: none, or nothing playing).
    ///   - fromConversion: the playing stream is a conversion.
    ///   - toConversion: the next stream is a conversion.
    mutating func streamWillChange(playing: Mode?, fromConversion: Bool, toConversion: Bool) {
        if !toConversion {
            held = nil
        } else if !fromConversion {
            held = playing ?? held   // nothing playing yet: the expected original's
        }
        // A conversion replacing a conversion keeps the original's mode.
    }

    /// The mode to ask the TV for now. The original while it opens is the expected mode, until the
    /// engine knows its own (the same mode, from the opened file; or another engine's after a fallback).
    func mode(playing: Mode?, isConversion: Bool) -> Mode? {
        isConversion ? (held ?? playing) : (playing ?? held)
    }
}
