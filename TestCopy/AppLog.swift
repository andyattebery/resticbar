/// In the place of the app's file of this name: a file of the run, not macOS's log.
enum AppLog {
    static func note(_ text: String) { Run.note("log: " + text) }
}
