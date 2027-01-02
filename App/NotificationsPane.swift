import ResticBarCore
import SwiftUI

/// What tells the owner of a failure away from this Mac.
struct NotificationsPane: View {
    @ObservedObject var model: SettingsModel
    let values: SettingsValues

    var body: some View {
        Form {
            Section("Pushover") { PushoverFields(model: model, values: values) }
        }
        .paneForm()
    }
}

/// Pushover's switch and its two keys. Until both are saved they are filled in first, and saved when it is turned on. After that each
/// counts when it is left.
private struct PushoverFields: View {
    @ObservedObject var model: SettingsModel
    let values: SettingsValues
    /// What is typed until then.
    @State private var token = ""
    @State private var user = ""

    private var isOn: Bool { values.settings.pushover }
    private var isSetUp: Bool { isOn || Secret.ofPushover.allSatisfy { model.secrets[$0] == "saved" } }

    var body: some View {
        SavedToggle(title: "Send notifications", isOn: isOn) { on, done in
            guard isSetUp else {
                return model.savePushover([.pushoverToken: token, .pushoverUser: user], turnsOn: true) { problem in
                    if problem == nil { (token, user) = ("", "") }
                    model.refuse(at: .pushover, problem)
                    done()
                }
            }
            model.change(.pushover(on), at: .pushover) { _ in done() }
        } below: {
            Refused(model.refused[.pushover])
        }
        .disabled(!isSetUp && (token.isEmpty || user.isEmpty))
        Group {
            KeyRow(model: model, title: "API token", secret: .pushoverToken, name: "token", isSetUp: isSetUp, typed: $token)
            KeyRow(model: model, title: "User key", secret: .pushoverUser, name: "user key", isSetUp: isSetUp, typed: $user)
        }
        .disabled(isSetUp && !isOn)
    }
}

/// A key's row.
private struct KeyRow: View {
    @ObservedObject var model: SettingsModel
    let title: String
    let secret: Secret
    /// "token"
    let name: String
    let isSetUp: Bool
    /// What is typed until Pushover is set up.
    @Binding var typed: String

    var body: some View {
        SettingRow(title) {
            if isSetUp {
                SavedField(title: title, value: model.secretValues[secret] ?? "", secret: "the \(name)") { text, done in
                    // Emptied: the saved one stands there again.
                    guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                        model.refuse(at: .key(secret), nil)
                        return done(true)
                    }
                    model.savePushover([secret: text], turnsOn: false) { problem in
                        model.refuse(at: .key(secret), problem)
                        done(problem == nil)
                    }
                } onSame: {
                    model.refuse(at: .key(secret), nil)
                }
            } else {
                Input(title: title, text: $typed, secret: "the \(name)")
                    .onReceive(NotificationCenter.default.publisher(for: SettingsWindow.isClosing)) { _ in typed = "" }
            }
        } below: {
            if isSetUp { KeychainTrouble(model: model, secret: secret, name: name) }
            Refused(model.refused[.key(secret)])
        }
    }
}
