import AppKit
import ResticBarCore
import SwiftUI

/// The window "Backups": every backup in a sidebar, and the folders of the one that is picked. The model asks the helper;
/// this window only shows what it has.
struct BackupsWindow: View {
    static let title = "Backups"
    @ObservedObject var model: BackupsModel
    /// Whether the sidebar shows: with it hidden, the restore's panel is hidden too.
    @State private var columns = NavigationSplitViewVisibility.automatic

    var body: some View {
        let screen = model.screen(now: Date())
        NavigationSplitView(columnVisibility: $columns) {
            BackupsSidebar(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            BackupsDetail(model: model)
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
                                switch action {
                                case .cancel:
                                    Button { model.cancelRestore() } label: { Label("Cancel Restore", systemImage: Symbols.stop) }.help("Cancel Restore")
                                case .leave:
                                    Button { model.leaveUnfinished() } label: { Label("Leave Unfinished", systemImage: Symbols.dismiss) }.help("Leave Unfinished")
                                case .finish:
                                    Button { model.finishRestore() } label: { Label("Finish Restore", systemImage: Symbols.finish) }.help("Finish Restore")
                                case .showInFinder:
                                    Button { model.showInFinder() } label: { Label("Show in Finder", systemImage: Symbols.folder) }.help("Show in Finder")
                                case .dismiss:
                                    Button { model.dismissRestore() } label: { Label("Dismiss", systemImage: Symbols.dismiss) }.help("Dismiss")
                                }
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
                        Button { model.offerRestore() } label: { Label("Restore…", systemImage: Symbols.restore) }
                            // An ordinary toolbar button with its name: no Mac app has a tinted one there.
                            .labelStyle(.titleAndIcon)
                            .disabled(!model.flow.canStartRestore(blocked: screen.blocksRestore != nil))
                            .help(screen.blocksRestore ?? "Restore the selected items, or the folder that is shown")
                    }
                    }
                }
        }
        // As in a Finder window: the folder that is shown, with the backup it is from beneath it.
        .navigationTitle(model.title)
        .navigationSubtitle(model.subtitle)
        // With the toolbar the window is never smaller than 780 by 420.
        .frame(minWidth: 780, minHeight: 360)
        .background(WindowFrame(name: "backups", onKey: { model.setFront($0) }))
        .sheet(isPresented: Binding(get: { model.offer != nil }, set: { if !$0 { model.closeOffer() } })) {
            RestoreSheet(model: model)
        }
        .alert(model.activity?.cancelQuestion.title ?? "", isPresented: $model.asksToCancel, presenting: model.activity?.cancelQuestion) { question in
            Button(question.keep, role: .cancel) {}
            Button(question.stop) { model.stopTheRestore() }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Right under the toolbar, with the title and the backup's name: what that backup stored.
            if model.showsFacts {
                BackupFacts(facts: model.facts)
                Divider()
            }
            // The lines never make the window higher than it is: where there is no room for all of them, they scroll.
            AsHighAsThereIsRoom { Notices(model: model) }
            if model.showsReport {
                RestorePage(model: model)
            } else {
                FolderTable(model: model)
                    .overlay {
                        if let words = model.emptyWords { Text(words).foregroundStyle(.secondary) }
                    }
                // Where Finder has its path bar: below the list, with the count of items at its end.
                Divider()
                HStack {
                    PathBar(parts: model.browser.pathParts) { model.go(to: $0) }
                    if model.isAsking {
                        // Always in this place, and without words: it follows a click.
                        ProgressView().controlSize(.small).accessibilityLabel("Reading the backup")
                    }
                    Text(model.browser.countText).font(.subheadline).foregroundStyle(.secondary).fixedSize()
                }
                .padding(.horizontal)
                .padding(.vertical, 4)
                .background(.bar)
            }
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
            if let note = model.flow.pickNote {
                Notice(symbol: Symbols.information, color: .secondary, title: note, text: "") {}
            }
            if let note = model.browser.note {
                Notice(symbol: Symbols.information, color: .secondary, title: note, text: "") {}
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
        model.problem != nil || model.asksForLong || model.flow.pickNote != nil || model.browser.note != nil || model.otherSetLine != nil
            || (model.unreadableRecord != nil && RestoreNotice.isShown(restoring: model.isRestoring))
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
/// It also says when the window becomes the key window and when it stops being it: the menu commands are for it alone.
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
            window.minSize = NSSize(width: 780, height: 420)
            for (notification, isKey) in [(NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false), (NSWindow.willCloseNotification, false)] {
                observers.append(NotificationCenter.default.addObserver(forName: notification, object: window, queue: .main) { [onKey] _ in onKey(isKey) })
            }
            onKey(window.isKeyWindow)
        }
    }
}
