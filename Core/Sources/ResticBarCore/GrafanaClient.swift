import Foundation

/// Makes, finds and ends silences in Grafana's own Alertmanager.
public struct GrafanaClient {
    public struct Silence: Codable, Equatable {
        public var id: String
        public var endsAt: Date

        public init(id: String, endsAt: Date) {
            self.id = id
            self.endsAt = endsAt
        }
    }

    public static let createdBy = "ResticBar"
    /// How Grafana's own answer for a silence it doesn't have ends its `messageId`.
    static let notFound = "silences.notFound"

    private let settings: Settings.Grafana
    private let secrets: SecretStore
    private let transport: WebTransport

    public init(settings: Settings.Grafana, secrets: SecretStore, transport: WebTransport) {
        self.settings = settings
        self.secrets = secrets
        self.transport = transport
    }

    private var base: URL { Web.address(settings.url, "/api/alertmanager/grafana/api/v2") }

    /// The token, for taking it out of anything that is said about an answer.
    private var token: String { (try? secrets.read(.grafanaToken).get()) ?? "" }

    private func request(_ method: String, _ path: String, body: Data? = nil) -> Result<WebAnswer, WebFailure> {
        let token: String
        switch secrets.read(.grafanaToken) {
        case .success(let read): token = read
        case .failure(let why): return .failure(WebFailure("no token for Grafana: \(why.words)"))
        }
        var headers = ["Authorization": "Bearer \(token)"]
        if body != nil { headers["Content-Type"] = "application/json" }
        switch transport.send(WebRequest(method: method, url: Web.address(base, path), headers: headers, body: body)) {
        case .failure(let failure): return .failure(WebFailure("Grafana wasn't reached: \(failure.text)"))
        case .success(let answer): return .success(answer)
        }
    }

    /// Every silence with exactly this comment that isn't expired, the one that ends last first.
    /// Only a list is an answer. Anything else is a failure, a refusal too: "none" has to mean that
    /// Grafana was asked and has none.
    public func findSilences(comment: String) -> Result<[Silence], WebFailure> {
        switch request("GET", "/silences") {
        case .failure(let failure):
            return .failure(failure)
        case .success(let answer):
            guard answer.status == 200, let list = try? JSONSerialization.jsonObject(with: answer.body) as? [[String: Any]] else {
                return .failure(WebFailure(Web.words(for: answer, from: "Grafana", hiding: [token]), status: answer.status))
            }
            let found: [Silence] = list.compactMap { entry in
                guard entry["comment"] as? String == comment,
                      let state = (entry["status"] as? [String: Any])?["state"] as? String, state != "expired",
                      let id = entry["id"] as? String, GrafanaClient.isIdentifier(id),
                      let endsAt = (entry["endsAt"] as? String).flatMap(Web.time) else { return nil }
                return Silence(id: id, endsAt: endsAt)
            }
            return .success(found.sorted { $0.endsAt > $1.endsAt })
        }
    }

    public func makeSilence(from: Date, to: Date, comment: String) -> Result<Silence, WebFailure> {
        let object: [String: Any] = [
            "matchers": settings.matchers.map { ["name": $0.name, "value": $0.value, "isRegex": $0.isRegex, "isEqual": $0.isEqual] as [String: Any] },
            "startsAt": Web.text(from), "endsAt": Web.text(to),
            "createdBy": GrafanaClient.createdBy, "comment": comment,
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return .failure(WebFailure("the silence couldn't be written as JSON"))
        }
        switch request("POST", "/silences", body: body) {
        case .failure(let failure):
            return .failure(failure)
        case .success(let answer):
            guard (200..<300).contains(answer.status),
                  let id = (try? JSONSerialization.jsonObject(with: answer.body) as? [String: Any])?["silenceID"] as? String,
                  !id.isEmpty else {
                return .failure(WebFailure(Web.words(for: answer, from: "Grafana", hiding: [token]), status: answer.status))
            }
            return .success(Silence(id: id, endsAt: to))
        }
    }

    /// Ends a silence. One that is gone or has expired already counts as ended.
    public func endSilence(id: String) -> Result<Void, WebFailure> {
        guard GrafanaClient.isIdentifier(id) else { return .success(()) }
        let deleted: WebAnswer
        switch request("DELETE", "/silence/\(id)") {
        case .failure(let failure): return .failure(failure)
        case .success(let answer): deleted = answer
        }
        // Grafana's own 200 has a JSON object. A 200 from something in front of it, as a sign-in page, ends nothing.
        if deleted.status == 200, (try? JSONSerialization.jsonObject(with: deleted.body)) is [String: Any] { return .success(()) }
        // Not ended by this request. It may be gone or expired all the same.
        if case .success(let read) = request("GET", "/silence/\(id)") {
            let object = try? JSONSerialization.jsonObject(with: read.body) as? [String: Any]
            // "Not found" counts only in Grafana's own words. A 404 from something in front of it says
            // nothing about the silence.
            if read.status == 404, let kind = object?["messageId"] as? String, kind.hasSuffix(GrafanaClient.notFound) { return .success(()) }
            if read.status == 200, let state = (object?["status"] as? [String: Any])?["state"] as? String, state == "expired" {
                return .success(())
            }
        }
        return .failure(WebFailure(Web.words(for: deleted, from: "Grafana", hiding: [token]), status: deleted.status))
    }

    /// An identifier goes into an address only if it is letters, digits and hyphens.
    static func isIdentifier(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}
