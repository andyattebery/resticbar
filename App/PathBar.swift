import AppKit
import ResticBarCore
import SwiftUI

/// The path of the folder that is shown, and of the item that is selected, as the Mac's own path control. Its items are made by
/// hand: what a backup has isn't on this Mac. A click on a folder goes there. Too long, the middle folders are cut short, and the
/// tooltip has the whole path.
struct PathBar: NSViewRepresentable {
    let parts: [FolderBrowser.PathPart]
    let go: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parts: parts, go: go) }

    func makeNSView(context: Context) -> NSPathControl {
        let control = NSPathControl()
        control.pathStyle = .standard
        // Small, as Finder's path bar is.
        control.controlSize = .small
        control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        control.isEditable = false
        // The keyboard goes to the sidebar and the table. A click still reaches it.
        control.refusesFirstResponder = true
        control.focusRingType = .none
        control.target = context.coordinator
        control.action = #selector(Coordinator.clicked(_:))
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setAccessibilityLabel("Path")
        return control
    }

    func updateNSView(_ control: NSPathControl, context: Context) {
        context.coordinator.go = go
        guard context.coordinator.parts != parts || control.pathItems.isEmpty else { return }
        context.coordinator.parts = parts
        control.pathItems = parts.map { part in
            let item = NSPathControlItem()
            item.title = part.title
            // The Mac's own pictures, as Finder's path bar has them.
            item.image = FinderList.picture(of: part.title, isFolder: part.kind == .folder, size: 13)
            return item
        }
        control.toolTip = parts.map { $0.title }.joined(separator: " ▸ ")
    }

    final class Coordinator: NSObject {
        var parts: [FolderBrowser.PathPart]
        var go: (String) -> Void

        init(parts: [FolderBrowser.PathPart], go: @escaping (String) -> Void) {
            self.parts = parts
            self.go = go
        }

        @objc func clicked(_ sender: NSPathControl) {
            guard let item = sender.clickedPathItem, let index = sender.pathItems.firstIndex(of: item), parts.indices.contains(index), parts[index].kind == .folder else { return }
            go(parts[index].path)
        }
    }
}
