import XCTest
@testable import ResticBarCore

/// When the window is told of what a search finds, from the lines as the helper prints them.
final class SearchFeedTests: XCTestCase {
    private let one = "aaaaaaaa11", two = "bbbbbbbb22"
    private let home = "/data/alex"

    private func feed() -> SearchFeed {
        SearchFeed(BackupSearch(text: "plan", scope: .all, origin: two, section: "set:home", root: home, home: home, backups: [two, one]), disk: FakeDisk())
    }

    private func hit(_ name: String, in backup: String? = nil) -> HelperLine {
        var line = WindowTest.item(home + "/" + name)
        line.type = .hit
        line.backup = backup ?? two
        return line
    }

    private func searched(_ backup: String) -> HelperLine {
        var line = HelperLine(.searched)
        line.backup = backup
        return line
    }

    /// The first result is told at once. What comes while that is told is told next, also when no further line comes.
    func testWhatComesTogetherIsToldWithoutAnotherLine() {
        let feed = feed()
        XCTAssertTrue(feed.take(hit("plan 1")))
        XCTAssertEqual(feed.news()?.items.count, 1)
        for line in [hit("plan 2"), hit("plan 3"), searched(two)] { XCTAssertFalse(feed.take(line), "one telling is under way") }
        let news = feed.news()
        XCTAssertEqual(news?.items.map { $0.name }, ["plan 1", "plan 2", "plan 3"])
        XCTAssertEqual(news?.progressText, "1 of 2 backups")
        // Nothing came since: that telling was the last, and the next line begins another.
        XCTAssertNil(feed.news())
        XCTAssertTrue(feed.take(hit("plan 4", in: one)))
        XCTAssertFalse(feed.take(hit("plan 5", in: one)))
        XCTAssertEqual(feed.news()?.items.count, 5)
    }

    /// "Stop" keeps what was found, also what the window wasn't told of yet. What the helper says after that counts for nothing.
    func testAStopKeepsAllThatCame() {
        let feed = feed()
        XCTAssertTrue(feed.take(hit("plan 1")))
        _ = feed.news()
        _ = feed.take(hit("plan 2"))
        _ = feed.take(searched(two))
        let last = feed.stop()
        XCTAssertEqual(last.items.count, 2)
        XCTAssertEqual(last.progressText, "Stopped at 1 of 2 backups")
        XCTAssertFalse(feed.take(hit("plan 3")))
        XCTAssertNil(feed.news())
        XCTAssertEqual(feed.stop().items.count, 2)
        XCTAssertNil(feed.ended(.failed("broken pipe")), "the helper's own end, a moment later")
        // Stopped in the moment after the helper had ended by itself: it went to its end, and nothing of it is lost.
        let ended = self.feed()
        for line in [hit("plan 1"), hit("plan 2"), searched(two), searched(one)] { _ = ended.take(line) }
        _ = ended.ended(.done)
        XCTAssertEqual(ended.stop().state, .done)
        XCTAssertEqual(ended.stop().items.count, 2)
    }

    func testTheEndIsToldWithTheLastResults() {
        let feed = feed()
        for line in [hit("plan 1"), hit("plan 2"), searched(two), searched(one)] { _ = feed.take(line) }
        let last = feed.ended(.done)
        XCTAssertEqual(last?.state, .done)
        XCTAssertEqual(last?.items.count, 2)
        XCTAssertNil(feed.news())
        // Without a single result there is an end too.
        XCTAssertEqual(self.feed().ended(.done)?.emptyText, "No results for “plan”")
    }

    /// Each telling sorts all results and draws the list anew: with thousands of them there is more time in between.
    func testThePauseBetweenTwoTellings() {
        let feed = feed()
        XCTAssertEqual(feed.pause, 0.25)
        for index in 1..<2000 { _ = feed.take(hit("plan \(index)")) }
        XCTAssertEqual(feed.pause, 0.25)
        _ = feed.take(hit("plan 2000"))
        XCTAssertEqual(feed.pause, 1)
    }

    /// The Mac's disk can take its time for one look. Stop doesn't wait for it.
    func testAStopDoesNotWaitForTheDisk() {
        final class Sleeping: DiskLook {
            let asked = DispatchSemaphore(value: 0), goesOn = DispatchSemaphore(value: 0)
            func look(_ path: String) -> DiskAnswer {
                asked.signal()
                goesOn.wait()
                return .missing
            }
        }
        let disk = Sleeping(), taken = expectation(description: "the line is taken")
        let feed = SearchFeed(BackupSearch(text: "plan", scope: .all, origin: two, section: "set:home", root: home, home: home, backups: [two, one]), disk: disk)
        DispatchQueue.global().async {
            _ = feed.take(self.hit("plan 1"))
            taken.fulfill()
        }
        disk.asked.wait()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { disk.goesOn.signal() }
        let began = Date()
        XCTAssertEqual(feed.pause, 0.25)
        XCTAssertEqual(feed.stop().state, .stopped)
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
        wait(for: [taken], timeout: 10)
        XCTAssertEqual(feed.stop().items.count, 0, "it came after the stop")
    }

    /// The lines of several backups come from several threads. One telling is under way at a time, and no line is lost.
    func testLinesFromSeveralThreads() {
        let feed = feed(), lock = NSLock()
        var begun = 0
        DispatchQueue.concurrentPerform(iterations: 8) { thread in
            for index in 0..<100 where feed.take(hit("plan \(thread) \(index)")) { lock.withLock { begun += 1 } }
        }
        XCTAssertEqual(begun, 1)
        XCTAssertEqual(feed.news()?.items.count, 800)
    }
}
