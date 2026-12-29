import ResticBarCore
import SwiftUI

/// The services that the app can use. Each is of use without the others, and each field counts when it is left. One that isn't
/// set up yet is filled in first, and saved as a whole when it is switched on.
struct ServicesPane: View {
    @ObservedObject var status: StatusModel
    @ObservedObject var model: SettingsModel
    let values: SettingsValues

    var body: some View {
        Form {
            Section("Healthchecks") { HealthchecksFields(status: status, model: model, values: values) }
            Section("Grafana") { GrafanaFields(status: status, model: model, values: values) }
            Section("Pushover") { PushoverFields(model: model, values: values) }
        }
        .paneForm()
    }
}

/// The switch of a service.
private struct ServiceSwitch<Below: View>: View {
    @ObservedObject var model: SettingsModel
    let service: Service
    let title: String
    let isOn: Bool
    let isSetUp: Bool
    /// Whether all fields of one that isn't set up yet are filled in.
    var isComplete = false
    /// Saves all of them.
    var setUp: (@escaping (String?) -> Void) -> Void = { $0(nil) }
    @ViewBuilder let below: Below

    var body: some View {
        SavedToggle(title: title, isOn: isOn) { on, done in
            guard isSetUp else {
                return setUp { problem in
                    model.refuse(at: .service(service), problem)
                    done()
                }
            }
            model.change(.service(service, on: on), at: .service(service)) { _ in done() }
        } below: {
            below
            Refused(model.refused[.service(service)])
        }
        .disabled(!isSetUp && !isComplete)
    }
}

/// A key's row.
private struct KeyRow: View {
    @ObservedObject var model: SettingsModel
    let service: Service
    let title: String
    let secret: Secret
    /// "key"
    let name: String
    let isSetUp: Bool
    /// What is typed for a service that isn't set up yet.
    @Binding var typed: String
    var onSaved: () -> Void = {}

    var body: some View {
        SettingRow(title) {
            if isSetUp {
                SavedField(title: title, value: model.secretValues[secret] ?? "", prompt: "Paste it here", secret: "the \(name)") { text, done in
                    // Emptied: the saved one stands there again.
                    guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                        model.refuse(at: .key(secret), nil)
                        return done(true)
                    }
                    model.save(text, as: secret, of: service) { isSaved in
                        done(isSaved)
                        if isSaved { onSaved() }
                    }
                } onSame: {
                    model.refuse(at: .key(secret), nil)
                }
            } else {
                Input(title: title, text: $typed, prompt: "Paste it here", secret: "the \(name)")
                    .onReceive(NotificationCenter.default.publisher(for: SettingsWindow.isClosing)) { _ in typed = "" }
            }
        } below: {
            if isSetUp { KeychainTrouble(model: model, secret: secret, name: name) }
            Refused(model.refused[.key(secret)])
        }
    }
}

private struct HealthchecksFields: View {
    @ObservedObject var status: StatusModel
    @ObservedObject var model: SettingsModel
    let values: SettingsValues
    /// Until it is set up.
    @State private var url = ""
    @State private var checks: [ListRow] = []
    @State private var key = ""

    private var saved: SavedSettings.Healthchecks? { values.settings.healthchecks ?? values.kept.healthchecks }
    private var isOn: Bool { values.settings.healthchecks != nil }
    private var hasKey: Bool { !key.isEmpty || model.secrets[.healthchecksKey] == "saved" }
    private var names: [String] { checks.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    var body: some View {
        ServiceSwitch(model: model, service: .healthchecks, title: "Show the server's checks in the menu", isOn: isOn, isSetUp: saved != nil,
                      isComplete: !url.isEmpty && !names.isEmpty && hasKey, setUp: { done in
            model.save(.healthchecks, .healthchecks(url: url, checks: names), keys: key.isEmpty ? [:] : [.healthchecksKey: key]) { problem in
                if problem == nil {
                    (url, checks, key) = ("", [], "")
                    status.askTheServerAnew()
                }
                done(problem)
            }
        }) {
            if saved == nil { Text("Fill in the fields below first.") }
            if isOn {
                if status.askingServer { Text("Asking Healthchecks…") } else if let trouble = status.serverTrouble { Problem(text: "No answer: \(trouble)") } else if let line = status.menu.serverLine {
                    Text(line.detail.title)
                }
            }
        }
        Group {
            SettingRow("Address") {
                if let saved {
                    SavedField(title: "Address", value: saved.url.absoluteString) { text, done in
                        model.change(typed: .healthchecks(url: text), at: .address(.healthchecks)) { isSaved in
                            done(isSaved)
                            if isSaved { status.askTheServerAnew() }
                        }
                    } onSame: {
                        model.refuse(at: .address(.healthchecks), nil)
                    }
                } else {
                    Input(title: "Address", text: $url, prompt: "https://healthchecks.example.com")
                }
            } below: {
                Refused(model.refused[.address(.healthchecks)])
            }
            KeyRow(model: model, service: .healthchecks, title: "Read-only key", secret: .healthchecksKey, name: "key", isSetUp: saved != nil, typed: $key,
                   onSaved: status.askTheServerAnew)
            VStack(alignment: .leading, spacing: 6) {
                Text("Checks")
                if let saved {
                    SavedList(title: "Checks", one: "a check", saved: saved.checks, checked: { texts in texts.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }, save: { names, done in
                        model.change(typed: .healthchecks(checks: names), at: .checks) { isSaved in
                            done()
                            if isSaved { status.askTheServerAnew() }
                        }
                    }, onSame: { model.refuse(at: .checks, nil) }, field: checkField)
                } else {
                    ValueList(title: "Checks", one: "a check", rows: $checks, field: checkField)
                }
                Refused(model.refused[.checks]).font(.subheadline)
            }
        }
        .disabled(saved != nil && !isOn)
    }

    private func checkField(_ row: Binding<ListRow>) -> some View {
        TextField("Check", text: row.text, prompt: Text("Its name in Healthchecks")).labelsHidden()
    }
}

private struct GrafanaFields: View {
    @ObservedObject var status: StatusModel
    @ObservedObject var model: SettingsModel
    let values: SettingsValues

    private var saved: SavedSettings.Grafana? { values.settings.grafana ?? values.kept.grafana }
    private var isOn: Bool { values.settings.grafana != nil }
    private var isOpen: Bool { status.menu.hasOpenSilence }

    var body: some View {
        ServiceSwitch(model: model, service: .grafana, title: "Silence the alert during a pause", isOn: isOn, isSetUp: saved != nil) {
            if saved == nil { Text("An installer sets it up: it names the alerts that a pause silences.") }
            if isOpen { Text("A pause's silence is still being looked after. Grafana can be changed when it is over.") }
        }
        .disabled(isOpen)
        if let saved {
            Group {
                SettingRow("Address") {
                    SavedField(title: "Address", value: saved.url.absoluteString) { text, done in
                        model.change(typed: .grafana(url: text), at: .address(.grafana), answer: done)
                    } onSame: {
                        model.refuse(at: .address(.grafana), nil)
                    }
                } below: {
                    Refused(model.refused[.address(.grafana)])
                }
                KeyRow(model: model, service: .grafana, title: "Service account's token", secret: .grafanaToken, name: "token", isSetUp: true, typed: .constant(""))
                SettingRow("Stays silent after a pause") {
                    SavedPicker(title: "Stays silent after a pause", value: saved.silenceMarginMinutes, choices: [0, 60, 120, 240, 360, 720, 1440],
                                words: { $0 == 0 ? "Not at All" : "For \(SettingsEditor.wait($0).capitalized)" }) { minutes, done in
                        model.change(.grafana(marginMinutes: minutes), at: .margin) { _ in done() }
                    }
                } below: {
                    Refused(model.refused[.margin])
                }
            }
            .disabled(!isOn || isOpen)
            LabeledContent("Alerts it silences") {
                Text(saved.matchers.map(words).joined(separator: "\n")).multilineTextAlignment(.trailing).textSelection(.enabled)
            }
        }
    }

    private func words(_ matcher: SavedSettings.Matcher) -> String {
        "\(matcher.name) \(matcher.isEqual ? (matcher.isRegex ? "=~" : "=") : (matcher.isRegex ? "!~" : "!=")) \(matcher.value)"
    }
}

private struct PushoverFields: View {
    @ObservedObject var model: SettingsModel
    let values: SettingsValues
    /// Until it is set up.
    @State private var token = ""
    @State private var user = ""

    private var isOn: Bool { values.settings.pushover }
    private var isSetUp: Bool { isOn || values.kept.pushover || Service.pushover.secrets.allSatisfy { model.secrets[$0] == "saved" } }

    var body: some View {
        ServiceSwitch(model: model, service: .pushover, title: "Send notifications", isOn: isOn, isSetUp: isSetUp, isComplete: !token.isEmpty && !user.isEmpty, setUp: { done in
            model.save(.pushover, .service(.pushover, on: true), keys: [.pushoverToken: token, .pushoverUser: user]) { problem in
                if problem == nil { (token, user) = ("", "") }
                done(problem)
            }
        }) {
            if !isSetUp { Text("Fill in the fields below first.") }
        }
        Group {
            KeyRow(model: model, service: .pushover, title: "Application's token", secret: .pushoverToken, name: "token", isSetUp: isSetUp, typed: $token)
            KeyRow(model: model, service: .pushover, title: "User key", secret: .pushoverUser, name: "user key", isSetUp: isSetUp, typed: $user)
        }
        .disabled(isSetUp && !isOn)
    }
}
