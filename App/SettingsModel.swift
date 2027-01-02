import AppKit
import Foundation
import ResticBarCore

/// The app's settings. SwiftUI has a scene of that name.
typealias SavedSettings = Settings

/// What the settings window shows, and what has the helper change it. It saves nothing itself. Main thread only, but for
/// what runs on its queues.
final class SettingsModel: ObservableObject {
    /// nil until it was read once.
    @Published private(set) var state: SettingsState?
    /// What the keychain says of each secret: "saved", "missing", or why it doesn't give it.
    @Published private(set) var secrets: [Secret: String] = [:]
    /// The passwords and keys themselves, while the window is open.
    @Published private(set) var secretValues: [Secret: String] = [:]
    /// What is in the repository's fields. nil until the passwords were asked for.
    @Published var repository: RepositoryDraft?
    @Published private(set) var isTryingTheRepository = false
    @Published private(set) var repositoryProblem: String?
    /// It opens, and has no backups under this name. Saving once more saves it all the same.
    @Published private(set) var repositoryIsEmpty = false
    /// Why the last change of one of the panes' own fields wasn't saved.
    @Published private(set) var refused: [SettingsValues.Item: String] = [:]
    /// What is being saved from one of the panes.
    @Published private(set) var saving: Set<SettingsValues.Item> = []
    /// The set that the pane "Backups" shows.
    @Published var selected: String?

    /// Something was saved: the menu reads everything again.
    var onSaved: () -> Void = {}
    /// An installer put back a key of Healthchecks that was changed here.
    var onServerKeyPutBack: () -> Void = {}

    private let editor = SettingsEditor(locations: Surroundings.locations)
    /// Saving waits here, one thing after the other. It can take a while: a job is loaded, a repository is tried.
    private let work = DispatchQueue(label: "settings")
    private let reading = DispatchQueue(label: "settings-read")
    private let keychain = DispatchQueue(label: "secrets")
    /// restic can take 15 minutes to give up.
    private let asking = DispatchQueue(label: "settings-repository")
    private var attempt: Attempt?
    private var isOpen = false
    /// Whether the helper was asked for the values since the window opened.
    @Published private(set) var hasAskedForValues = false

    var home: String { Surroundings.locations.home.path }

    var values: SettingsValues? {
        if case .right(let values) = state { return values }
        return nil
    }

    // MARK: - reading

    /// The window opened, or came to the front.
    func opened() {
        isOpen = true
        read()
        readSecrets()
    }

    /// The window closed. What couldn't be saved then is no news when it opens again.
    func closed() {
        // Its changes were discarded, or are saved already.
        attempt?.stop()
        refused = [:]
        isOpen = false
        secretValues = [:]
        hasAskedForValues = false
        repository = nil
        forgetTheRepositorysAnswer()
    }

    func read() {
        reading.async {
            let state = self.editor.state()
            DispatchQueue.main.async { self.take(state) }
        }
    }

    private func take(_ state: SettingsState) {
        // It is read again when the window opens.
        guard state.replaces(self.state, isOpen: isOpen) else { return }
        let keyWasOurs = values?.keysChangedHere.contains(.healthchecksKey) == true
        if state != self.state { self.state = state }
        if keyWasOurs, let values, !values.keysChangedHere.contains(.healthchecksKey) { onServerKeyPutBack() }
        guard let sets = values?.settings.sets else { return }
        if !sets.contains(where: { $0.name == selected }) { selected = sets.first?.name }
        fillTheRepository()
    }

    private func readSecrets() {
        keychain.async {
            let answer = HelperProgram.run(["secrets", "status"])
            var read: [Secret: String] = [:]
            for line in answer.lines {
                let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, let secret = Secret(rawValue: parts[0]) { read[secret] = parts[1] }
            }
            // Never logged, whatever comes of it.
            let shown = HelperProgram.run(["secrets", "show"])
            let given = shown.end == .exit(0) ? (try? JSONDecoder().decode([String: String].self, from: shown.output)) ?? [:] : [:]
            DispatchQueue.main.async {
                self.secrets = read
                let values = Dictionary(uniqueKeysWithValues: given.compactMap { name, value in Secret(rawValue: name).map { ($0, value) } })
                if self.isOpen, values != self.secretValues { self.secretValues = values }
                if self.isOpen, !self.hasAskedForValues { self.hasAskedForValues = true }
                self.fillTheRepository()
            }
        }
    }

    /// Why a change couldn't be saved, before anybody tries. nil: it could.
    func problem(with change: SettingsChange) -> String? {
        let problems = editor.problems(with: change)
        return problems.isEmpty ? nil : problems.joined(separator: "\n")
    }

    // MARK: - saving

    /// Saves one change of a pane's own field. The reason stands beside it if it can't be.
    func change(_ change: SettingsChange, at item: SettingsValues.Item, done: @escaping (String?) -> Void = { _ in }) {
        refused[item] = nil
        saving.insert(item)
        save([change]) { problem in
            self.saving.remove(item)
            self.refuse(at: item, problem)
            done(problem)
        }
    }

    /// nil: there is nothing wrong. Nobody has to read a reason in a window that was closed meanwhile.
    func refuse(at item: SettingsValues.Item, _ why: String?) { refused[item] = isOpen ? why : nil }

    /// The same for what is typed: a mistake is said without asking the helper. It says whether it was saved.
    func change(typed change: SettingsChange, at item: SettingsValues.Item, answer: @escaping (Bool) -> Void) {
        if let problem = problem(with: change) {
            refuse(at: item, problem)
            return answer(false)
        }
        self.change(change, at: item) { answer($0 == nil) }
    }

    /// Saves one key of a service, and nothing else: one that is switched off stays off.
    func save(_ key: String, as secret: Secret, of service: Service, answer: @escaping (Bool) -> Void) {
        // While a pause's silence is open in Grafana, its token has to stay.
        if let problem = problem(with: .service(service, on: true)) {
            refuse(at: .key(secret), problem)
            return answer(false)
        }
        refused[.key(secret)] = nil
        save(service, nil, keys: [secret: key]) { problem in
            self.refuse(at: .key(secret), problem)
            answer(problem == nil)
        }
    }

    /// Saves changes, one after the other, until one can't be. `done` gets why, or nil.
    func save(_ changes: [SettingsChange], done: @escaping (String?) -> Void) {
        work.async {
            var problem: String?
            for change in changes where problem == nil { problem = SettingsModel.send(change) }
            self.finish(problem, done)
            if problem == nil, changes.contains(where: { if case .folders = $0 { return true } else { return false } }) { self.askTheRepository() }
        }
    }

    /// Saves a service: its new keys first, and the rest only when they are in the keychain.
    func save(_ service: Service, _ change: SettingsChange?, keys: [Secret: String], done: @escaping (String?) -> Void) {
        if let problem = change.flatMap(problem(with:)) { return done(problem) }
        work.async {
            var problem: String?
            if !keys.isEmpty {
                let input = SettingsModel.json(Dictionary(uniqueKeysWithValues: keys.map { ($0.key.rawValue, $0.value) }))
                problem = SettingsModel.problem(HelperProgram.run(["secrets", "set"], input: input), saying: "the keys of \(service.rawValue)")
            }
            let keysAreSaved = problem == nil
            if keysAreSaved, let change { problem = SettingsModel.send(change) }
            self.finish(problem) { problem in
                // Its field shows the new one at once, not only when the keychain was read again.
                if keysAreSaved, self.isOpen {
                    for (secret, key) in keys {
                        self.secrets[secret] = "saved"
                        self.secretValues[secret] = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                done(problem)
            }
            if !keys.isEmpty { self.readSecrets() }
        }
    }

    /// The app quits: what is still in a field is saved first, and what is on its way. The helper ends by itself what it began.
    /// SwiftUI has asked before that whether changes to the repository may be lost.
    func quits() {
        if isOpen { NotificationCenter.default.post(name: SettingsWindow.isClosing, object: nil) }
        attempt?.stop()
        let isSaved = DispatchSemaphore(value: 0)
        work.async { isSaved.signal() }
        _ = isSaved.wait(timeout: .now() + 10)
    }

    /// Fills the repository's fields with what is saved, unless something was typed into them.
    private func fillTheRepository() {
        guard isOpen, hasAskedForValues, let settings = values?.settings, repository?.isChanged != true else { return }
        let saved = RepositoryDraft(address: secretValues[.repository], password: secretValues[.password], host: settings.repository.host)
        if saved != repository { repository = saved }
    }

    func revertTheRepository() {
        repository = nil
        fillTheRepository()
    }

    /// Something was typed: what restic said was about something else.
    func forgetTheRepositorysAnswer() {
        repositoryProblem = nil
        repositoryIsEmpty = false
    }

    /// Has restic open the repository with what is in the fields, and saves it if that works.
    func saveTheRepository() {
        guard var draft = repository, draft.isChanged, draft.isComplete, !isTryingTheRepository else { return }
        // A click on "Save" doesn't leave the field, and a login may still be in the address.
        draft.address.split()
        let new = draft.new(anyway: repositoryIsEmpty)
        isTryingTheRepository = true
        repository = draft
        forgetTheRepositorysAnswer()
        let attempt = Attempt()
        self.attempt = attempt
        work.async {
            // It can have been stopped while it waited for another save.
            let answer = attempt.isStopped ? HelperProgram.Answer(end: .exit(Outcome.exitCancelled))
                : HelperProgram.run(["repository", "set"], input: SettingsModel.json(new), onStart: attempt.started)
            var problem: String?
            if answer.end == .exit(0) {
                AppLog.note("settings: the repository is saved")
            } else if answer.end != .exit(Outcome.exitNoBackupsThere), !attempt.isStopped {
                problem = SettingsModel.problem(answer, saying: "the repository")
            }
            self.finish(nil) { _ in
                self.attempt = nil
                self.isTryingTheRepository = false
                if self.isOpen, !attempt.isStopped {
                    self.repositoryProblem = problem
                    self.repositoryIsEmpty = answer.end == .exit(Outcome.exitNoBackupsThere)
                }
                guard answer.end == .exit(0) else { return }
                if self.isOpen {
                    if let address = new.address { self.secretValues[.repository] = address }
                    if let password = new.password { self.secretValues[.password] = password }
                }
                self.revertTheRepository()
            }
            if answer.end == .exit(0) { self.askTheRepository() }
            self.readSecrets()
        }
    }

    /// What was known of the backups is forgotten when they are looked for elsewhere: under other folders, another name, in
    /// another repository. The helper reads the newest ones there, and the menu follows its file.
    private func askTheRepository() {
        asking.async { _ = HelperProgram.run(["snapshots"]) }
    }

    /// Ends restic's try. What is being saved already is saved.
    func stopTryingTheRepository() { attempt?.stop() }

    /// Reads what is saved now, hands it to the window, and only then says that it is done: no field shows its old value in
    /// between. Called on `work`.
    private func finish(_ problem: String?, _ done: @escaping (String?) -> Void) {
        let state = editor.state()
        DispatchQueue.main.async {
            self.take(state)
            self.onSaved()
            done(problem)
        }
    }

    private static func send(_ change: SettingsChange) -> String? {
        problem(HelperProgram.run(["settings", "change"], input: json(change)), saying: "a change")
    }

    /// Why it wasn't done, in words for the owner, with a line in the log. nil: it was done.
    private static func problem(_ answer: HelperProgram.Answer, saying what: String) -> String? {
        guard case .exit(let code) = answer.end else {
            AppLog.note("settings: \(what) couldn't be saved: \(answer.words)")
            return answer.words.prefix(1).uppercased() + answer.words.dropFirst() + "."
        }
        // The lines name settings, jobs, folders and entries. No password, address or key is in them.
        AppLog.note("settings: \(what): " + (answer.lines.isEmpty ? answer.words : answer.lines.joined(separator: ", ")))
        return Changing.problem(exit: code, lines: answer.lines)
    }

    private static func json<T: Encodable>(_ value: T) -> String {
        (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// One try of a repository. "Cancel" can come before the helper runs, and from another thread.
private final class Attempt {
    private let lock = NSLock()
    private var stopHelper: (() -> Void)?
    private var wasStopped = false

    var isStopped: Bool { lock.withLock { wasStopped } }

    /// The helper starts, and can be stopped with this.
    func started(_ stop: @escaping () -> Void) {
        let isTooLate = lock.withLock { () -> Bool in
            stopHelper = stop
            return wasStopped
        }
        if isTooLate { stop() }
    }

    func stop() {
        lock.withLock { () -> (() -> Void)? in
            wasStopped = true
            return stopHelper
        }?()
    }
}

/// How much space the entries of a list take, as far as it is known. It measures while its sheet is open.
final class SizeReader: ObservableObject {
    @Published private(set) var sizes: [String: EntrySize] = [:]

    private let work = DispatchQueue(label: "sizes")
    private var asked: Set<String> = []
    private var stop: (() -> Void)?
    private var isClosed = false

    func size(of entry: String) -> EntrySize? { sizes[entry] }
    func isWaiting(for entry: String) -> Bool { asked.contains(entry) && sizes[entry] == nil }

    /// Measures those that weren't yet, in this order.
    func measure(_ entries: [String]) {
        let new = entries.filter { asked.insert($0).inserted }
        guard !new.isEmpty, !isClosed, let input = (try? JSONEncoder().encode(new)).map({ String(decoding: $0, as: UTF8.self) }) else { return }
        work.async {
            _ = HelperProgram.run(["sizes"], input: input, onStart: { stop in
                DispatchQueue.main.async { if self.isClosed { stop() } else { self.stop = stop } }
            }, onLine: { line in
                guard let size = try? JSONDecoder().decode(EntrySize.self, from: Data(line.utf8)) else { return }
                DispatchQueue.main.async { self.sizes[size.entry] = size }
            })
            DispatchQueue.main.async { self.asked.subtract(new.filter { self.sizes[$0] == nil }) }
        }
    }

    /// The sheet closed.
    func close() {
        isClosed = true
        stop?()
        stop = nil
    }
}
