import Foundation
import ResticBarCore

/// resticbar-helper, in this app's own bundle: it does what only it can, since macOS lets no other program read the keys,
/// and it is the only one that saves settings.
enum HelperProgram {
    struct Answer {
        var end: ChildProcess.End
        /// What it printed, line by line.
        var lines: [String] = []
        /// What it wrote beside its output, and why it didn't start.
        var said: [String] = []

        var output: Data { Data(lines.map { $0 + "\n" }.joined().utf8) }

        /// Why it didn't do its work, for the log.
        var words: String {
            switch end {
            case .exit(let code): return said.last { !$0.isEmpty } ?? "resticbar-helper ended with exit code \(code)"
            case .signal(let signal): return "resticbar-helper was ended by signal \(signal)"
            case .notStarted(let why): return "resticbar-helper could not be started: \(why)"
            }
        }
    }

    /// Runs one of its commands to the end. It blocks its caller, so it isn't for the main thread.
    /// `input` is what it reads. `onStart` is handed something that ends the command early, and `onLine` each line as it comes.
    /// Without `keepsLines` the answer has none of them: a restore prints a line for every file.
    static func run(_ arguments: [String], input: String? = nil, keepsLines: Bool = true, onStart: (@escaping () -> Void) -> Void = { _ in },
                    onLine: @escaping (String) -> Void = { _ in }) -> Answer {
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "resticbar-helper") else {
            return Answer(end: .notStarted("it isn't in the app's bundle"))
        }
        var answer = Answer(end: .exit(0))
        let child = ChildProcess(executable: helper.path, arguments: arguments)
        onStart { child.interrupt() }
        answer.end = child.run(input: input, onStdout: { if keepsLines { answer.lines.append($0) }; onLine($0) }, onStderr: { answer.said.append($0) })
        return answer
    }
}
