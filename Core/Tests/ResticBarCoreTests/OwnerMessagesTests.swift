import XCTest
@testable import ResticBarCore

final class OwnerMessagesTests: XCTestCase {
    private var home: TestHome!
    private var messages: OwnerMessages { OwnerMessages(store: home.store) }

    override func setUpWithError() throws {
        home = try TestHome()
        try home.store.makeFolder()
    }

    override func tearDown() {
        home.remove()
    }

    private func add(_ set: String, _ kind: OwnerMessage.Kind = .failure) throws -> OwnerMessage {
        try messages.append(time: at("2026-01-05T15:00:00Z"), set: set, kind: kind, title: "title", text: "text")
    }

    func testWithNoFileThereIsNothing() {
        XCTAssertTrue(messages.all().isEmpty)
        XCTAssertNil(messages.postedNumber())
        XCTAssertTrue(messages.toShow().isEmpty)
    }

    func testTheNumbersGoUpFromOne() throws {
        XCTAssertEqual(try add("home").number, 1)
        XCTAssertEqual(try add("home").number, 2)
        XCTAssertEqual(messages.all().map { $0.number }, [1, 2])
    }

    func testWithoutARecordOfWhatWasShownTheNewestOfEachSetIsShown() throws {
        _ = try add("home")
        _ = try add("containers")
        _ = try add("home", .goodAgain)
        let show = messages.toShow()
        XCTAssertEqual(show.map { $0.number }, [2, 3])
        XCTAssertEqual(show.map { $0.set }, ["containers", "home"])
        XCTAssertEqual(show.last?.kind, .goodAgain)
    }

    func testOnlyMessagesAfterTheLastShownAreShown() throws {
        _ = try add("home")
        _ = try add("containers")
        messages.markShown(2)
        XCTAssertEqual(messages.postedNumber(), 2)
        XCTAssertTrue(messages.toShow().isEmpty)
        _ = try add("home")
        _ = try add("home")
        _ = try add("home")
        XCTAssertEqual(messages.toShow().map { $0.number }, [5])
    }

    /// The file of messages was lost, and its numbers start again below what was shown before.
    func testARecordOfWhatWasShownThatIsAheadOfTheFileCountsForNothing() throws {
        messages.markShown(37)
        _ = try add("home")
        XCTAssertEqual(messages.toShow().map { $0.number }, [1])
    }

    /// A notification of an older version carries no set: its identifier has the message's number.
    func testTheMessageANotificationWasMadeFrom() throws {
        _ = try add("home")
        let second = try add("containers")
        XCTAssertEqual(messages.message(ofNotification: "resticbar-2"), second)
        XCTAssertEqual(OwnerMessages.notification(ofMessage: 2), "resticbar-2")
        for other in ["resticbar-3", "resticbar-", "resticbar-2x", "resticbar--2", "2", "other-2", ""] {
            XCTAssertNil(messages.message(ofNotification: other), other)
        }
    }
}
