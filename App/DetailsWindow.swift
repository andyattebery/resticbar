import ResticBarCore
import SwiftUI

/// The whole of one problem: what the menu's "Show…" opens.
struct DetailsWindow: View {
    @ObservedObject var model: StatusModel

    var body: some View {
        Group {
            if let detail = model.detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(detail.title).font(.headline)
                        if let since = detail.since {
                            Text("Since \(TimeText.time(since, now: Date(), calendar: .current, locale: .autoupdatingCurrent))").foregroundStyle(.secondary)
                        }
                        if let lastTried = detail.lastTried {
                            Text("Last tried \(TimeText.time(lastTried, now: Date(), calendar: .current, locale: .autoupdatingCurrent))").foregroundStyle(.secondary)
                        }
                        Text(detail.text)
                        ForEach(Array(detail.unreadable.enumerated()), id: \.offset) { _, item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.item).font(.system(.body, design: .monospaced))
                                Text(ProblemText.reason(for: item)).foregroundStyle(.secondary)
                            }
                        }
                        if detail.more > 0 {
                            Text("and \(detail.more) more").foregroundStyle(.secondary)
                        }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            } else {
                Text("Nothing to show.").foregroundStyle(.secondary).padding()
            }
        }
        .frame(minWidth: 520, minHeight: 220)
    }
}
