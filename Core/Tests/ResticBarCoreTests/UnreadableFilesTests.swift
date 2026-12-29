import XCTest
@testable import ResticBarCore

final class UnreadableFilesTests: XCTestCase {
    private let home = "/data/alex"

    private func item(_ path: String, _ why: String, _ fileClass: Int? = 3) -> LastResult.UnreadableItem {
        LastResult.UnreadableItem(item: path, message: "open \(path): \(why)", protectionClass: fileClass)
    }

    func testFilesWithTheSameReasonStandTogether() {
        let groups = UnreadableFiles.groups([
            item("/data/alex/a.txt", "permission denied"), item("/data/alex/b.txt", "no such file or directory"),
            item("/data/alex/c.txt", "permission denied"), item("/data/alex/Library/d", "operation not permitted", 6),
        ], home: home)
        // In the order in which restic first met each reason, and in each the files in restic's order.
        XCTAssertEqual(groups.map { $0.reason }, ["Permission denied", "No such file or directory",
                                                  "Operation not permitted · protection class 6: only the program that made it can open it"])
        XCTAssertEqual(groups.map { $0.files.map { $0.name } }, [["a.txt", "c.txt"], ["b.txt"], ["d"]])
        XCTAssertEqual(groups.flatMap { $0.files }.map { $0.id }, [0, 2, 1, 3])
        XCTAssertEqual(UnreadableFiles.groups([], home: home), [])
    }

    func testAFileIsItsNameAndItsFolder() {
        let rows: [(String, String, String)] = [
            ("/data/alex/Documents/Taxes/A scan.pdf", "A scan.pdf", "~/Documents/Taxes"),
            ("/data/alex/notes.txt", "notes.txt", "~"),
            // Another user's folder whose name begins like this one's.
            ("/data/alexandra/notes.txt", "notes.txt", "/data/alexandra"),
            ("/Volumes/Backup/x", "x", "/Volumes/Backup"),
            ("/x", "x", "/"),
            ("/", "/", ""),
            ("relative", "relative", ""),
        ]
        for (path, name, folder) in rows {
            let file = UnreadableFiles.groups([item(path, "permission denied")], home: home).first?.files.first
            XCTAssertEqual(file, UnreadableFiles.File(id: 0, name: name, folder: folder, path: path), path)
        }
    }

    /// Words that name the file in a way of their own keep it, and stand alone.
    func testAReasonThatNamesItsFile() {
        let odd = LastResult.UnreadableItem(item: "/data/alex/a", message: "can't read /data/alex/a", protectionClass: nil)
        XCTAssertEqual(UnreadableFiles.groups([odd, item("/data/alex/b", "permission denied")], home: home).map { $0.reason },
                       ["Can't read /data/alex/a", "Permission denied"])
    }

    func testTheSameFileTwice() {
        let groups = UnreadableFiles.groups([item("/data/alex/a", "permission denied"), item("/data/alex/a", "permission denied")], home: home)
        XCTAssertEqual(groups.map { $0.files.map { $0.id } }, [[0, 1]])
    }
}
