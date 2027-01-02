import AppKit
import ResticBarCore

/// What the menu bar item works on: this Mac's own folders and settings, launchd, macOS and the clock of the time awake.
/// The model and the views take them from here alone. The other place is `HelperProgram`, which starts
/// the helper. So an app that is built with other files in the place of those two reaches none of them: the test copy is
/// one (`TestCopy/`).
enum Surroundings {
    static let locations = Locations()
    static let launchctl: Launchctl = SystemLaunchctl()
    static let backgroundItems: BackgroundItems = SystemBackgroundItems()
    /// Where the copies for Quick Look go: the Mac's own temporary folder, outside the home folder, so that no backup reads them.
    static let quickLookFolder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent(Locations.bundleIdentifier + ".quicklook", isDirectory: true)

    /// How many seconds the Mac has been awake since its start. It stands still while the Mac sleeps.
    static func uptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
    }

    // These two are for the test copy, and do nothing here.

    /// The model is made. The test copy's menu of states has it read everything again.
    static func started(_ model: StatusModel) {}
    /// The picture in the menu bar. The test copy writes "TEST" beside it.
    static func marked(_ picture: NSImage) -> NSImage { picture }
}
