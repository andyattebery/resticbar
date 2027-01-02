import ResticBarCore
import SwiftUI

/// "Pause For", "Other…": a pause of any whole number of days.
struct PauseWindow: View {
    @ObservedObject var model: StatusModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = PauseWindow.firstLength

    private static let firstLength = "14"

    private var days: Int? { Pause.days(from: text) }
    /// A pause can have begun meanwhile, or the settings can be wrong by now.
    private var offered: Bool {
        if case .offer = model.menu.pauseRow { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Pause backups for")
                TextField("Days", text: $text)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 56)
                Stepper("Days", onIncrement: { step(1) }, onDecrement: { step(-1) }).labelsHidden()
                Text(days == 1 ? "day" : "days")
            }
            TimelineView(.everyMinute) { context in
                Text(words(now: context.date)).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Pause") {
                    if let days { model.startPause(days: days) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(days == nil || !offered)
            }
            .padding(.top)
        }
        .padding()
        .frame(width: 380)
        // It waits for an answer: there is nothing to put aside in the Dock.
        .windowMinimizeBehavior(.disabled)
        .onAppear { text = PauseWindow.firstLength }
    }

    private func words(now: Date) -> String {
        guard let days else { return "A pause is a whole number of days, from 1 to \(Pause.maxDays)." }
        let ends = now.addingTimeInterval(Double(days) * 24 * 60 * 60)
        return "Backups start again \(TimeText.until(ends, now: now, calendar: .current, locale: .autoupdatingCurrent))."
    }

    private func step(_ by: Int) {
        text = String(min(Pause.maxDays, max(1, (days ?? 0) + by)))
    }
}
