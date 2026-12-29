import XCTest
@testable import ResticBarCore

final class ListDraftTests: XCTestCase {
    /// Sorted numbers, each once. Anything else can't be saved.
    private let check: ([String]) -> [String]? = { texts in
        let numbers = texts.compactMap { Int($0) }
        return numbers.count == texts.count ? Set(numbers).sorted().map(String.init) : nil
    }

    private func draft(_ saved: [String]) -> ListDraft {
        var draft = ListDraft()
        draft.take(saved, isEditing: false)
        return draft
    }

    func testLeavingItAloneSavesNothing() {
        // An installer saved it unsorted.
        var list = draft(["7", "1", "3"])
        XCTAssertNil(list.toSave(over: ["7", "1", "3"], check: check))
        XCTAssertEqual(list.texts, ["7", "1", "3"])
    }

    func testAChangedRowIsSavedAndThenSorted() {
        var list = draft(["1", "3"])
        list.rows[0].text = " 9 "
        XCTAssertEqual(list.toSave(over: ["1", "3"], check: check), ["3", "9"])
        // The window closes before the answer: not a second time.
        XCTAssertNil(list.toSave(over: ["1", "3"], check: check))
        list.answered(["9", "3"])
        list.take(["3", "9"], isEditing: false)
        XCTAssertEqual(list.texts, ["3", "9"])
    }

    /// The answer to the first row's change comes while the next one is typed into.
    func testAnAnswerTakesNoRowAwayThatIsTypedInto() {
        var list = draft(["1", "3"])
        list.rows[0].text = "2"
        XCTAssertEqual(list.toSave(over: ["1", "3"], check: check), ["2", "3"])
        list.rows.append(ListRow(text: "1"))
        let ids = list.rows.map { $0.id }
        list.answered(["2", "3"])
        list.take(["2", "3"], isEditing: true)
        XCTAssertEqual(list.rows.map { $0.id }, ids)
        list.rows[2].text = "10"
        XCTAssertEqual(list.toSave(over: ["2", "3"], check: check), ["2", "3", "10"])
        list.answered(["2", "3", "10"])
        list.take(["2", "3", "10"], isEditing: false)
        XCTAssertEqual(list.rows.map { $0.id }, ids)
    }

    /// Two removals in a row: the first answer doesn't bring the second row back.
    func testTwoQuickRemovals() {
        var list = draft(["1", "2", "3"])
        list.rows.removeLast()
        XCTAssertEqual(list.toSave(over: ["1", "2", "3"], check: check), ["1", "2"])
        list.rows.removeLast()
        XCTAssertEqual(list.toSave(over: ["1", "2", "3"], check: check), ["1"])
        list.answered(["1", "2"])
        list.take(["1", "2"], isEditing: false)
        XCTAssertEqual(list.texts, ["1"])
        list.answered(["1"])
        list.take(["1"], isEditing: false)
        XCTAssertEqual(list.texts, ["1"])
    }

    /// Changed, and back again before the first answer: the last one counts.
    func testBackToTheOldValueWhileTheNewOneIsSaved() {
        var list = draft(["1"])
        list.rows[0].text = "2"
        XCTAssertEqual(list.toSave(over: ["1"], check: check), ["2"])
        list.rows[0].text = "1"
        XCTAssertEqual(list.toSave(over: ["1"], check: check), ["1"])
    }

    func testWhatCannotBeSavedStays() {
        var list = draft(["1"])
        list.rows[0].text = "x"
        XCTAssertNil(list.toSave(over: ["1"], check: check))
        XCTAssertEqual(list.texts, ["x"])
        list.rows[0].text = "5"
        XCTAssertEqual(list.toSave(over: ["1"], check: check), ["5"])
        // It couldn't be saved. The next time counts again.
        list.answered(["5"])
        XCTAssertEqual(list.toSave(over: ["1"], check: check), ["5"])
    }

    func testNothingAtAllAndTheSameOnceMore() {
        var list = draft(["1", "3"])
        list.rows.append(ListRow(text: "3"))
        XCTAssertNil(list.toSave(over: ["1", "3"], check: check))
        XCTAssertEqual(list.texts, ["1", "3"])
        list.rows = [ListRow(text: " ")]
        XCTAssertNil(list.toSave(over: ["1", "3"], check: check))
        XCTAssertEqual(list.texts, ["1", "3"])
    }

    /// An installer changed the list while a row was only looked at.
    func testAnInstallersListWaitsUntilTheRowIsLeft() {
        var list = draft(["1", "3"])
        list.take(["4"], isEditing: true)
        XCTAssertEqual(list.texts, ["1", "3"])
        XCTAssertNil(list.toSave(over: ["4"], check: check))
        XCTAssertEqual(list.texts, ["4"])
    }
}
