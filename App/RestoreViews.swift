import ResticBarCore
import SwiftUI

/// The sheet behind "Restore…": what is restored, where to, and what the helper's check says. In this version the place is
/// always a new folder. It closes when the restore starts.
struct RestoreSheet: View {
    @ObservedObject var model: BackupsModel
    @State private var showsLeftAlone = false

    var body: some View {
        if let offer = model.offer {
            VStack(alignment: .leading, spacing: 12) {
                Title(symbol: Symbols.restore, color: .secondary, text: offer.title)
                counts(offer)
                LabeledContent("Restore to:") {
                    // The whole path, however long: it goes on in the next line.
                    Text(Surroundings.locations.shorten(offer.place))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if !offer.leftAlone.isEmpty {
                    DisclosureGroup(offer.leftAlone.count == 1 ? "1 item will be skipped" : "\(offer.leftAlone.count) items will be skipped",
                                    isExpanded: $showsLeftAlone) {
                        List(offer.leftAlone) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Surroundings.locations.shorten(item.path)).fixedSize(horizontal: false, vertical: true)
                                Text(item.why).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .listStyle(.bordered)
                        .frame(minHeight: 80, maxHeight: 200)
                    }
                }
                if let blocked = RestoreOffer.blockedLine(unfinished: model.unfinished != nil, running: model.isRestoring) {
                    Problem(text: blocked).fixedSize(horizontal: false, vertical: true)
                }
                Text(RestoreOffer.lostLine).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding()
            .frame(width: 480)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.closeOffer() } }
                ToolbarItem(placement: .confirmationAction) { Button("Restore") { model.restore() }.disabled(!model.canRestore) }
            }
        }
    }

    @ViewBuilder private func counts(_ offer: RestoreOffer) -> some View {
        switch offer.check {
        case .counting:
            // Without words: it follows the click that opened the sheet.
            ProgressView().controlSize(.small).accessibilityLabel("Counting the files")
        case .counted:
            Text(offer.summary(calendar: .current, locale: .autoupdatingCurrent) ?? "")
        case .refused(let why):
            Problem(text: "This can't be restored: \(why)").fixedSize(horizontal: false, vertical: true)
        case .failed(let problem):
            VStack(alignment: .leading, spacing: 4) {
                Problem(text: problem.title).fixedSize(horizontal: false, vertical: true)
                if !problem.words.isEmpty {
                    Text(problem.words).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
    }
}

/// The one restore's own page, in the place of a backup's folders: what is known of it as labelled values, the bar while it
/// runs, and below a line the table of what happened to each file, or of what was selected (`RestoreTable`). The sidebar's
/// panel shows it, and what can be done with the restore is in the toolbar. No sentence describes a state: the values do.
struct RestorePage: View {
    @ObservedObject var model: BackupsModel

    var body: some View {
        let screen = model.screen(now: Date())
        VStack(alignment: .leading, spacing: 0) {
            // A value wraps: see `AsHighAsThereIsRoom`.
            AsHighAsThereIsRoom {
                // By the second while it runs: the state says since when it waits. Afterwards nothing ticks.
                TimelineView(.periodic(from: .now, by: screen.showsBar ? 1 : 86_400)) { context in
                    let screen = model.screen(now: context.date)
                    VStack(alignment: .leading, spacing: 8) {
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                            ForEach(screen.facts) { fact in
                                GridRow {
                                    Text(fact.label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                                    Text(fact.value).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                }
                            }
                        }
                        if screen.showsBar {
                            if let share = screen.share {
                                ProgressView(value: share)
                            } else {
                                ProgressView().progressViewStyle(.linear)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                }
            }
            // A line only above something.
            if screen.body != .nothing { Divider() }
            switch screen.body {
            // One table in every state, with the same columns: only its rows differ.
            case .report(let report):
                RestoreTable(report: report, onCancel: { model.escape() })
            case .selected(let items):
                // Of a restore from before this start of the app, until its folder was looked at: what was selected.
                RestoreTable(selected: items, onCancel: { model.escape() })
            case .nothing:
                Color.clear
            }
        }
    }
}
