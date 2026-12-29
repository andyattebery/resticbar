import Foundation
import ResticBarCore

/// What the menu bar item works on: this Mac's own folders and settings, launchd, macOS and the clock of the time awake.
/// The model and the views take them from here alone. The other places are `HelperProgram` and `BackupsWindow`, which start
/// the helper. So an app that is built with other files in the place of those three reaches none of them.
enum Surroundings {
    static let locations = Locations()
    static let launchctl: Launchctl = SystemLaunchctl()
    static let backgroundItems: BackgroundItems = SystemBackgroundItems()

    /// How many seconds the Mac has been awake since its start. It stands still while the Mac sleeps.
    static func uptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
    }
}
