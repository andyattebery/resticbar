import Foundation
import XCTest
@testable import ResticBarCore

/// What the tests of the window's types share: a calendar and a locale that don't follow the Mac, and made-up lines.
enum WindowTest {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static let locale = Locale(identifier: "en_US")
    static let home = "/data/alex"

    static func snapshot(_ id: String, _ time: String, paths: [String] = ["/data/alex"], files: Int? = nil) -> SnapshotInfo {
        SnapshotInfo(id: id, time: at(time), paths: paths, hostname: "example-mac", shortId: String(id.prefix(8)), dataAdded: files.map { $0 * 10 },
                     totalFilesProcessed: files, totalBytesProcessed: files.map { $0 * 1000 })
    }

    static var settings: Settings {
        madeUpSettings(sets: [("home", "Home", ["/data/alex"]), ("containers", "Containers", ["/data/alex/Library/Containers"])])
    }

    static func item(_ path: String, _ kind: ItemKind = .file, size: Int? = nil, modified: String = "2026-12-24T15:02:00Z") -> HelperLine {
        var line = HelperLine(.item, path: path)
        line.kind = kind
        line.size = kind == .file ? size ?? 4 : nil
        line.modified = modified
        return line
    }
}

/// A disk that has what a test says.
struct FakeDisk: DiskLook {
    var there: [String: DiskItem] = [:]
    var unknown: Set<String> = []

    func look(_ path: String) -> DiskAnswer {
        if unknown.contains(path) { return .unknown }
        return there[path].map { .there($0) } ?? .missing
    }
}
