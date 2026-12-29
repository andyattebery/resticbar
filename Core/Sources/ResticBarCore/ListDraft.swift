import Foundation

/// One of a few values in a list.
public struct ListRow: Identifiable, Equatable {
    public let id = UUID()
    public var text: String

    public init(text: String) { self.text = text }

    var value: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// The rows of a list in the settings window. They are saved as a whole when one is left. What is saved meanwhile, by an earlier
/// change of this list or by an installer, waits until nobody types.
public struct ListDraft: Equatable {
    public var rows: [ListRow] = []
    /// What the rows said when they were last taken from what is saved.
    private var filled: [String] = []
    /// What is being saved.
    private var sent: [String]?

    public init() {}

    /// The values without empty ones.
    public var texts: [String] { rows.map { $0.value }.filter { !$0.isEmpty } }

    /// What is saved was read, or has changed.
    public mutating func take(_ saved: [String], isEditing: Bool) {
        if !isEditing, sent == nil { fill(saved) }
    }

    /// A row was left or removed: what to save now, or nil. `check` puts the values as they are to be saved, and says nil when one
    /// can't be.
    public mutating func toSave(over saved: [String], check: ([String]) -> [String]?) -> [String]? {
        let texts = self.texts
        guard texts != sent else { return nil }
        // Nobody changed it.
        if sent == nil, texts == filled {
            fill(saved)
            return nil
        }
        guard let checked = check(texts) else { return nil }
        // Nothing at all, or the same once more: what is saved stands there again.
        if checked.isEmpty || (sent == nil && checked == saved) {
            fill(saved)
            return nil
        }
        sent = texts
        return checked
    }

    /// It was saved, or couldn't be. Then the rows stay as they are, and the next time counts again.
    public mutating func answered(_ texts: [String]) {
        if sent == texts { sent = nil }
    }

    /// A row that says the same stays the same row: it keeps its selection.
    private mutating func fill(_ saved: [String]) {
        filled = saved
        var left = rows
        rows = saved.map { text in
            guard let index = left.firstIndex(where: { $0.value == text }) else { return ListRow(text: text) }
            return left.remove(at: index)
        }
    }
}
