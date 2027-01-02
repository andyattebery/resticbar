import Foundation

/// ping-<set>.json: how the set's last ping went.
public struct PingState: Codable, Equatable {
    public var time: Date
    /// Why it failed. nil: it was sent. Never with the URL.
    public var failed: String?

    public init(time: Date, failed: String? = nil) {
        self.time = time
        self.failed = failed
    }
}

/// The call of a set's ping URL after a successful backup. Whoever has the URL can send pings to it, so it is said nowhere.
public enum Ping {
    /// How Healthchecks answers, with 200, a URL that no check has.
    static let notFound = "OK (not found)"

    /// Whether this can be a ping URL. macOS refuses plain http from an app, and a fragment is never sent.
    static func url(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", url.host?.isEmpty == false, url.fragment == nil else { return nil }
        return url
    }

    /// One request. nil: it was taken. Else why not.
    public static func send(_ url: URL, transport: WebTransport) -> String? {
        switch transport.send(WebRequest(method: "GET", url: url)) {
        case .failure(let why): return why.text
        case .success(let answer):
            // A redirect isn't followed, so it ends here too.
            guard (200..<300).contains(answer.status) else { return "server returned \(answer.status)" }
            return answer.body.starts(with: Data(notFound.utf8)) ? "check not found" : nil
        }
    }

    /// Forgets how the last ping went for each set whose URL is another one than before.
    static func forget(before: [Settings.BackupSet], after: [Settings.BackupSet], store: StateStore) {
        for set in after where before.first(where: { $0.name == set.name })?.pingURL != set.pingURL { store.remove(store.pingFile(set: set.name)) }
    }
}
