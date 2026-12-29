import XCTest
@testable import ResticBarCore

final class SizesTests: XCTestCase {
    private var home: TestHome!
    private var data: String { home.dataFolder.path }

    override func setUpWithError() throws {
        home = try TestHome()
        for (name, size) in [("a/one", 100_000), ("a/deep/two", 50_000), ("ab/three", 10_000), ("sp[x]/four", 20_000)] {
            let file = home.dataFolder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: file)
        }
    }

    override func tearDown() {
        chmod(data + "/a/one", 0o644)
        chmod(data + "/a/deep", 0o755)
        home.remove()
    }

    private func measure(_ entry: String) -> EntrySize { Sizes.measure(entry, home: home.root.path) }

    func testAFolderAFileAndAPattern() {
        let a = measure(data + "/a")
        XCTAssertEqual(a.kind, .measured)
        XCTAssertEqual(a.claimed, 150_000)
        XCTAssertTrue((150_000..<200_000).contains(a.used), "\(a.used)")
        XCTAssertEqual(a.unreadable, 0)
        XCTAssertFalse(a.claimsMore)
        XCTAssertEqual(measure(data + "/ab/three").claimed, 10_000)
        XCTAssertEqual(measure(data + "/a*").claimed, 160_000)
        XCTAssertEqual(measure(data + "/*/deep/t?o").claimed, 50_000)
        XCTAssertEqual(measure(LeftOut.line(chosen: data + "/sp[x]")).claimed, 20_000)
    }

    /// A disk image claims much more than it takes, and restic reads what it claims.
    func testASparseFile() throws {
        let file = data + "/disk"
        XCTAssertTrue(FileManager.default.createFile(atPath: file, contents: Data([1])))
        XCTAssertEqual(truncate(file, 3_000_000_000), 0)
        let size = measure(file)
        XCTAssertEqual(size.claimed, 3_000_000_000)
        XCTAssertLessThan(size.used, 100_000)
        XCTAssertTrue(size.words.hasSuffix(", reads as 3.0 GB"), size.words)
        // A little more is what every folder has that macOS compresses.
        XCTAssertEqual(EntrySize(entry: "", kind: .measured, used: 2_000_000, claimed: 3_900_000).words, "2.0 MB")
        XCTAssertEqual(EntrySize(entry: "", kind: .measured, used: 0, claimed: 1_900_000).words, "0 bytes")
        // The same through its folder.
        let folder = measure((file as NSString).deletingLastPathComponent)
        XCTAssertGreaterThan(folder.claimed, 10 * folder.used)
        XCTAssertGreaterThan(folder.used, 0)
    }

    func testAHardLinkCountsOnce() throws {
        XCTAssertEqual(link(data + "/a/one", data + "/a/deep/again"), 0)
        XCTAssertEqual(measure(data + "/a").claimed, 150_000)
        XCTAssertEqual(measure(data + "/a/deep").claimed, 150_000)
    }

    func testWhatCanNotBeRead() {
        chmod(data + "/a/one", 0)
        XCTAssertEqual(measure(data + "/a").unreadable, 1)
        chmod(data + "/a/deep", 0)
        let size = measure(data + "/a")
        XCTAssertEqual(size.unreadable, 2)
        XCTAssertEqual(size.claimed, 100_000)
    }

    /// The permissions say that these can be read, and a backup fails on them all the same. Apple's own don't make it fail.
    /// The permission bits allow it, and an access list doesn't.
    func testAFileThatAnAccessListForbids() throws {
        let before = measure(data + "/a")
        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["+a", "everyone deny read", data + "/a/one"]
        try chmod.run()
        chmod.waitUntilExit()
        XCTAssertEqual(chmod.terminationStatus, 0)
        XCTAssertEqual(measure(data + "/a").unreadable, before.unreadable + 1)
        XCTAssertEqual(measure(data + "/a/one").unreadable, 1)
        XCTAssertEqual(measure(data + "/a").used, before.used)
    }

    /// More files than one answer holds.
    func testAFolderWithManyFiles() throws {
        let folder = data + "/many"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for n in 1...5000 { FileManager.default.createFile(atPath: folder + "/a file with a long name, so that the answer gets big \(n)", contents: Data("x".utf8)) }
        XCTAssertEqual(measure(folder).claimed, 5000)
        XCTAssertEqual(measure(folder).unreadable, 0)
    }

    func testFilesThatMacOSKeepsClosed() throws {
        let folder = home.dataFolder.appendingPathComponent("closed"), apple = home.root.appendingPathComponent("Library/Containers/com.apple.made-up")
        for place in [folder, apple] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        for place in [folder, apple] {
            try makeProtectedFile(at: place.appendingPathComponent("6"), protectionClass: 6)
            try makeProtectedFile(at: place.appendingPathComponent("1"), protectionClass: 1)
        }
        let size = measure(folder.path)
        XCTAssertEqual([size.unreadable, size.closedAtTimes], [1, 1])
        let own = measure(apple.path)
        XCTAssertEqual([own.unreadable, own.closedAtTimes], [0, 0])
    }

    /// The disk finds a folder in other letters too. restic doesn't, so such an entry leaves nothing out.
    func testANameInOtherLetters() {
        XCTAssertEqual(measure(data + "/A").kind, .missing)
        mkdir(data + "/caf\u{E9}", 0o755)
        XCTAssertEqual(measure(data + "/caf\u{E9}").kind, .measured)
        XCTAssertEqual(measure(data + "/cafe\u{301}").kind, .missing)
    }

    /// A link is what it is, not what it leads to.
    func testALink() throws {
        try FileManager.default.createSymbolicLink(atPath: data + "/link", withDestinationPath: data + "/a")
        let size = measure(data + "/link")
        XCTAssertEqual(size.kind, .measured)
        XCTAssertLessThan(size.used, 5000)
    }

    func testEntriesWithoutASize() {
        XCTAssertEqual(measure(data + "/gone").kind, .missing)
        XCTAssertEqual(measure(data + "/gone/*").kind, .missing)
        XCTAssertEqual(measure("*.tmp").kind, .anywhere)
        XCTAssertEqual(measure("node_modules").kind, .anywhere)
        XCTAssertEqual(measure(data + "/**/x").kind, .anywhere)
        XCTAssertEqual(measure("/dev/null").kind, .elsewhere)
        XCTAssertEqual(["Not there", "Anywhere", "Not on this disk"], [EntrySize.Kind.missing, .anywhere, .elsewhere].map { EntrySize(entry: "", kind: $0).words })
    }

    func testALineOfJSONForEach() throws {
        var said: [String] = []
        XCTAssertEqual(Sizes.measure(json: try JSONEncoder().encode([data + "/a", "x"]), home: home.root.path) { said.append($0) }, 0)
        let read = try said.map { try JSONDecoder().decode(EntrySize.self, from: Data($0.utf8)) }
        // As they are measured, not in the list's order.
        XCTAssertEqual(read.sorted { $0.entry < $1.entry }, [measure(data + "/a"), EntrySize(entry: "x", kind: .anywhere)])
        XCTAssertEqual(Sizes.measure(json: Data("{}".utf8), home: home.root.path) { _ in }, 64)
    }

    func testWhatARemovalMeans() {
        let big = EntrySize(entry: "a", kind: .measured, used: 84_700_000_000, claimed: 995_000_000_000)
        XCTAssertEqual(EntrySize.afterRemoval([big], waiting: false), "The next backup gets about 84.7 GB more. restic has to read 995.0 GB for it.")
        XCTAssertEqual(EntrySize.afterRemoval([big, EntrySize(entry: "b", kind: .measured, used: 300_000_000, unreadable: 1)], waiting: true),
                       "The next backup gets at least 85.0 GB more. restic has to read 995.3 GB for it. 1 item in there can't be read, which makes the backup fail.")
        XCTAssertEqual(EntrySize.afterRemoval([EntrySize(entry: "b", kind: .measured, used: 5, unreadable: 2)], waiting: false),
                       "The next backup gets about 5 bytes more. 2 items in there can't be read, which makes the backup fail.")
        XCTAssertEqual(EntrySize.afterRemoval([EntrySize(entry: "b", kind: .measured, used: 5, closedAtTimes: 3)], waiting: false),
                       "The next backup gets about 5 bytes more. 3 items in there are closed while the screen is locked, and a backup at that time fails.")
        // Nothing is known of what is on another disk, but that all of it is read.
        XCTAssertEqual(EntrySize.afterRemoval([EntrySize(entry: "b", kind: .elsewhere)], waiting: false),
                       "How much more the next backup gets isn't known. What is on another disk or a network there is read as a whole.")
        XCTAssertEqual(EntrySize.afterRemoval([EntrySize(entry: "b", kind: .anywhere), EntrySize(entry: "a", kind: .measured, used: 5)], waiting: false), "The next backup gets at least 5 bytes more.")
        XCTAssertEqual(EntrySize.afterRemoval([EntrySize(entry: "b", kind: .missing)], waiting: false), "The next backup gets about 0 bytes more.")
    }

    /// The small ones don't wait for a big one, and there are never too many.
    func testSeveralAreMeasuredAtOnce() {
        let lock = NSLock()
        var now = 0, most = 0, done: [String] = []
        Sizes.each(["big"] + (1...12).map(String.init), atOnce: 3) { entry in
            lock.withLock { now += 1; most = max(most, now) }
            Thread.sleep(forTimeInterval: entry == "big" ? 0.6 : 0.03)
            lock.withLock { now -= 1; done.append(entry) }
        }
        XCTAssertEqual(most, 3)
        XCTAssertEqual(done.last, "big")
        XCTAssertEqual(Set(done).count, 13)
    }

    func testEachEntryHasOneWholeLine() throws {
        let entries = (1...60).map { "/not there/\($0)" }
        var lines: [String] = []
        XCTAssertEqual(Sizes.measure(json: try JSONEncoder().encode(entries), home: NSHomeDirectory()) { lines.append($0) }, 0)
        XCTAssertEqual(Set(try lines.map { try JSONDecoder().decode(EntrySize.self, from: Data($0.utf8)).entry }), Set(entries))
        XCTAssertEqual(lines.count, 60)
    }
}
