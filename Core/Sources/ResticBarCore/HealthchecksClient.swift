import Foundation

/// One check on a Healthchecks server, as the settings name it.
public struct ServerCheck: Codable, Equatable {
    public enum Status: String, Codable, Equatable {
        case up
        case down
        /// Its report is late, and still inside its grace time.
        case grace
        case paused
        /// It has never reported.
        case new
        case unknown

        /// The worst first: several checks of one name count as the worst of them.
        static let worstFirst: [Status] = [.down, .grace, .paused, .new, .unknown, .up]
    }

    public var name: String
    public var status: Status
    /// Its job has started and not reported yet.
    public var started: Bool
    /// Its last report, a success or a failure.
    public var lastPing: Date?

    public init(name: String, status: Status, started: Bool = false, lastPing: Date? = nil) {
        self.name = name
        self.status = status
        self.started = started
        self.lastPing = lastPing
    }
}

/// The results of the server's own jobs, as Healthchecks last gave them.
public struct ServerResults: Codable, Equatable {
    /// When Healthchecks last answered.
    public var asked: Date?
    /// Since when it hasn't. A good answer removes it.
    public var askFailed: Date?
    public var failedText: String?
    /// One for each name of the settings that Healthchecks lists, in the settings' order.
    public var checks: [ServerCheck]
    /// The names of the settings that Healthchecks doesn't list.
    public var missing: [String]

    public init(asked: Date? = nil, askFailed: Date? = nil, failedText: String? = nil, checks: [ServerCheck] = [], missing: [String] = []) {
        self.asked = asked
        self.askFailed = askFailed
        self.failedText = failedText
        self.checks = checks
        self.missing = missing
    }

    /// An asking that failed.
    public static func failed(_ text: String, now: Date) -> ServerResults { ServerResults(askFailed: now, failedText: text) }

    /// This asking after the one `before`. One that failed keeps what was known, and since when there is no answer.
    public func following(_ before: ServerResults?) -> ServerResults {
        guard asked == nil, var kept = before else { return self }
        kept.askFailed = kept.askFailed ?? askFailed
        kept.failedText = failedText
        return kept
    }

    /// As the helper hands it to the menu bar item, on one line.
    public func json() -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }

    public init?(json: Data) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let read = try? decoder.decode(ServerResults.self, from: json) else { return nil }
        self = read
    }
}

/// Reads the checks from Healthchecks with its read-only key.
public struct HealthchecksClient {
    /// How old an answer may get before Healthchecks is asked again, and how old when the menu is opened.
    public static let interval: TimeInterval = 15 * 60
    public static let intervalWhenOpened: TimeInterval = 60

    /// Whether to ask now: never asked, asked with other settings, or the last asking is old enough.
    public static func isDue(settings: Settings.Healthchecks, lastSettings: Settings.Healthchecks?, lastTried: Date?,
                             now: Date, opened: Bool) -> Bool {
        guard settings == lastSettings, let lastTried else { return true }
        return now.timeIntervalSince(lastTried) >= (opened ? intervalWhenOpened : interval)
    }

    private let settings: Settings.Healthchecks
    private let secrets: SecretStore
    private let transport: WebTransport

    public init(settings: Settings.Healthchecks, secrets: SecretStore, transport: WebTransport) {
        self.settings = settings
        self.secrets = secrets
        self.transport = transport
    }

    /// Asks once.
    public func ask(now: Date) -> ServerResults {
        let key: String
        switch secrets.read(.healthchecksKey) {
        case .success(let read): key = read
        case .failure(let why): return .failed("no key for Healthchecks: \(why.words)", now: now)
        }
        // The last slash is part of the address: without it Healthchecks answers with a redirect.
        let request = WebRequest(method: "GET", url: Web.address(settings.url, "/api/v3/checks/"), headers: ["X-Api-Key": key])
        switch transport.send(request) {
        case .failure(let failure):
            return .failed("Healthchecks wasn't reached: \(failure.text)", now: now)
        case .success(let answer):
            guard answer.status == 200,
                  let object = try? JSONSerialization.jsonObject(with: answer.body) as? [String: Any],
                  let list = object["checks"] as? [[String: Any]] else {
                return .failed(Web.words(for: answer, from: "Healthchecks", hiding: [key]), now: now)
            }
            var checks: [ServerCheck] = []
            var missing: [String] = []
            for name in settings.checks {
                let same = list.filter { $0["name"] as? String == name }.map { entry in
                    ServerCheck(name: name, status: ServerCheck.Status(rawValue: entry["status"] as? String ?? "") ?? .unknown,
                                started: entry["started"] as? Bool ?? false,
                                lastPing: (entry["last_ping"] as? String).flatMap(Web.time))
                }
                guard !same.isEmpty else {
                    missing.append(name)
                    continue
                }
                let worst = ServerCheck.Status.worstFirst.first { status in same.contains { $0.status == status } } ?? .unknown
                checks.append(ServerCheck(name: name, status: worst, started: same.contains { $0.started },
                                          lastPing: same.compactMap { $0.lastPing }.max()))
            }
            return ServerResults(asked: now, checks: checks, missing: missing)
        }
    }
}
