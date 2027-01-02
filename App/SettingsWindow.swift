import ResticBarCore
import SwiftUI

/// The panes of the settings window, by the names they are remembered under.
enum SettingsPane: String {
    case general
    case backups
    /// It was called "Services" before 0.7.0, and the name that is remembered stays.
    case notifications = "services"

    static let key = "settingsWindowPane"
}

/// The settings window. Each pane is as high as what it shows. SwiftUI makes the window's title the name of the pane.
struct SettingsWindow: View {
    /// It closes, or the app quits: what is still in a field counts now.
    static let isClosing = Notification.Name("settingsWindowIsClosing")

    @ObservedObject var status: StatusModel
    @ObservedObject var model: SettingsModel
    @AppStorage(SettingsPane.key) private var pane = SettingsPane.general

    var body: some View {
        Group {
            switch model.state {
            case nil:
                ProgressView().controlSize(.small).padding(40)
            case .wrong(let problems):
                WrongSettings(problems: problems).navigationTitle("Settings")
            case .right(let values):
                TabView(selection: $pane) {
                    Tab("General", systemImage: Symbols.general, value: SettingsPane.general) {
                        GeneralPane(status: status, model: model, values: values)
                    }
                    Tab("Backups", systemImage: Symbols.backups, value: SettingsPane.backups) {
                        BackupsPane(status: status, model: model, values: values)
                    }
                    Tab("Notifications", systemImage: Symbols.notifications, value: SettingsPane.notifications) {
                        NotificationsPane(model: model, values: values)
                    }
                }
            }
        }
        .frame(width: 680)
        // Whatever else is changed here is saved at once. The repository's fields count together, with their own button.
        .dismissalConfirmationDialog("Discard the changes to the repository?", shouldPresent: model.repository?.isChanged == true) {
            Button("Discard Changes", role: .destructive) {}
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("They haven’t been saved.")
        }
        .windowMinimizeBehavior(.disabled)
        .windowResizeBehavior(.disabled)
        .background(WindowWatch(onKey: model.opened, onClose: model.closed))
    }
}

/// With wrong settings there is nothing to change here: what is wrong, in the words of the window "Details".
private struct WrongSettings: View {
    let problems: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label { Text(MenuState.settingsText) } icon: { Image(systemName: Symbols.warning).foregroundStyle(.orange) }
                .font(.headline)
            Text("Backups are stopped until these errors are fixed. Run the installer again.")
            ForEach(problems, id: \.self) { Text($0).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .padding()
    }
}

/// Says when the window it is in comes to the front, and when it closes. It opens in the middle of the screen, and stays on it
/// as a whole when a pane makes it higher.
private struct WindowWatch: NSViewRepresentable {
    let onKey: () -> Void
    let onClose: () -> Void

    func makeNSView(context: Context) -> Watcher { Watcher(onKey: onKey, onClose: onClose) }
    func updateNSView(_ view: Watcher, context: Context) {}

    final class Watcher: NSView {
        private let onKey: () -> Void
        private let onClose: () -> Void
        private var observers: [NSObjectProtocol] = []
        /// Until when it is still opening: its content comes in a moment, and makes it as big as it is.
        private var opening: Date?

        init(onKey: @escaping () -> Void, onClose: @escaping () -> Void) {
            self.onKey = onKey
            self.onClose = onClose
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            func on(_ name: Notification.Name, _ body: @escaping () -> Void) {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { _ in body() })
            }
            on(NSWindow.didBecomeKeyNotification) { [weak self] in
                self?.open()
                self?.onKey()
            }
            observers.append(NotificationCenter.default.addObserver(forName: AppWindow.settingsAsked, object: nil, queue: nil) { [weak self] _ in self?.opened() })
            on(NSWindow.didResizeNotification) { [weak self] in self?.place() }
            on(NSWindow.willCloseNotification) { [weak self] in
                self?.opening = nil
                self?.isOpen = false
                NotificationCenter.default.post(name: SettingsWindow.isClosing, object: nil)
                self?.onClose()
            }
            open()
            // It may be the key window already.
            DispatchQueue.main.async { [weak self] in self?.opened() }
        }

        /// This is heard a moment after the window opened: it can be closed again.
        private func opened() {
            guard window?.isVisible == true else { return }
            open()
            onKey()
        }

        private var isOpen = false

        private func open() {
            guard !isOpen else { return }
            isOpen = true
            opening = Date().addingTimeInterval(1)
            place()
        }

        private func place() {
            guard let window, let screen = (opening == nil ? window.screen : NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
            let room = screen.visibleFrame
            var frame = window.frame
            if let opening, opening > Date() {
                frame.origin = NSPoint(x: (room.midX - frame.width / 2).rounded(), y: (room.midY - frame.height / 2).rounded())
            } else {
                opening = nil
                frame.origin.y = max(room.minY, min(frame.minY, room.maxY - frame.height))
                frame.origin.x = max(room.minX, min(frame.minX, room.maxX - frame.width))
            }
            if frame.origin != window.frame.origin { window.setFrameOrigin(frame.origin) }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

// MARK: - what the panes are made of

/// A folder as a person reads it: "~" alone says little.
func folderName(_ path: String) -> String {
    path == Surroundings.locations.home.path ? "Home folder" : Surroundings.locations.shorten(path)
}

/// As high as what is in it, but no higher than the screen has room for: then it scrolls.
private struct AsHighAsItFits: Layout {
    /// The menu bar, the Dock and the window's own toolbar are above and below.
    private var room: CGFloat { (NSScreen.main?.visibleFrame.height ?? 900) - 92 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        // Whole points: half a one too little shows a scroll bar.
        return CGSize(width: size.width, height: min(size.height.rounded(.up), room))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension View {
    /// A pane: the Mac's grouped form.
    func paneForm() -> some View {
        AsHighAsItFits { formStyle(.grouped).scrollBounceBehavior(.basedOnSize) }
            // A little below the toolbar: where something that scrolls touches it, macOS draws a line, and only as wide as that.
            .padding(.top, 1)
    }
}

/// A row of a pane: its name and its value on one line, and what else there is to say below, as wide as the row.
struct SettingRow<Value: View, Below: View>: View {
    let title: String
    @ViewBuilder let value: Value
    @ViewBuilder let below: Below

    init(_ title: String, @ViewBuilder value: () -> Value, @ViewBuilder below: () -> Below) {
        self.title = title
        self.value = value()
        self.below = below()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title) { value }
            Group { below }.font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The line below a row: why its last change wasn't saved.
struct Refused: View {
    let why: String?

    init(_ why: String?) { self.why = why }

    var body: some View {
        if let why { Problem(text: why) }
    }
}

extension SettingRow where Below == EmptyView {
    init(_ title: String, @ViewBuilder value: () -> Value) { self.init(title, value: value, below: { EmptyView() }) }
}

/// A mistake, with its sign: a color alone doesn't say it to everybody.
struct Problem: View {
    let text: String

    var body: some View {
        Text("\(Image(systemName: Symbols.warning)) \(text)").foregroundStyle(.red)
    }
}

/// A switch that counts at once. It shows the new state while that is saved.
struct SavedToggle<Below: View>: View {
    let title: String
    let isOn: Bool
    let save: (Bool, @escaping () -> Void) -> Void
    @ViewBuilder let below: Below
    @State private var wanted: Bool?

    var body: some View {
        SettingRow(title) {
            Toggle(title, isOn: Binding(get: { wanted ?? isOn }, set: { on in
                guard on != isOn, wanted == nil else { return }
                wanted = on
                save(on) { wanted = nil }
            }))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        } below: {
            below
        }
    }
}

/// A text field that counts when it is left: with Return, with Tab, with a click elsewhere, or when the window closes.
/// What couldn't be saved stays in it, beside the reason.
struct SavedField: View {
    let title: String
    let value: String
    var prompt = ""
    /// What a password or a key is called, for its eye: "the key". nil: it is none.
    var secret: String?
    /// For a text that may not fit: the whole of it is in the tooltip.
    var isLong = false
    /// Whether what was typed is put back when it can't be saved.
    var putsBack = false
    /// It says whether that worked.
    let save: (String, @escaping (Bool) -> Void) -> Void
    /// There is nothing wrong any more: what is saved is in the field again.
    var onSame: () -> Void = {}
    @State private var draft: String?
    /// What is being saved. It isn't sent a second time.
    @State private var sent: String?
    /// A click on the eye puts another field in the place of this one. That isn't leaving it.
    @State private var isSwapping = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Input(title: title, text: Binding(get: { draft ?? value }, set: { draft = $0 }), prompt: prompt, secret: secret, isLong: isLong, isSwapping: $isSwapping)
            .focused($isFocused)
            .onSubmit(commit)
            .onAppear { if draft == nil { onSame() } }
            .onChange(of: isFocused) { _, focused in
                if focused {
                    if draft == nil { onSame() }
                } else if !isSwapping {
                    commit()
                }
            }
            .onChange(of: isSwapping) { _, swapping in if !swapping, !isFocused { commit() } }
            .onDisappear(perform: commit)
            .onReceive(NotificationCenter.default.publisher(for: SettingsWindow.isClosing)) { _ in commit() }
    }

    private func commit() {
        guard let text = draft, text != sent else { return }
        guard sent != nil || text != value else {
            draft = nil
            return onSame()
        }
        sent = text
        save(text) { isSaved in
            if sent == text { sent = nil }
            if isSaved || putsBack, draft == text { draft = nil }
        }
    }
}

/// A pop-up that counts at once. It shows the new choice while that is saved.
struct SavedPicker: View {
    let title: String
    let value: Int
    let choices: [Int]
    let words: (Int) -> String
    let save: (Int, @escaping () -> Void) -> Void
    @State private var wanted: Int?

    var body: some View {
        Picker(title, selection: Binding(get: { wanted ?? value }, set: { new in
            guard new != value, wanted == nil else { return }
            wanted = new
            save(new) { wanted = nil }
        })) {
            // A saved value that isn't a usual one is among them too.
            ForEach(choices.contains(value) ? choices : (choices + [value]).sorted(), id: \.self) { Text(words($0)).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
    }
}

/// A list of values that are saved when a row is left, and when one is removed.
struct SavedList<Field: View>: View {
    let title: String
    /// "a duration", for VoiceOver and the buttons.
    let one: String
    let saved: [String]
    /// What a new row starts with, beside these.
    var new: ([String]) -> String = { _ in "" }
    /// The values as they are to be saved, or nil when one can't be: the reason stands beside the list then.
    let checked: ([String]) -> [String]?
    let save: ([String], @escaping () -> Void) -> Void
    /// There is nothing wrong any more: what is saved is in the list again.
    let onSame: () -> Void
    @ViewBuilder let field: (Binding<ListRow>) -> Field
    @State private var draft = ListDraft()
    @State private var isEditing = false

    var body: some View {
        ValueList(title: title, one: one, rows: $draft.rows, isEditing: $isEditing, new: { new(draft.texts) }, onChange: commit, field: field)
            .onChange(of: saved, initial: true) { draft.take(saved, isEditing: isEditing) }
            .onDisappear(perform: commit)
            .onReceive(NotificationCenter.default.publisher(for: SettingsWindow.isClosing)) { _ in commit() }
    }

    private func commit() {
        let texts = draft.texts
        guard let wanted = draft.toSave(over: saved, check: checked) else {
            if draft.texts == saved { onSame() }
            return
        }
        save(wanted) { draft.answered(texts) }
    }
}

/// "Change…" at the end of a row. VoiceOver hears what it changes.
struct ChangeButton: View {
    var title = "Change…"
    let what: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action).accessibilityLabel(what)
    }
}

/// A sheet: its title, what can be changed, why it can't be saved, and Cancel and Save.
struct SettingsSheetFrame<Content: View>: View {
    let title: String
    var width: CGFloat = 460
    var problem: String?
    var isSaving = false
    var canSave: Bool
    var saveTitle = "Save"
    let cancel: () -> Void
    let save: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.headline).padding([.top, .horizontal], 20)
            content.disabled(isSaving)
            VStack(alignment: .leading, spacing: 12) {
                if let problem {
                    Problem(text: problem).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                HStack {
                    Spacer()
                    if isSaving { ProgressView().controlSize(.small).accessibilityLabel("Saving") }
                    Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction).disabled(isSaving)
                    Button(saveTitle, action: save).keyboardShortcut(.defaultAction).disabled(!canSave || isSaving)
                }
            }
            .padding([.bottom, .horizontal], 20)
        }
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// A list ends with its last row, and an empty one has room for one. By their number and not measured: a sheet takes its size when
    /// it opens. In a pane, which scrolls itself, a list grows with its rows.
    func asHighAsItsRows(_ rows: Int) -> some View { frame(height: CGFloat(max(1, rows)) * ListRow.height) }

    /// In a sheet it scrolls when it has too many, and has a border. `headings`: it is a table with a row of them.
    func asHighAsItsRowsInASheet(_ rows: Int, withAProblem: Int = 0, headings: Bool = false) -> some View {
        let all = CGFloat(max(1, rows)) * ListRow.height + CGFloat(withAProblem) * ListRow.problemHeight
        return frame(height: min(all, CGFloat(ListRow.mostInASheet) * ListRow.height) + (headings ? ListRow.headingHeight : 0) + 2)
    }
}

/// The + and − below a list.
struct ListButtons<Add: View>: View {
    var canRemove: Bool
    let removeWhat: String
    let remove: () -> Void
    @ViewBuilder let add: Add

    var body: some View {
        HStack(spacing: 4) {
            add
            Button(action: remove) { Image(systemName: "minus").frame(width: 14, height: 14) }
                .disabled(!canRemove)
                .accessibilityLabel(removeWhat)
                .help(removeWhat)
            Spacer()
        }
        .buttonStyle(.bordered)
    }
}

/// The picture of a + button, as big as the −.
struct PlusLabel: View {
    var body: some View { Image(systemName: "plus").frame(width: 14, height: 14) }
}

// MARK: - passwords and keys

/// A field, with an eye beside it when a password or a key is in it.
struct Input: View {
    static let width: CGFloat = 320
    let title: String
    @Binding var text: String
    var prompt = ""
    /// "the password". nil: it is none.
    var secret: String?
    /// For a text that may not fit: the whole of it is in the tooltip.
    var isLong = false
    /// Whether the eye is just putting the other field in the place of the one that is typed into.
    var isSwapping: Binding<Bool> = .constant(false)
    @State private var isShown = false
    @FocusState private var isTypedInto: Bool

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if secret != nil, !isShown {
                    SecureField(title, text: $text, prompt: Text(prompt))
                } else {
                    TextField(title, text: $text, prompt: Text(prompt))
                }
            }
            .labelsHidden()
            // The row's name and its value look the same in macOS's form. The border says which one is typed into.
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.leading)
            .lineLimit(1)
            .truncationMode(.middle)
            .focused($isTypedInto)
            if let secret {
                let what = (isShown ? "Hide " : "Show ") + secret
                // As much to click on as the smallest control of the Mac has.
                Button(action: swap) { Image(systemName: isShown ? Symbols.hide : Symbols.show).frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(what)
                    .help(what)
                    .disabled(text.isEmpty)
            }
        }
        // All of them begin and end at the same place, those with an eye too.
        .frame(width: Input.width)
        .help(isLong ? text : "")
        .onReceive(NotificationCenter.default.publisher(for: SettingsWindow.isClosing)) { _ in isShown = false }
    }

    /// The new field gets the keyboard if the old one had it.
    private func swap() {
        let goesOn = isTypedInto
        isSwapping.wrappedValue = goesOn
        isShown.toggle()
        guard goesOn else { return }
        DispatchQueue.main.async { isTypedInto = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { isSwapping.wrappedValue = false }
    }
}

// MARK: - a few values

extension ListRow {
    static let height: CGFloat = 24
    /// What the reason below a refused entry adds.
    static let problemHeight: CGFloat = 18
    /// A table's row of headings.
    static let headingHeight: CGFloat = 28
    /// How many a sheet shows before its list scrolls.
    static let mostInASheet = 10
}

/// A list whose rows are typed into, with + and − below it.
struct ValueList<Field: View>: View {
    let title: String
    /// "a duration", for VoiceOver and the buttons.
    let one: String
    @Binding var rows: [ListRow]
    var isEditing: Binding<Bool> = .constant(false)
    /// What a new row starts with.
    var new: () -> String = { "" }
    /// A row was left, or rows were removed.
    var onChange: () -> Void = {}
    /// What a row looks like, with its text field.
    @ViewBuilder let field: (Binding<ListRow>) -> Field
    @State private var selection: Set<UUID> = []
    @FocusState private var edited: UUID?
    /// A new row whose field isn't there yet.
    @State private var added: UUID?

    /// One stays: without any there is nothing to choose from.
    private var canRemove: Bool { !selection.isEmpty && selection.count < rows.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            List(selection: $selection) {
                ForEach(rows) { row in
                    field(binding(row)).focused($edited, equals: row.id).onAppear { if added == row.id { edit(row.id) } }
                }
            }
            .listStyle(.bordered)
            .asHighAsItsRows(rows.count)
            .accessibilityLabel(title)
            .onDeleteCommand { if canRemove { remove() } }
            .onChange(of: edited) { old, new in
                isEditing.wrappedValue = new != nil
                guard let old, old != new else { return }
                // A row that was left empty is none.
                rows.removeAll { $0.id == old && $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
                onChange()
            }
            ListButtons(canRemove: canRemove, removeWhat: "Remove \(one)", remove: remove) {
                Button(action: add) { PlusLabel() }.accessibilityLabel("Add \(one)").help("Add \(one)")
            }
        }
    }

    /// By its identity: SwiftUI's own `ForEach($rows)` goes by the place in the list, and a field that is just going away still
    /// reads its row, which ends the app once that place is gone.
    private func binding(_ row: ListRow) -> Binding<ListRow> {
        Binding(get: { rows.first { $0.id == row.id } ?? row }, set: { new in if let index = rows.firstIndex(where: { $0.id == row.id }) { rows[index] = new } })
    }

    private func add() {
        let row = ListRow(text: new())
        added = row.id
        rows.append(row)
        selection = [row.id]
    }

    private func edit(_ row: UUID) {
        added = nil
        DispatchQueue.main.async { edited = row }
    }

    private func remove() {
        rows.removeAll { selection.contains($0.id) }
        selection = []
        onChange()
    }
}
