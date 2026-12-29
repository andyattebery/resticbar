import Foundation
import ResticBarCore

/// resticbar-helper, in this app's own bundle: it does what only it can, since macOS lets no other program read the keys.
enum HelperProgram {
    struct Answer {
        var end: ChildProcess.End
        var output = Data()
        /// What it wrote beside its output, and why it didn't start.
        var said: [String] = []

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
    static func run(_ command: String) -> Answer {
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "resticbar-helper") else {
            return Answer(end: .notStarted("it isn't in the app's bundle"))
        }
        var answer = Answer(end: .exit(0))
        answer.end = ChildProcess(executable: helper.path, arguments: [command])
            .run(onStdout: { answer.output.append(Data(($0 + "\n").utf8)) }, onStderr: { answer.said.append($0) })
        return answer
    }
}
