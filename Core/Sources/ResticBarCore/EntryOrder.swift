import Foundation

/// How the window sorts what is excluded. It is only for reading: the files keep the order they have.
public struct EntryOrder: Equatable {
    public enum Column {
        case entry
        case size
    }

    public var column: Column
    public var isAscending: Bool

    public init(column: Column = .entry, isAscending: Bool = true) {
        self.column = column
        self.isAscending = isAscending
    }

    /// The rows' ids in this order. An entry without a size, such as one that isn't measured yet, comes after all that have one,
    /// whichever way it is sorted. What is equal goes by its name, as Finder sorts names.
    public func sorted(_ rows: [LeftOutDraft.Row], size: (LeftOutDraft.Row) -> EntrySize?) -> [Int] {
        // A new entry, before anything is typed.
        filled(rows.filter { !$0.text.isEmpty }, size: size) + rows.filter { $0.text.isEmpty }.map { $0.id }
    }

    private func filled(_ rows: [LeftOutDraft.Row], size: (LeftOutDraft.Row) -> EntrySize?) -> [Int] {
        func byName(_ a: LeftOutDraft.Row, _ b: LeftOutDraft.Row, ascending: Bool = true) -> Bool {
            switch a.text.localizedStandardCompare(b.text) {
            case .orderedAscending: return ascending
            case .orderedDescending: return !ascending
            case .orderedSame: return a.id < b.id
            }
        }
        guard column == .size else { return rows.sorted { byName($0, $1, ascending: isAscending) }.map { $0.id } }
        let bytes = Dictionary(uniqueKeysWithValues: rows.compactMap { row in size(row).flatMap { $0.kind == .measured ? (row.id, $0.used) : nil } })
        return rows.sorted { a, b in
            switch (bytes[a.id], bytes[b.id]) {
            case (let x?, let y?): return x == y ? byName(a, b) : (x < y) == isAscending
            case (nil, nil): return byName(a, b)
            case (let x, _): return x != nil
            }
        }.map { $0.id }
    }
}

extension LeftOutDraft {
    /// The rows of a list in an order that was worked out before. Rows that came since stand at the end: a new entry doesn't jump
    /// away while it is typed.
    public func rows(in list: SettingsValues.List, by order: [Int]) -> [Row] {
        let rows = self.rows(in: list)
        let known = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        return order.compactMap { known[$0] } + rows.filter { !order.contains($0.id) }
    }
}
