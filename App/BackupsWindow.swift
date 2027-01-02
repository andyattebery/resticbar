import AppKit
import QuickLook
import ResticBarCore
import SwiftUI

/// The window "Backups": every backup in a sidebar, and the folders of the one that is picked. The model asks the helper;
/// this window only shows what it has.
struct BackupsWindow: View {
    static let title = "Backups"
    /// The name under which AppKit keeps the window's frame.
    static let frameName = "backups"
    @ObservedObject var model: BackupsModel
    /// Whether the sidebar shows: with it hidden, the restore's panel is hidden too.
    @State private var columns = NavigationSplitViewVisibility.automatic
    @FocusState private var fieldHasTheKeyboard: Bool

    var body: some View {
        let screen = model.screen(now: Date())
        NavigationSplitView(columnVisibility: $columns) {
            BackupsSidebar(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            BackupsDetail(model: model, isTyping: fieldHasTheKeyboard)
                .toolbar {
                    if model.flow.showsNavigation {
                    ToolbarItem(placement: .navigation) {
                        // One control of two halves with a line between them, as Finder's Back and Forward are.
                        ControlGroup {
                            Button { model.goBack() } label: { Label("Back", systemImage: Symbols.back) }
                                .disabled(!model.flow.canGoBack)
                                .help("Show the folder that was shown before")
                            Button { model.goForward() } label: { Label("Forward", systemImage: Symbols.forward) }
                                .disabled(!model.flow.canGoForward)
                                .help("Show the folder that was shown next")
                        }
                        // The style that is made for Back and Forward: without it the group isn't taken for navigation.
                        .controlGroupStyle(.navigation)
                    }
                    }
                    // The restore's page has its own: what can be done with that restore.
                    if model.showsReport {
                        ToolbarItemGroup(placement: .primaryAction) {
                            ForEach(screen.toolbar, id: \.self) { action in
                                Button { model.act(action) } label: { Label(action.title, systemImage: action.symbol) }.help(action.title)
                            }
                        }
                    } else {
                    // With the sidebar hidden its panel is hidden too: the restore then has a button here.
                    if columns == .detailOnly, let title = screen.title {
                        ToolbarItem(placement: .primaryAction) {
                            Button(title) { model.showReport() }.help("Show the restore")
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { model.look() } label: { Label(model.lookTitle, systemImage: Symbols.show) }
                            .disabled(model.flow.lookTarget == nil && model.shownInQuickLook == nil)
                            .help(model.lookTitle)
                    }
                    // Between a picture and a name: without it the two are one group.
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) {
                        Button { model.offerRestore() } label: { Label("Restore…", systemImage: Symbols.restore) }
                            // An ordinary toolbar button with its name: no Mac app has a tinted one there.
                            .labelStyle(.titleAndIcon)
                            .disabled(!model.flow.canStartRestore(blocked: screen.blocksRestore != nil))
                            .help(model.flow.restoreTip(blocked: screen.blocksRestore))
                    }
                    }
                }
        }
        // At the toolbar's end. Nothing is searched while somebody types: one search takes seconds, or minutes.
        .searchable(text: Binding(get: { model.flow.searchText }, set: { model.typed($0) }), placement: .toolbar, prompt: "Search")
        .searchFocused($fieldHasTheKeyboard)
        .onSubmit(of: .search) { model.searchNow() }
        .onChange(of: model.finds) { fieldHasTheKeyboard = true }
        .onChange(of: model.flow.searchesOfAll) { if columns == .detailOnly { columns = .all } }
        // After Esc in the field, or a click on its cross, nothing has the keyboard.
        .onChange(of: fieldHasTheKeyboard) { if !fieldHasTheKeyboard { model.giveTheListTheKeyboard() } }
        // macOS's own window. SwiftUI makes the value nil when it is closed. It also writes back what the window shows once that has
        // come up, which can be after it was closed again: only the model says which file it is for.
        .quickLookPreview(Binding(get: { model.quickLookURL }, set: { if $0 == nil { model.quickLookURL = nil } }))
        // As in a Finder window: the folder that is shown, with the backup it is from beneath it.
        .navigationTitle(model.title)
        .navigationSubtitle(model.subtitle)
        // With the toolbar's 52 points the window is never smaller than 880 by 420: narrower, and "Restore…" goes behind the
        // toolbar's arrows while something stands in the search field. Nothing else sets a smallest size: one that is the same as
        // this makes it 20 points higher.
        .frame(minWidth: 880, minHeight: 368)
        .background(WindowFrame(name: BackupsWindow.frameName, onKey: { model.setFront($0) }))
        .sheet(isPresented: Binding(get: { model.offer != nil }, set: { if !$0 { model.closeOffer() } })) {
            RestoreSheet(model: model)
        }
        .alert(model.activity?.cancelQuestion.title ?? "", isPresented: $model.asksToCancel, presenting: model.activity?.cancelQuestion) { question in
            Button(question.keep, role: .cancel) {}
            Button(question.stop) { model.stopTheRestore() }
        } message: { question in
            Text(question.text)
        }
        .alert(model.dismissQuestion?.title ?? "", isPresented: Binding(get: { model.dismissQuestion != nil }, set: { if !$0 { model.dismissQuestion = nil } }),
               presenting: model.dismissQuestion) { question in
            Button(question.keep, role: .cancel) {}
            Button(question.stop) { model.dismissTheRestore() }
        } message: { question in
            Text(question.text)
        }
        // A restore that can't start, or that ended with an error, says what and why.
        .alert(model.restoreAlert?.title ?? "", isPresented: Binding(get: { model.restoreAlert != nil }, set: { if !$0 { model.restoreAlert = nil } }),
               presenting: model.restoreAlert) { _ in
            Button("OK") { model.restoreAlert = nil }
        } message: { problem in
            Text(problem.words)
        }
        .onExitCommand { model.escape() }
        .onAppear { model.windowOpened() }
        .onDisappear { model.windowClosed() }
    }
}

/// The right side: the backup's facts, the lines that apply, and the table with the path below it, or a restore's page.
private struct BackupsDetail: View {
    @ObservedObject var model: BackupsModel
    /// The search field has the keyboard.
    let isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // With the title and the backup's name: what that backup stored.
            if model.showsFacts {
                BackupFacts(facts: model.facts)
                Divider()
            }
            // The lines never make the window higher than it is: where there is no room for all of them, they scroll.
            AsHighAsThereIsRoom { Notices(model: model) }
            if model.showsReport {
                RestorePage(model: model)
            } else {
                Group {
                    // Two lists, each with its own columns and their widths.
                    if model.flow.showsResults { FolderTable(model: model, list: .results) } else { FolderTable(model: model, list: .folders) }
                }
                .overlay {
                    // The words of a search have its text, which can be long.
                    if let words = model.emptyWords { Text(words).foregroundStyle(.secondary).multilineTextAlignment(.center).padding() }
                }
                // Where Finder has its path bar: below the list, with the count of items at its end.
                Divider()
                HStack {
                    PathBar(parts: model.flow.pathParts) { model.go(to: $0) }
                    if model.isAsking || model.flow.isFetching || model.flow.searchesUnseen {
                        // Always in this place, and without words: it follows a click.
                        ProgressView().controlSize(.small).accessibilityLabel(model.isAsking || model.flow.isFetching ? "Reading the backup" : "Searching")
                    }
                    Text(model.flow.countText).font(.subheadline).foregroundStyle(.secondary).fixedSize()
                }
                .padding(.horizontal)
                .padding(.vertical, 4)
                .background(.bar)
            }
        }
        // Right under the toolbar, where the search field is: where it looks, and how far it is.
        .safeAreaBar(edge: .top, spacing: 0) { if let bar = model.flow.scopeBar { ScopeBar(model: model, bar: bar) } }
        // Only a button hears Esc also when nothing in the window has the keyboard. This one doesn't show.
        .background {
            Button("Stop") { model.escape() }
                .keyboardShortcut(.cancelAction)
                .disabled(!model.flow.takesEscape(isTyping: isTyping))
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}

/// The lines above the table, each with the sign and title that Details has. What was read stays on screen below them.
private struct Notices: View {
    @ObservedObject var model: BackupsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let problem = model.problem {
                Notice(symbol: Symbols.warning, color: .orange, title: problem.title, text: problem.words) {
                    if problem.canTryAgain { Button("Try Again") { model.tryAgain() } }
                }
            }
            if model.asksForLong {
                Notice(symbol: Symbols.information, color: .secondary, title: "Still reading the backup", text: "") {
                    Button("Stop") { model.stopBrowsing() }
                }
            }
            if model.fetchesForLong, let fetch = model.flow.fetch {
                HStack {
                    Title(symbol: Symbols.information, color: .secondary, text: fetch.title)
                    ProgressView(value: fetch.share).frame(minWidth: 60, maxWidth: 200).accessibilityLabel(fetch.title)
                    Text(fetch.words).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    Spacer(minLength: 0)
                    Button("Stop") { model.stopFetching() }
                }
            }
            if let problem = model.flow.fetchProblem {
                Notice(symbol: Symbols.warning, color: .orange, title: problem.title, text: problem.words) {
                    if problem.canTryAgain { Button("Try Again") { model.fetchAgain() } }
                }
            }
            if let problem = model.flow.searchProblem {
                Notice(symbol: Symbols.warning, color: .orange, title: problem.title, text: problem.words) {
                    if problem.canTryAgain { Button("Try Again") { model.goOnSearching() } }
                }
            }
            ForEach(model.flow.missingLines + model.flow.folderNotes, id: \.self) { line in
                Notice(symbol: Symbols.information, color: .secondary, title: line, text: "") {}
            }
            if let line = model.otherSetLine {
                Notice(symbol: Symbols.information, color: .secondary, title: line.text, text: "") {
                    if let title = line.linkTitle, let backup = line.backup {
                        // A link to other content, the one place for that style.
                        Button(title) { model.show(backup) }.buttonStyle(.link)
                    }
                }
            }
            if let file = model.unreadableRecord, RestoreNotice.isShown(restoring: model.isRestoring) {
                Notice(symbol: Symbols.warning, color: .orange, title: RestoreNotice.unreadableTitle,
                       text: RestoreNotice.unreadableText(file: file, home: Surroundings.locations.home.path)) {
                    Button("Put Aside") { model.putAsideTheRecord() }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, hasAny ? 10 : 0)
    }

    private var hasAny: Bool {
        model.problem != nil || model.asksForLong || model.fetchesForLong || model.flow.fetchProblem != nil || model.flow.searchProblem != nil
            || !model.flow.missingLines.isEmpty || !model.flow.folderNotes.isEmpty || model.otherSetLine != nil
            || (model.unreadableRecord != nil && RestoreNotice.isShown(restoring: model.isRestoring))
    }
}

/// Where the search looks, how far it is, and what stops it or goes on with it: a line under the toolbar in the style of Finder's, with
/// macOS's own buttons for one. SwiftUI's own scopes show only while the field has the keyboard, and have no room for the rest.
private struct ScopeBar: View {
    @ObservedObject var model: BackupsModel
    let bar: BackupsFlow.ScopeBar

    var body: some View {
        // In a narrow window the word in front goes first: the two choices say enough. It never asks for more than there is,
        // or the whole window's content would slide out at its side.
        ViewThatFits(in: .horizontal) {
            line(isNamed: true)
            line(isNamed: false)
        }
        .controlSize(.small)
        .padding(.horizontal)
        .padding(.vertical, 5)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func line(isNamed: Bool) -> some View {
        HStack(spacing: 8) {
            if isNamed { Text("Search:").font(ScopeBar.words).foregroundStyle(.secondary).fixedSize() }
            HStack(spacing: 2) {
                choice(BackupsFlow.thisTitle, .thisBackup)
                choice(bar.allTitle, .all)
            }
            Spacer(minLength: 8)
            if bar.isRunning {
                if let share = bar.share {
                    ProgressView(value: share).frame(minWidth: 40, idealWidth: 80, maxWidth: 160).accessibilityLabel("Searching the backups")
                } else {
                    ProgressView().accessibilityLabel("Searching the backup")
                }
            }
            if let words = bar.words { Text(words).foregroundStyle(.secondary).monospacedDigit().lineLimit(1) }
            switch bar.button {
            case .stop?: action("Stop") { model.stopSearch() }
            case .goOn?: action("Continue") { model.goOnSearching() }
            case nil: EmptyView()
            }
        }
    }

    /// As Finder's. The style of the buttons takes a font from its label alone.
    private static let words = Font.callout.bold()

    /// A click on the one that is picked changes nothing.
    private func choice(_ title: String, _ scope: BackupSearch.Scope) -> some View {
        Toggle(isOn: Binding(get: { bar.scope == scope }, set: { if $0 { model.choose(scope) } })) { Text(title).font(ScopeBar.words) }
            .toggleStyle(.button).buttonStyle(.accessoryBar).fixedSize()
    }

    private func action(_ title: String, _ does: @escaping () -> Void) -> some View {
        Button(action: does) { Text(title).font(.body) }.buttonStyle(.accessoryBarAction).fixedSize()
    }
}

/// One line above the table: what is the matter, more words beneath it, whole and wrapping, and what can be done.
private struct Notice<Buttons: View>: View {
    let symbol: String
    let color: Color
    let title: String
    let text: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Title(symbol: symbol, color: color, text: title)
                if !text.isEmpty {
                    Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            buttons
        }
    }
}

/// What is in it at its own height while there is room, and less with a scroll bar when there isn't. Without this a line of
/// text that wraps asks for a column as high as that text is at the narrowest width there can be: the content is then higher
/// than the window and slides out of it at the top.
struct AsHighAsThereIsRoom<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var measured: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                // Rounded up: half a point too little, and a Mac that always shows scroll bars shows one here.
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded(.up) }, action: { measured = $0 })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minHeight: 0, idealHeight: measured, maxHeight: measured)
        .layoutPriority(1)
    }
}

/// Gives the window a name under which AppKit keeps its frame: SwiftUI's own memory of it ends with the app, since the app
/// keeps macOS from opening its windows again at a start.
/// It also says when the window becomes the key window and when it stops being it: the menu commands are for it alone. And it keeps the
/// search field's text readable when the Mac turns dark or light.
private struct WindowFrame: NSViewRepresentable {
    let name: String
    let onKey: (Bool) -> Void

    func makeNSView(context: Context) -> Namer { Namer(name: name, onKey: onKey) }
    func updateNSView(_ view: Namer, context: Context) {}

    final class Namer: NSView {
        private let name: String
        private let onKey: (Bool) -> Void
        private var observers: [NSObjectProtocol] = []

        init(name: String, onKey: @escaping (Bool) -> Void) {
            self.name = name
            self.onKey = onKey
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return onKey(false) }
            // Setting the name also puts the window where it was left.
            let isFirst = UserDefaults.standard.string(forKey: "NSWindow Frame " + name) == nil
            if window.frameAutosaveName != name { window.setFrameAutosaveName(name) }
            // The first time it opens in the middle of the screen. A remembered frame is AppKit's to fit to the screens there are.
            if isFirst { window.center() }
            for (notification, isKey) in [(NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false), (NSWindow.willCloseNotification, false)] {
                observers.append(NotificationCenter.default.addObserver(forName: notification, object: window, queue: .main) { [onKey] _ in onKey(isKey) })
            }
            onKey(window.isKeyWindow)
        }

        /// SwiftUI writes the search field's text in a fixed colour, that of the look the Mac had when it was typed: black letters stay
        /// black when the Mac turns dark. Once more in the colour of the new look, after SwiftUI's own share.
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            DispatchQueue.main.async { [weak self] in self?.colourTheSearchField() }
        }

        private func colourTheSearchField() {
            func find(_ view: NSView) -> NSSearchField? { (view as? NSSearchField) ?? view.subviews.lazy.compactMap(find).first }
            // While somebody types, the field's editor draws the text, and in the right colour.
            guard let field = window?.toolbar?.items.lazy.compactMap({ ($0 as? NSSearchToolbarItem)?.searchField ?? $0.view.flatMap(find) }).first,
                  field.currentEditor() == nil, field.attributedStringValue.length > 0 else { return }
            var colour = NSColor.controlTextColor
            effectiveAppearance.performAsCurrentDrawingAppearance { colour = colour.usingColorSpace(.extendedSRGB) ?? colour }
            let text = NSMutableAttributedString(attributedString: field.attributedStringValue)
            text.addAttribute(.foregroundColor, value: colour, range: NSRange(location: 0, length: text.length))
            field.attributedStringValue = text
        }
    }
}
