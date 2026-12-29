import XCTest
@testable import ResticBarCore

/// The real client through the real network, against a Grafana that scripts/record-grafana-fixtures.sh starts.
/// Without that script's two environment variables it is skipped.
final class GrafanaLiveTests: XCTestCase {
    func testASilenceIsMadeFoundAndEnded() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["RESTICBAR_LIVE_GRAFANA"], let tokenFile = environment["RESTICBAR_LIVE_GRAFANA_TOKEN_FILE"],
              let url = URL(string: address) else {
            throw XCTSkip("no Grafana to test against: scripts/record-grafana-fixtures.sh starts one")
        }
        let secrets = FakeSecrets()
        secrets[.grafanaToken] = try String(contentsOfFile: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let settings = Settings.Grafana(url: url, matchers: [Settings.Matcher(name: "resticbar_live_test", value: "made-up", isRegex: false, isEqual: true)],
                                        silenceMarginMinutes: 2)
        let client = GrafanaClient(settings: settings, secrets: secrets, transport: SystemWebTransport())
        let comment = "A live test of ResticBar \(UUID().uuidString)"
        let now = Date()

        XCTAssertEqual(try client.findSilences(comment: comment).get(), [])
        let made = try client.makeSilence(from: now, to: now.addingTimeInterval(300), comment: comment).get()
        XCTAssertFalse(made.id.isEmpty)
        let found = try XCTUnwrap(try client.findSilences(comment: comment).get().first)
        XCTAssertEqual(found.id, made.id)
        XCTAssertEqual(found.endsAt.timeIntervalSince(now), 300, accuracy: 2)

        XCTAssertNoThrow(try client.endSilence(id: made.id).get())
        XCTAssertEqual(try client.findSilences(comment: comment).get(), [])
        XCTAssertNoThrow(try client.endSilence(id: made.id).get())
        XCTAssertNoThrow(try client.endSilence(id: "00000000-0000-4000-8000-000000000000").get())
    }
}
