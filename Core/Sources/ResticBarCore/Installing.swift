import Foundation

/// What an installer hands over: the settings and the secrets, each as one JSON object. Both are checked whole before
/// anything is saved, and what is said names keys and never a value.
public enum Installing {
    // MARK: - the settings

    /// Checks settings that aren't saved yet, and that the secrets could be saved now. It saves nothing: an installer asks
    /// this before it takes anything away.
    public static func checkSettings(json: Data, locations: Locations, secrets: SecretStore, say: (String) -> Void) -> Int32 {
        guard checked(json, locations: locations, say: say) != nil else { return Outcome.exitBadSettings }
        if secrets.isLocked {
            say(SecretRefusal.locked.words)
            return Outcome.exitKeychain
        }
        say("settings: ok")
        return 0
    }

    /// Saves settings that are right, and says each key that this changed or removed. Whoever saves last wins, so this is
    /// how an installer can say what it put back.
    public static func writeSettings(json: Data, locations: Locations, say: (String) -> Void) -> Int32 {
        guard let new = checked(json, locations: locations, say: say) else { return Outcome.exitBadSettings }
        let saved = locations.preferences.read(SettingsReader.keys + SettingsReader.retiredKeys)
        let changed = new.filter { key, value in saved[key].map { SettingsEditor.differ($0, value) } ?? true }
        let gone = saved.keys.filter { new[$0] == nil }.sorted()
        // Beside them what it handed over, so that the app can say what differs since. The lists are on the disk by now.
        let record = self.record(of: new, locations: locations)
        let before = locations.preferences.read(SettingsEditor.Extra.all)
        let recordIsNew = record.contains { key, value in before[key].map { SettingsEditor.differ($0, value) } ?? true }
        let forgets = Array(locations.preferences.read(SettingsEditor.Extra.retired).keys)
        let setsBefore = SettingsReader.asFarAsReadable(saved.filter { SettingsReader.keys.contains($0.key) }, locations: locations)?.sets ?? []
        if !changed.isEmpty || !gone.isEmpty || recordIsNew || !forgets.isEmpty {
            guard locations.preferences.write(changed.merging(record) { $1 }, removing: gone + forgets) else {
                say("the settings couldn’t be saved")
                return 1
            }
        }
        guard !changed.isEmpty || !gone.isEmpty else {
            say("settings: unchanged")
            return 0
        }
        if let sets = SettingsReader.asFarAsReadable(new, locations: locations)?.sets {
            Ping.forget(before: setsBefore, after: sets, store: StateStore(folder: locations.stateFolder))
        }
        changed.keys.sorted().forEach { say("changed: \($0)") }
        gone.forEach { say("removed: \($0)") }
        return 0
    }

    /// The settings as they are to be saved, or nil with every mistake said.
    private static func checked(_ json: Data, locations: Locations, say: (String) -> Void) -> [String: Any]? {
        guard let top = object(json) else {
            say("invalid input: expected the settings as a JSON object")
            return nil
        }
        if case .wrong(let problems) = SettingsReader.check(top, locations: locations) {
            problems.forEach(say)
            return nil
        }
        return top
    }

    private static func record(of settings: [String: Any], locations: Locations) -> [String: Any] {
        let read = SettingsReader.asFarAsReadable(settings, locations: locations)
        let files = Set(read?.sets.flatMap { $0.excludeFiles } ?? [])
        return [SettingsEditor.Extra.installerSettings: settings,
                SettingsEditor.Extra.installerLists: Dictionary(uniqueKeysWithValues: files.map { ($0, SettingsEditor.text(of: $0)) })]
    }

    // MARK: - the secrets

    /// Saves the secrets, and removes those that aren't handed over. An item that this build can't read is saved anew: that
    /// is how a new build takes over from the one before.
    public static func writeSecrets(json: Data, locations: Locations, secrets: SecretStore, say: (String) -> Void) -> Int32 {
        guard let top = object(json) else {
            say("invalid input: expected the secrets as a JSON object")
            return Outcome.exitUsage
        }
        var values: [Secret: String] = [:]
        var mistakes: [String] = []
        for (name, value) in top.sorted(by: { $0.key < $1.key }) {
            let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let secret = Secret(rawValue: name), !text.isEmpty {
                values[secret] = text
            } else {
                mistakes.append(Secret(rawValue: name) == nil ? "unknown key: \(name)" : "\(name) must be text, and not empty")
            }
        }
        // One whose text is wrong was said already.
        mistakes += Secret.ofTheRepository.filter { top[$0.rawValue] == nil }.map { "\($0.rawValue) is missing" }
        guard mistakes.isEmpty else {
            mistakes.forEach(say)
            return Outcome.exitUsage
        }
        // Before anything is touched: an item that was deleted couldn't be saved again.
        guard !secrets.isLocked else {
            say(SecretRefusal.locked.words)
            return Outcome.exitKeychain
        }

        var failed = false
        /// Whether the keychain answered.
        func remove(_ name: String, _ answer: Result<Bool, SecretRefusal>) -> Bool {
            switch answer {
            case .success(let wasThere):
                if wasThere { say("removed: \(name)") }
                return true
            case .failure(let why):
                failed = true
                say("could not remove \(name): \(why.words)")
                return why != .noAnswer
            }
        }
        for secret in Secret.allCases {
            if let value = values[secret] {
                if case .success(value) = secrets.read(secret) {
                    say("unchanged: \(secret.rawValue)")
                    continue
                }
                let refusal = save(value, as: secret, in: secrets)
                say(refusal.map { "could not save \(secret.rawValue): \($0.words)" } ?? "saved: \(secret.rawValue)")
                if refusal != nil { failed = true }
                // The next one would wait as long again.
                if refusal == .noAnswer { return Outcome.exitKeychain }
            } else if !remove(secret.rawValue, secrets.remove(secret)) {
                return Outcome.exitKeychain
            }
        }
        for name in Secret.retired where !remove(name, secrets.remove(named: name)) { return Outcome.exitKeychain }
        // All of them are the installer's own again.
        let marks = SettingsEditor.Extra.keysChangedHere
        if !failed, locations.preferences.read([marks])[marks] != nil { _ = locations.preferences.write([:], removing: [marks]) }
        return failed ? Outcome.exitKeychain : 0
    }

    /// Saves it and reads it back: only an item that this build can read is any use.
    private static func save(_ value: String, as secret: Secret, in secrets: SecretStore) -> SecretRefusal? {
        if let refusal = secrets.save(value, as: secret) { return refusal }
        switch secrets.read(secret) {
        case .success(let read): return read == value ? nil : .missing
        case .failure(let why): return why
        }
    }

    private static func object(_ json: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
    }
}
