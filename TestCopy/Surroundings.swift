import AppKit
@testable import ResticBarCore

/// In the place of the app's file of this name: a made-up Mac.
enum Surroundings {
    static var locations: Locations { MadeUpMac.shared.locations }
    static var launchctl: Launchctl { MadeUpMac.shared.launchd }
    static var backgroundItems: BackgroundItems { MadeUpMac.shared.backgroundItems }
    static let quickLookFolder = URL(fileURLWithPath: Run.path("quicklook"), isDirectory: true)

    static func uptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000 + MadeUpMac.shared.laterBy
    }

    /// From here on the menu of states, or the trial, can have the app read everything again.
    static func started(_ model: StatusModel) {
        DispatchQueue.main.async {
            if let part = Run.trial { Trial.shared.start(part, with: model) } else { StatesMenu.shared.start(with: model) }
        }
    }

    /// "TEST" beside the app's own picture, so that nobody takes this for the installed app.
    static func marked(_ picture: NSImage) -> NSImage {
        let text = NSAttributedString(string: "TEST", attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .heavy), .foregroundColor: NSColor.black])
        let size = NSSize(width: picture.size.width + 4 + ceil(text.size().width), height: picture.size.height)
        let marked = NSImage(size: size, flipped: false) { _ in
            picture.draw(in: NSRect(origin: .zero, size: picture.size))
            text.draw(at: NSPoint(x: picture.size.width + 4, y: 2))
            return true
        }
        marked.isTemplate = true
        marked.accessibilityDescription = (picture.accessibilityDescription ?? "") + ", test copy"
        return marked
    }
}
