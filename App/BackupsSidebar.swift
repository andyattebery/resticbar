import AppKit
import ResticBarCore
import SwiftUI

/// Every backup, in a section for each set. A day with several backups is one row that opens to its hours, and stands for
/// its newest. Which sections and days are open is the model's, so it lasts.
struct BackupsSidebar: View {
    @ObservedObject var model: BackupsModel

    var body: some View {
        // The panel is a view of its own below the list, not an inset over it: the list ends where the panel begins, so
        // no row scrolls beneath the panel and shows through it.
        VStack(spacing: 0) {
            backups
            // Where Mail has its activity: the one restore there can be, while it runs and after it until it is sent away.
            if model.screen(now: Date()).title != nil { RestorePanel(model: model) }
        }
    }

    private var backups: some View {
        List(selection: Binding(get: { model.flow.pickedRow }, set: { model.pick(row: $0) })) {
            ForEach(model.flow.sidebar.sections) { section in
                Section(section.title, isExpanded: isOpen(section: section.id)) {
                    ForEach(section.days) { day in
                        if day.hours.isEmpty {
                            Label(day.label, systemImage: page(day)).tag(day.id)
                        } else {
                            DisclosureGroup(isExpanded: isOpen(day: day.id)) {
                                ForEach(day.hours) { hour in
                                    Label { Text(hour.label) } icon: { Image(nsImage: ClockPicture.of(hour.backup.time)).accessibilityHidden(true) }.tag(hour.id)
                                }
                            } label: {
                                Label(day.label, systemImage: page(day)).tag(day.id)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    /// A calendar's page with the day's own date on it.
    private func page(_ day: BackupSidebar.Day) -> String {
        Symbols.calendar(day: Calendar.current.component(.day, from: day.newest.time))
    }

    private func isOpen(section: String) -> Binding<Bool> {
        Binding(get: { !model.flow.closedSections.contains(section) }, set: { model.setOpen(section: section, $0) })
    }

    private func isOpen(day: String) -> Binding<Bool> {
        Binding(get: { model.flow.openDays.contains(day) }, set: { model.setOpen(day: day, $0) })
    }
}

/// The restore at the bottom of the sidebar: what it is, how far it is, and one short line. A click shows its page, as a
/// click on a backup shows that backup.
struct RestorePanel: View {
    @ObservedObject var model: BackupsModel

    var body: some View {
        let screen = model.screen(now: Date())
        if let title = screen.title {
            VStack(spacing: 0) {
                Divider()
                HStack(alignment: .top, spacing: 6) {
                    // By the second while it runs: the line says since when it waits. Afterwards nothing ticks.
                    TimelineView(.periodic(from: .now, by: screen.showsBar ? 1 : 86_400)) { context in
                        let screen = model.screen(now: context.date)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.subheadline.weight(.semibold))
                            if screen.showsBar {
                                if let share = screen.share {
                                    ProgressView(value: share)
                                } else {
                                    ProgressView().progressViewStyle(.linear)
                                }
                            }
                            Text(screen.line)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // The panel is one button for VoiceOver and the pointer; the one that cancels is another, beside it.
                        .contentShape(Rectangle())
                        .onTapGesture { model.showReport() }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Shows the restore")
                    }
                    if screen.toolbar.contains(.cancel) {
                        Button { model.cancelRestore() } label: { Label("Cancel Restore", systemImage: Symbols.stop) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Cancel Restore")
                    } else if screen.asksForAChoice {
                        // It waits for a choice: a warning sign says so.
                        Image(systemName: Symbols.warning).foregroundStyle(.orange).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(model.showsReport ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8))
                .padding(6)
            }
        }
    }
}

/// What the picked backup stored, as labelled values above the table. The identifier can be selected and copied.
struct BackupFacts: View {
    let facts: [BackupSidebar.Fact]

    var body: some View {
        // A band of its own between the toolbar and the list: each value under its small label, in columns with a line
        // between them.
        HStack(spacing: 0) {
            ForEach(facts) { fact in
                if fact.id != facts.first?.id { Divider().frame(height: 26).padding(.horizontal, 16) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(fact.label).font(.caption).foregroundStyle(.secondary)
                    if fact.label == BackupSidebar.idLabel {
                        Text(fact.value).monospaced().textSelection(.enabled)
                    } else {
                        Text(fact.value).monospacedDigit()
                    }
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }
}

/// A small clock face whose hands show a backup's own time, drawn as the system's clock symbol is: one line weight, round
/// ends, and one colour that the sidebar chooses. macOS has no clock symbol for each hour. Before noon the face is an
/// outline with dark hands; from noon on it is filled, with the hands left open, as the system's filled clock is.
enum ClockPicture {
    private static var made: [Int: NSImage] = [:]

    static func of(_ time: Date) -> NSImage {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0
        if let known = made[hour * 60 + minute] { return known }
        let hands = ClockHands(hour: hour, minute: minute)
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let line: CGFloat = 1.3
            let centre = NSPoint(x: rect.midX, y: rect.midY), radius = rect.width / 2 - 1.2
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let face = NSBezierPath(ovalIn: NSRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
            face.lineWidth = line
            face.stroke()
            if hands.isFilled {
                face.fill()
                // The hands are cut out of the filled face.
                NSGraphicsContext.current?.compositingOperation = .destinationOut
            }
            // Twelve o'clock is up, and a turn goes clockwise.
            for (turn, length) in [(hands.hour, radius * 0.5), (hands.minute, radius * 0.72)] {
                let angle = CGFloat.pi / 2 - CGFloat(turn) * 2 * .pi
                let hand = NSBezierPath()
                hand.move(to: centre)
                hand.line(to: NSPoint(x: centre.x + cos(angle) * length, y: centre.y + sin(angle) * length))
                hand.lineWidth = line
                hand.lineCapStyle = .round
                hand.stroke()
            }
            return true
        }
        image.isTemplate = true
        made[hour * 60 + minute] = image
        return image
    }
}
