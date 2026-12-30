import Foundation

/// Where the two hands of a small clock face point for a time of day, each as a part of a full turn from twelve o'clock,
/// clockwise. The sidebar draws a backup's own time with it.
public struct ClockHands: Equatable {
    public var hour: Double
    public var minute: Double
    /// From noon on the face is filled, as the system's second clock symbol is.
    public var isFilled: Bool

    public init(hour: Int, minute: Int) {
        isFilled = ((hour % 24) + 24) % 24 >= 12
        let minutes = Double(((minute % 60) + 60) % 60)
        self.minute = minutes / 60
        // The hour hand moves on with the minutes, as on a real clock.
        self.hour = (Double(((hour % 12) + 12) % 12) + minutes / 60) / 12
    }
}
