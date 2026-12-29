import Foundation
import ResticBarCore

/// What the menu bar item works on: this Mac's own folders, launchd, macOS, the network and the clock of the time awake.
/// The model and the views take them from here alone. The one other place is `BackupsWindow`, which starts the helper. So an
/// app that is built with other files in the place of those two reaches none of them.
enum Surroundings {
    static let locations = Locations()
    static let launchctl: Launchctl = SystemLaunchctl()
    static let backgroundItems: BackgroundItems = SystemBackgroundItems()
    static let web: WebTransport = SystemWebTransport()

    /// How many seconds the Mac has been awake since its start. It stands still while the Mac sleeps.
    static func uptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
    }
}
