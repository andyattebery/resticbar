import Foundation

/// One request to a service.
public struct WebRequest: Equatable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

/// What a service answered: any status, good or not.
public struct WebAnswer: Equatable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data = Data()) {
        self.status = status
        self.body = body
    }
}

/// No answer at all, or one that isn't good. Its text never holds a key or an address.
public struct WebFailure: Error, Equatable {
    public var text: String
    /// The status of the answer that wasn't good. nil when there was no answer at all.
    public var status: Int?

    public init(_ text: String, status: Int? = nil) {
        self.text = text
        self.status = status
    }
}

/// The network. A test passes a stand-in.
public protocol WebTransport {
    func send(_ request: WebRequest) -> Result<WebAnswer, WebFailure>
}

/// The real network. It blocks its caller until the answer: the menu bar item calls it only on a queue
/// of its own, and the helper on its main thread, which has nothing else to do then.
public final class SystemWebTransport: NSObject, WebTransport, URLSessionTaskDelegate {
    public static let requestTimeout: TimeInterval = 15
    public static let exchangeTimeout: TimeInterval = 20

    private var session: URLSession!

    public override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = SystemWebTransport.requestTimeout
        configuration.timeoutIntervalForResource = SystemWebTransport.exchangeTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: OperationQueue())
    }

    public func send(_ request: WebRequest) -> Result<WebAnswer, WebFailure> {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        var result: Result<WebAnswer, WebFailure> = .failure(WebFailure("no answer"))
        let done = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: urlRequest) { data, response, error in
            if let http = response as? HTTPURLResponse {
                result = .success(WebAnswer(status: http.statusCode, body: data ?? Data()))
            } else {
                result = .failure(WebFailure(SystemWebTransport.words(for: error)))
            }
            done.signal()
        }
        task.resume()
        done.wait()
        return result
    }

    /// A key never follows a redirect: the redirect itself is the answer.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    /// Why there was no answer, in the system's short words. The error's own description can name the
    /// address, so only its kind is said.
    static func words(for error: Error?) -> String {
        guard let error = error as? URLError else { return "no answer" }
        switch error.code {
        case .timedOut: return "no answer in time"
        case .cannotFindHost, .dnsLookupFailed: return "the server's name wasn't found"
        case .cannotConnectToHost: return "the server refused the connection"
        case .notConnectedToInternet, .networkConnectionLost: return "no network"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected:
            return "the secure connection failed"
        case .appTransportSecurityRequiresSecureConnection: return "macOS refuses an address that isn't https"
        default: return "no answer (URL error \(error.code.rawValue))"
        }
    }
}

/// What the three clients share.
public enum Web {
    /// A key from its file, without the white space around it. nil for an empty or unreadable file.
    public static func key(fromFile path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else { return nil }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Fields as `application/x-www-form-urlencoded`.
    public static func form(_ fields: [(String, String)]) -> Data {
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
        return Data(fields.map { encode($0.0) + "=" + encode($0.1) }.joined(separator: "&").utf8)
    }

    /// The base without a slash at its end, then the path as given. So a base with or without a slash
    /// gives the same address, and a path's own last slash stays.
    public static func address(_ base: URL, _ path: String) -> URL {
        var text = base.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return URL(string: text + path) ?? base
    }

    public static let maxWords = 200

    /// What is said about an answer: the service, the status, and the answer's own `message` or `errors`.
    /// Never a request's header, never an address. A key that the answer hands back is taken out.
    public static func words(for answer: WebAnswer, from service: String, hiding keys: [String] = []) -> String {
        var text = "\(service) answered \(answer.status)"
        if let object = try? JSONSerialization.jsonObject(with: answer.body) as? [String: Any] {
            var more: String?
            if let message = object["message"] as? String {
                more = message
            } else if let errors = object["errors"] as? [String], !errors.isEmpty {
                more = errors.joined(separator: "; ")
            }
            if var more, !more.isEmpty {
                for key in keys where !key.isEmpty { more = more.replacingOccurrences(of: key, with: "<key>") }
                text += ": " + String(more.prefix(maxWords))
            }
        }
        return text
    }

    /// A time as a service wrote it: ISO 8601, with or without a fraction of a second.
    public static func time(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// A time for a service: ISO 8601 in UTC, with whole seconds.
    public static func text(_ time: Date) -> String {
        ISO8601DateFormatter().string(from: time)
    }
}
