import XCTest
@testable import ResticBarCore

final class EntryOrderTests: XCTestCase {
    private func draft(_ entries: [String]) -> LeftOutDraft {
        let settings = madeUpSettings()
        return LeftOutDraft(set: "home", values: SettingsValues(settings: settings, lists: [.init(file: "/lists/own", sets: ["home"], entries: entries)], kept: .init(), keysChangedHere: []),
                            home: "/data/alex", ownList: "/lists/own")
    }

    private func texts(_ order: EntryOrder, _ draft: LeftOutDraft, _ sizes: [String: EntrySize] = [:]) -> [String] {
        let ids = order.sorted(draft.rows) { sizes[$0.text] }
        return ids.map { id in draft.rows.first { $0.id == id }!.text }
    }

    func testByName() {
        let draft = draft(["/b10", "/B2", "/a", "*.tmp"])
        XCTAssertEqual(texts(EntryOrder(), draft), ["*.tmp", "/a", "/B2", "/b10"])
        XCTAssertEqual(texts(EntryOrder(isAscending: false), draft), ["/b10", "/B2", "/a", "*.tmp"])
    }

    /// What has no size comes last both ways.
    func testBySize() {
        let draft = draft(["/waiting", "/small", "/big", "/gone", "/also small", "*.tmp"])
        let sizes = ["/small": EntrySize(entry: "", kind: .measured, used: 5), "/also small": EntrySize(entry: "", kind: .measured, used: 5), "/big": EntrySize(entry: "", kind: .measured, used: 900),
                     "/gone": EntrySize(entry: "", kind: .missing), "*.tmp": EntrySize(entry: "", kind: .anywhere)]
        XCTAssertEqual(texts(EntryOrder(column: .size, isAscending: false), draft, sizes), ["/big", "/also small", "/small", "*.tmp", "/gone", "/waiting"])
        XCTAssertEqual(texts(EntryOrder(column: .size, isAscending: true), draft, sizes), ["/also small", "/small", "/big", "*.tmp", "/gone", "/waiting"])
    }

    /// "+" while another entry is typed: that one is sorted in, and the new one isn't the first of the alphabet.
    func testAnEmptyEntryComesLast() {
        let draft = draft(["", "/b", "/a"])
        for order in [EntryOrder(), EntryOrder(isAscending: false), EntryOrder(column: .size, isAscending: false), EntryOrder(column: .size)] {
            XCTAssertEqual(texts(order, draft).last, "", "\(order)")
        }
    }

    /// A new entry stays at the end until the next sorting, and a removed one leaves no hole.
    func testRowsThatCameAndWentSince() {
        var draft = draft(["/b", "/c", "/a"])
        let list = draft.lists[0], order = EntryOrder().sorted(draft.rows) { _ in nil }
        draft.add("", to: list)
        draft.remove([draft.rows.first { $0.text == "/b" }!.id])
        XCTAssertEqual(draft.rows(in: list, by: order).map { $0.text }, ["/a", "/c", ""])
        // What is saved has the file's order.
        XCTAssertEqual(draft.rows(in: list).map { $0.text }, ["/c", "/a", ""])
        XCTAssertEqual(draft.rows(in: list, by: []).map { $0.text }, ["/c", "/a", ""])
    }
}
