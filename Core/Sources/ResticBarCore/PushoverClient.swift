import Foundation

/// Sends one message to the owner's phone through Pushover.
public struct PushoverClient {
    public enum Answer: Equatable {
        case sent
        /// Pushover refused it, and says that the same request won't work a second time.
        case refused(String)
        /// It can be tried again as it is.
        case notNow(String)
    }

    public static let url = URL(string: "https://api.pushover.net/1/messages.json")!
    public static let maxTitle = 250
    public static let maxText = 1024

    private let settings: Settings.Pushover
    private let transport: WebTransport

    public init(settings: Settings.Pushover, transport: WebTransport) {
        self.settings = settings
        self.transport = transport
    }

    /// Whether one of the two key files was written after that time: whoever fixes a refused key writes its file anew.
    public func keysChanged(since time: Date) -> Bool {
        [settings.tokenFile, settings.userKeyFile].contains { path in
            // The file itself, not a link to it: a link keeps its own date when the file behind it is written.
            let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            return ((try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date).map { $0 > time } ?? false
        }
    }

    /// `time` is when the event happened, which the phone shows also when the message is sent later.
    public func send(title: String, text: String, time: Date) -> Answer {
        guard let token = Web.key(fromFile: settings.tokenFile), let user = Web.key(fromFile: settings.userKeyFile) else {
            return .notNow("a Pushover key file is empty or can't be read")
        }
        let body = Web.form([("token", token), ("user", user), ("title", String(title.prefix(PushoverClient.maxTitle))),
                             ("message", String(text.prefix(PushoverClient.maxText))),
                             ("timestamp", String(Int(time.timeIntervalSince1970)))])
        let request = WebRequest(method: "POST", url: PushoverClient.url,
                                 headers: ["Content-Type": "application/x-www-form-urlencoded"], body: body)
        switch transport.send(request) {
        case .failure(let failure):
            return .notNow("Pushover wasn't reached: \(failure.text)")
        case .success(let answer):
            let words = Web.words(for: answer, from: "Pushover", hiding: [token, user])
            let status = (try? JSONSerialization.jsonObject(with: answer.body) as? [String: Any])?["status"] as? Int
            if answer.status == 200 { return status == 1 ? .sent : .notNow(words) }
            // Pushover's own refusal has its `"status": 0`. A 4xx without it comes from something in
            // between, a proxy for one, and says nothing about the keys.
            if (400..<500).contains(answer.status), answer.status != 429, status == 0 { return .refused(words) }
            return .notNow(words)
        }
    }
}
