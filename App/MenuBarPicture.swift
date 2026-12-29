import AppKit
import ResticBarCore

/// The icon's pictures: the app icon's stack of backups, in one color that the menu bar chooses. The lowest bar, the
/// newest backup, is always there, and what stands on it is the state. So the states differ by shape, not by color.
enum MenuBarPicture {
    private static let size = NSSize(width: 18, height: 16)
    /// The lowest bar, and where everything else stands above it.
    private static let newest = NSRect(x: 1, y: 0.5, width: 16, height: 5.5)
    private static let above = newest.maxY + 1
    private static let middle = size.width / 2

    /// `label` is what VoiceOver says.
    static func image(for icon: MenuState.Icon, label: String) -> NSImage {
        // Drawn anew for every display, so it is sharp on each.
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            stack(icon).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }

    private static func stack(_ icon: MenuState.Icon) -> NSBezierPath {
        let path = NSBezierPath()
        // What lies inside another shape is a hole.
        path.windingRule = .evenOdd
        path.appendRoundedRect(newest, xRadius: 2, yRadius: 2)
        path.appendOval(in: NSRect(x: 12.5, y: newest.midY - 1, width: 2, height: 2))
        switch icon {
        case .idle:
            // The two older backups, each a little smaller.
            path.appendRoundedRect(NSRect(x: middle - 6.5, y: above, width: 13, height: 4), xRadius: 1.5, yRadius: 1.5)
            path.appendRoundedRect(NSRect(x: middle - 5, y: above + 5, width: 10, height: 3.5), xRadius: 1.25, yRadius: 1.25)
        case .backingUp:
            // An arrow down onto the stack: a backup is being added.
            polygon(path, [(-1, 8.5), (1, 8.5), (1, 4.5), (4.5, 4.5), (0, 0), (-4.5, 4.5), (-1, 4.5)])
        case .problem:
            // A warning sign, with the mark cut out.
            polygon(path, [(-6, 0), (6, 0), (0, 9)])
            path.appendRect(NSRect(x: middle - 0.75, y: above + 3, width: 1.5, height: 3))
            path.appendRect(NSRect(x: middle - 0.75, y: above + 1, width: 1.5, height: 1.25))
        case .paused:
            path.appendRoundedRect(NSRect(x: middle - 4, y: above, width: 3, height: 8.5), xRadius: 0.75, yRadius: 0.75)
            path.appendRoundedRect(NSRect(x: middle + 1, y: above, width: 3, height: 8.5), xRadius: 0.75, yRadius: 0.75)
        }
        return path
    }

    /// Points from the middle and from the top of the lowest bar.
    private static func polygon(_ path: NSBezierPath, _ points: [(CGFloat, CGFloat)]) {
        for (index, point) in points.enumerated() {
            let place = NSPoint(x: middle + point.0, y: above + point.1)
            index == 0 ? path.move(to: place) : path.line(to: place)
        }
        path.close()
    }
}
