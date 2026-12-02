import Foundation

/// How often a progress bar needs drawing while a song plays: as often as its fill moves by a
/// whole pixel, and no more. A thin bar under a long song moves a pixel every few hundred
/// milliseconds, so redrawing it at the screen's 120 Hz would draw the same picture again and
/// again; a short song on a wide bar moves faster than the screen refreshes, and gets every frame.
public enum ProgressCadence {
    /// The least time between redraws, or nil for every frame the screen draws.
    /// - Parameters:
    ///   - duration: the song's length, in seconds.
    ///   - length: the bar's length, in points.
    ///   - scale: pixels to a point on the screen it's drawn on.
    ///   - showsTimes: whether whole seconds are shown beside it, which change once a second.
    public static func interval(duration: TimeInterval, length: CGFloat, scale: CGFloat, showsTimes: Bool) -> TimeInterval? {
        let timeLimit: TimeInterval? = showsTimes ? 1 : nil
        let pixels = Double(length * scale)
        guard duration.isFinite, duration > 0, pixels.isFinite, pixels >= 1 else { return timeLimit }
        let perPixel = duration / pixels
        // Faster than any screen redraws: every frame.
        guard perPixel >= 1.0 / 120 else { return nil }
        return min(perPixel, timeLimit ?? .infinity)
    }
}
