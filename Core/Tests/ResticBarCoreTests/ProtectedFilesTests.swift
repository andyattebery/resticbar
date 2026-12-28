import XCTest
@testable import ResticBarCore

/// Which unreadable items are Apple's own files that macOS keeps closed: the rule, row by row.
final class ProtectedFilesTests: XCTestCase {
    /// A made-up home folder, written in two pieces, so that no file of this repo holds a home folder's path.
    private let home = "/Us" + "ers/alex"
    private let model = "Library/Group Containers/group.com.apple.example/Caches/a.bin"
    private let index = "Library/Metadata/CoreSpotlight/d"
    private let listed = ["Library/Metadata/CoreSpotlight"]

    /// restic's words for a file it was refused when it opened it.
    private func refused(_ path: String) -> String { "open \(path): operation not permitted" }

    /// Whether the item at this path below the home folder is one of Apple's own that macOS keeps closed.
    private func closed(_ below: String, class fileClass: Int?, list: [String] = [], message: ((String) -> String)? = nil) -> Bool {
        let path = "\(home)/\(below)"
        return ProtectedFiles.isApplesOwnAndClosed(item: path, message: (message ?? refused)(path), protectionClass: fileClass,
                                                   home: home, folders: list.map { "\(home)/\($0)" })
    }

    func testApplesOwnByAFoldersNameOrTheFilesOwn() {
        XCTAssertTrue(closed(model, class: 6))
        XCTAssertTrue(closed("Library/Containers/com.apple.Example/Data/b", class: 1))
        // The name is deeper, in another app's folder: macOS itself keeps such folders there.
        XCTAssertTrue(closed("Library/Containers/com.example.app/Data/SystemData/com.apple.example/c", class: 2))
        // The file's own name.
        XCTAssertTrue(closed("Library/Preferences/com.apple.example.plist", class: 1))
    }

    func testAFolderOfTheSettingsList() {
        XCTAssertFalse(closed(index, class: 1))
        XCTAssertTrue(closed(index, class: 1, list: listed))
        // An entry ends at a folder's name.
        XCTAssertFalse(closed("Library/Metadata/CoreSpotlightOther/d", class: 1, list: listed))
        // A listed folder replaces the name, not the class and not restic's words.
        XCTAssertFalse(closed(index, class: 3, list: listed))
        XCTAssertFalse(closed(index, class: 1, list: listed, message: { "open \($0): permission denied" }))
    }

    func testEverythingElseCounts() {
        // Another maker's, and Apple's outside Library.
        XCTAssertFalse(closed("Library/Application Support/Example/e", class: 6))
        XCTAssertFalse(closed("Documents/com.apple.example/f", class: 6))
        // Not a class that closes a file, or none given.
        for fileClass in [0, 3, 4, 5, 7] {
            XCTAssertFalse(closed(model, class: fileClass), "\(fileClass)")
        }
        XCTAssertFalse(closed(model, class: nil))
        // Refused for another reason, a folder that can't be listed, a file that was deleted meanwhile.
        XCTAssertFalse(closed(model, class: 6, message: { "open \($0): permission denied" }))
        XCTAssertFalse(closed("Library/Group Containers/group.com.apple.example/Caches", class: nil,
                              message: { "openfile for readdirnames failed: open \($0): operation not permitted" }))
        XCTAssertFalse(closed(model, class: 6, message: { "incomplete metadata for \($0): xattr.list \($0): no such file or directory" }))
        XCTAssertFalse(closed(model, class: 6, message: { "open \($0): no such file or directory" }))
        XCTAssertFalse(closed(model, class: 6, message: { "can not obtain extended attribute com.apple.example for \($0): no such file or directory" }))
        // restic's words are about another item.
        XCTAssertFalse(closed(model, class: 6, message: { _ in "open /private/tmp/other: operation not permitted" }))
        // A name that only looks like Apple's.
        for below in ["Library/xcom.apple.example/g", "Library/com.applesauce/g", "Library/not.group.com.apple.example/g",
                      "Library/group.com.applesauce/g"] {
            XCTAssertFalse(closed(below, class: 6), below)
        }
    }

    func testAnotherHomeFolderIsNotThisOne() {
        let path = home + "ander/Library/com.apple.example/h"
        XCTAssertFalse(ProtectedFiles.isApplesOwnAndClosed(item: path, message: refused(path), protectionClass: 6, home: home, folders: []))
        XCTAssertFalse(ProtectedFiles.isApplesOwnAndClosed(item: "", message: refused(""), protectionClass: 6, home: home, folders: []))
    }

    /// restic's own line for a file of class 6, as recorded.
    func testTheRecordedLine() throws {
        let recorded = "/private/tmp/resticbar-fixtures-protected/mac"
        let items: [(String, String)] = try fixtureLines("backup-protected.stderr").compactMap {
            if case .unreadable(let item, let message) = ResticOutput.parse(line: $0) { return (item, message) } else { return nil }
        }
        XCTAssertEqual(items.count, 1)
        for (item, message) in items {
            XCTAssertTrue(ProtectedFiles.isApplesOwnAndClosed(item: item, message: message, protectionClass: 6, home: recorded, folders: []))
            XCTAssertFalse(ProtectedFiles.isApplesOwnAndClosed(item: item, message: message, protectionClass: 3, home: recorded, folders: []))
        }
    }

    /// restic's own lines for a file of class 1 and one of class 2, as recorded while the screen was locked.
    func testTheRecordedLinesOnALockedScreen() throws {
        let recorded = "/private/tmp/resticbar-fixtures-locked/mac"
        let items: [(String, String)] = try fixtureLines("backup-locked-screen.stderr").compactMap {
            if case .unreadable(let item, let message) = ResticOutput.parse(line: $0) { return (item, message) } else { return nil }
        }
        XCTAssertEqual(items.map { ($0.0 as NSString).lastPathComponent }, ["class1.bin", "class2.bin"])
        for (fileClass, (item, message)) in zip([1, 2], items) {
            XCTAssertTrue(ProtectedFiles.isApplesOwnAndClosed(item: item, message: message, protectionClass: fileClass, home: recorded, folders: []))
            XCTAssertFalse(ProtectedFiles.isApplesOwnAndClosed(item: item, message: message, protectionClass: 3, home: recorded, folders: []))
        }
    }

    func testTheWordsForAClass() {
        XCTAssertEqual(ProtectedFiles.words(forClass: 6), "protection class 6: only the program that made it can open it")
        XCTAssertEqual(ProtectedFiles.words(forClass: 1), "protection class 1: closed at times, as while the screen is locked")
        XCTAssertEqual(ProtectedFiles.words(forClass: 2), "protection class 2: closed at times, as while the screen is locked")
        XCTAssertNil(ProtectedFiles.words(forClass: 3))
        XCTAssertNil(ProtectedFiles.words(forClass: nil))
    }
}
