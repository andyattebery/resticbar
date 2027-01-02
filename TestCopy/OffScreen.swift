import AppKit
import ServiceManagement
import SwiftUI
import Vision

/// Keeps the trial away from whoever works at the Mac: its windows stand where no screen is, it is never the active app, and it
/// has no icon in the Dock or the menu bar. They are drawn as if they had the keyboard. Parts of AppKit are exchanged for
/// that, some of them not public, which only a test copy may do.
enum OffScreen {
    /// The window that counts as the one with the keyboard, for as long as it is open.
    static var front: NSWindow? {
        get { chosen.flatMap { $0.isVisible ? $0 : nil } }
        set { chosen = newValue }
    }
    private static weak var chosen: NSWindow?
    /// By macOS's own list of windows, looked at every 10 ms: those of this process that were on a screen.
    private(set) static var seen: [String] = []
    private static var watch: Timer?
    /// Whether the app asked to be in the Dock last.
    fileprivate(set) static var isInTheDock = false
    private static let shift: CGFloat = 40_000

    /// False when a window can't be kept away. Then the trial doesn't go on.
    static func begin() -> Bool {
        func exchange(_ type: AnyClass, _ theirs: Selector, _ mine: Selector) -> Bool {
            guard let one = class_getInstanceMethod(type, theirs), let other = class_getInstanceMethod(type, mine) else { return false }
            method_exchangeImplementations(one, other)
            return true
        }
        guard exchange(NSWindow.self, NSSelectorFromString("_setFrameCommon:display:fromServer:"), #selector(NSWindow.offScreenSetFrame(_:display:fromServer:))),
              exchange(NSWindow.self, #selector(NSWindow.constrainFrameRect(_:to:)), #selector(NSWindow.offScreenConstrain(_:to:))),
              exchange(NSWindow.self, #selector(getter: NSWindow.isKeyWindow), #selector(getter: NSWindow.offScreenIsKey)),
              exchange(NSWindow.self, #selector(getter: NSWindow.isMainWindow), #selector(getter: NSWindow.offScreenIsMain)),
              exchange(NSApplication.self, #selector(getter: NSApplication.keyWindow), #selector(getter: NSApplication.offScreenKeyWindow)),
              exchange(NSApplication.self, #selector(getter: NSApplication.mainWindow), #selector(getter: NSApplication.offScreenMainWindow)),
              exchange(NSApplication.self, #selector(NSApplication.setActivationPolicy(_:)), #selector(NSApplication.offScreenPolicy(_:))),
              exchange(NSApplication.self, #selector(NSApplication.activate(ignoringOtherApps:)), #selector(NSApplication.offScreenActivate(_:))),
              exchange(NSRunningApplication.self, #selector(NSRunningApplication.activate(from:options:)), #selector(NSRunningApplication.offScreenActivate(from:options:))),
              exchange(NSWorkspace.self, #selector(NSWorkspace.activateFileViewerSelecting(_:)), #selector(NSWorkspace.offScreenReveal(_:))),
              exchange(NSWorkspace.self, #selector(NSWorkspace.open(_:) as (NSWorkspace) -> (URL) -> Bool), #selector(NSWorkspace.offScreenOpen(_:))),
              let list = class_getClassMethod(SMAppService.self, #selector(SMAppService.openSystemSettingsLoginItems)) else { return false }
        let noted: @convention(block) (AnyObject) -> Void = { _ in Run.note("System Settings would open its list of background activity") }
        method_setImplementation(list, imp_implementationWithBlock(noted))
        // Drawn as the window in front. Where macOS no longer has one of these, the pictures look as if another app were in front.
        for name in ["hasKeyAppearance", "hasMainAppearance", "_hasKeyAppearance", "_hasMainAppearance", "_hasActiveAppearance", "_hasActiveAppearanceIgnoringKeyFocus"] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(NSWindow.self, selector) else { continue }
            typealias Asking = @convention(c) (AnyObject, Selector) -> Bool
            let theirs = unsafeBitCast(method_getImplementation(method), to: Asking.self)
            let mine: @convention(block) (NSWindow) -> Bool = { $0.isFront || theirs($0, selector) }
            method_setImplementation(method, imp_implementationWithBlock(mine))
        }
        // A window that is made in its place at once.
        let making = #selector(NSWindow.init(contentRect:styleMask:backing:defer:))
        guard let made = class_getInstanceMethod(NSWindow.self, making) else { return false }
        typealias Making = @convention(c) (AnyObject, Selector, NSRect, UInt, UInt, Bool) -> Unmanaged<AnyObject>?
        let theirs = unsafeBitCast(method_getImplementation(made), to: Making.self)
        let mine: @convention(block) (AnyObject, NSRect, UInt, UInt, Bool) -> Unmanaged<AnyObject>? = { window, rect, style, backing, later in
            theirs(window, making, moved(rect, of: window), style, backing, later)
        }
        method_setImplementation(made, imp_implementationWithBlock(mine))
        // Tried on one that never shows.
        guard NSWindow(contentRect: NSRect(x: 100, y: 100, width: 10, height: 10), styleMask: [.borderless], backing: .buffered, defer: true).frame.minX > shift / 2 else { return false }
        let timer = Timer(timeInterval: 0.01, repeats: true) { _ in look() }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
        return true
    }

    static func moved(_ rect: NSRect, of window: AnyObject) -> NSRect {
        guard rect.minX < shift / 2, !String(describing: type(of: window)).contains("Status") else { return rect }
        return rect.offsetBy(dx: shift, dy: 0)
    }

    /// Mission Control brings every window onto the screen, wherever it stands, but for one that is as fixed as the desktop.
    static func keepOutOfMissionControl(_ window: NSWindow) { window.collectionBehavior = [.stationary, .ignoresCycle] }

    private static func hideWhatIsNew() {
        for window in NSApp.windows {
            guard window.responds(to: NSSelectorFromString("statusItem")) else {
                if !window.collectionBehavior.contains(.stationary) { keepOutOfMissionControl(window) }
                continue
            }
            // The icon in the menu bar is SwiftUI's. It goes as soon as it is there.
            if let item = window.value(forKey: "statusItem") as? NSStatusItem, item.isVisible { item.isVisible = false }
        }
    }

    private static func look() {
        hideWhatIsNew()
        guard let all = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return }
        // Screens stand side by side, whatever their heights: past the last one's right edge nothing is seen.
        let edge = NSScreen.screens.map(\.frame.maxX).max() ?? 0
        for one in all where one[kCGWindowOwnerPID as String] as? Int32 == getpid() {
            guard (one[kCGWindowLayer as String] as? Int ?? 0) < 20, let bounds = one[kCGWindowBounds as String] as? [String: Double], let x = bounds["X"], x < edge else { continue }
            let number = one[kCGWindowNumber as String] as? Int ?? 0
            guard !seen.contains(where: { $0.hasPrefix("\(number) ") }) else { continue }
            let window = NSApp.windows.first { $0.windowNumber == number }
            seen.append("\(number) \(window.map { "\(type(of: $0)) “\($0.title)”" } ?? "not in the app's list"), \(Int(bounds["Width"] ?? 0)) × \(Int(bounds["Height"] ?? 0)) at \(Int(x)), \(Int(bounds["Y"] ?? 0))")
            Run.note("on a screen: \(seen.last!)")
        }
    }

    /// The window as a screen would show it, the sidebar's glass too. The function is no longer in the SDK's headers, so it is looked up by its name.
    static func picture(of window: NSWindow) -> NSBitmapImageRep? {
        // An alert is drawn by a window of glass that macOS hangs on it, and is empty itself.
        let window = window.childWindows?.first { String(describing: type(of: $0)).contains("GlassEffect") } ?? window
        typealias Function = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        // This window alone, with its frame's shape and nothing around it.
        return unsafeBitCast(symbol, to: Function.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0).map { NSBitmapImageRep(cgImage: $0.takeRetainedValue()) }
    }

    /// The texts that can be read in a window, from its picture: what a person sees, whatever the app's data say. The quick way mistakes
    /// signs such as `~/` and `*`. The accurate one has macOS compile its model for every newly built copy, which took up to 146 s.
    static func words(in window: NSWindow) -> [String] { read(window).map(\.string) }

    private static func read(_ window: NSWindow) -> [VNRecognizedText] {
        guard let drawn = picture(of: window)?.cgImage else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: drawn).perform([request])
        return request.results?.compactMap { $0.topCandidates(1).first } ?? []
    }

    /// Where in the window this can be read, for a click on it.
    static func place(of text: String, in window: NSWindow) -> NSPoint? {
        for one in read(window) {
            guard let range = one.string.range(of: text), let box = try? one.boundingBox(for: range)?.boundingBox else { continue }
            return NSPoint(x: box.midX * window.frame.width, y: box.midY * window.frame.height)
        }
        return nil
    }

    /// Whether one of these texts has this in it. Now and then the quick way reads a space into a word, and an apostrophe is a straight one.
    static func finds(_ text: String, in words: [String]) -> Bool {
        func joined(_ text: String) -> String { text.filter { !$0.isWhitespace }.replacingOccurrences(of: "’", with: "'") }
        return words.contains { joined($0).contains(joined(text)) }
    }
}

extension NSWindow {
    @objc func offScreenSetFrame(_ frame: NSRect, display: Bool, fromServer: Bool) { offScreenSetFrame(OffScreen.moved(frame, of: self), display: display, fromServer: fromServer) }
    @objc func offScreenConstrain(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    fileprivate var isFront: Bool { OffScreen.front.map { $0 === self || $0.attachedSheet === self } ?? false }
    @objc var offScreenIsKey: Bool { isFront }
    @objc var offScreenIsMain: Bool { isFront }
}

extension NSApplication {
    @objc var offScreenKeyWindow: NSWindow? { OffScreen.front?.attachedSheet ?? OffScreen.front }
    @objc var offScreenMainWindow: NSWindow? { OffScreen.front }
    @objc func offScreenPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool {
        OffScreen.isInTheDock = policy == .regular
        return true
    }
    @objc func offScreenActivate(_ ignoringOtherApps: Bool) {}
}

extension NSRunningApplication {
    /// No app on the Mac comes to the front by the trial.
    @objc func offScreenActivate(from application: NSRunningApplication, options: NSApplication.ActivationOptions) -> Bool {
        Run.note("the app before would come back to the front")
        return true
    }
}

extension NSWorkspace {
    /// The Finder isn't asked to show a restored folder.
    @objc func offScreenReveal(_ urls: [URL]) { Run.note("the Finder would show \(urls.map(\.lastPathComponent))") }
    /// Nor System Settings, or the Finder, to open anything.
    @objc func offScreenOpen(_ url: URL) -> Bool {
        Run.note("macOS would open \(url.isFileURL ? url.lastPathComponent : url.absoluteString)")
        return true
    }
}
