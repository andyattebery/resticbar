import Foundation

/// One message for the owner: a failure, or a backup that is good again.
public struct OwnerMessage: Codable, Equatable {
    public enum Kind: String, Codable {
        case failure
        case goodAgain = "good-again"
    }

    public var number: Int
    public var time: Date
    public var set: String
    public var kind: Kind
    public var title: String
    public var text: String
}

/// notifications.json, which the helper writes, and posted.json, which the menu bar item writes.
public struct OwnerMessages {
    public static let maxMessages = 50

    struct List: Codable {
        var messages: [OwnerMessage]
    }

    struct Posted: Codable {
        var number: Int
    }

    public let store: StateStore

    public init(store: StateStore) {
        self.store = store
    }

    /// The last messages, oldest first.
    public func all() -> [OwnerMessage] {
        store.read(List.self, from: store.notificationsFile)?.messages ?? []
    }

    /// The number of the last message the menu bar item showed.
    public func postedNumber() -> Int? {
        store.read(Posted.self, from: store.postedFile)?.number
    }

    /// What the menu bar item still has to show: of the messages it hasn't shown, the newest of each set.
    public func toShow() -> [OwnerMessage] {
        let all = all()
        var posted = postedNumber() ?? 0
        // The file of messages was lost and its numbers start again: what was shown before says nothing now.
        if posted > (all.map { $0.number }.max() ?? 0) { posted = 0 }
        var newest: [String: OwnerMessage] = [:]
        for message in all where message.number > posted {
            if let have = newest[message.set], have.number > message.number { continue }
            newest[message.set] = message
        }
        return newest.values.sorted { $0.number < $1.number }
    }

    private static let notificationPrefix = "resticbar-"

    /// The identifier of the notification that shows a message.
    public static func notification(ofMessage number: Int) -> String { notificationPrefix + String(number) }

    /// The message a notification was made from, by the notification's identifier. nil when the file has it no more.
    public func message(ofNotification identifier: String) -> OwnerMessage? {
        all().first { OwnerMessages.notification(ofMessage: $0.number) == identifier }
    }

    public func markShown(_ number: Int) {
        try? store.write(Posted(number: number), to: store.postedFile)
    }

    /// Adds a message with the next number and keeps the last `maxMessages`.
    /// The caller holds the lock on `state/.lock`: the helpers of two sets can write at the same time.
    func append(time: Date, set: String, kind: OwnerMessage.Kind, title: String, text: String) throws -> OwnerMessage {
        var messages = all()
        let number = (messages.map { $0.number }.max() ?? 0) + 1
        let message = OwnerMessage(number: number, time: time, set: set, kind: kind, title: title, text: text)
        messages.append(message)
        try store.write(List(messages: Array(messages.suffix(OwnerMessages.maxMessages))), to: store.notificationsFile)
        return message
    }
}
