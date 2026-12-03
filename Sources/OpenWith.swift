import AppKit
import SwiftUI

/// Opening the shown photo in another app: the viewer's Open button uses the app chosen in its settings
/// (Preview until one is chosen); its menu lists every app that opens the photo.
@MainActor
enum OpenWith {
    static let defaultsKey = "openWithApp"
    static let fallbackID = "com.apple.Preview"

    struct App: Identifiable, Hashable {
        /// Bundle identifier.
        let id: String
        let url: URL
        let name: String

        var icon: NSImage {
            let image = NSWorkspace.shared.icon(forFile: url.path)
            image.size = NSSize(width: 16, height: 16)
            return image
        }
    }

    static func app(at url: URL) -> App? {
        guard let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        return App(id: id, url: url, name: FileManager.default.displayName(atPath: url.path))
    }

    static func app(withID id: String) -> App? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).flatMap(app(at:))
    }

    /// The app chosen in settings (`id`, empty when none was chosen), or Preview when it is not installed.
    static func preferred(_ id: String) -> App? {
        (id.isEmpty ? nil : app(withID: id)) ?? app(withID: fallbackID)
    }

    /// Apps that open `file`, sorted by name: one per bundle identifier (the copy Launch Services prefers),
    /// without Folio Viewer itself.
    static func apps(for file: URL) -> [App] {
        var seen: Set<String> = []
        return NSWorkspace.shared.urlsForApplications(toOpen: file)
            .compactMap(app(at:))
            .filter { $0.id != DefaultViewer.viewerBundleID && seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func open(_ file: URL, in app: App) {
        NSWorkspace.shared.open([file], withApplicationAt: app.url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, image: NSImage? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        self.image = image
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

/// The NSView behind a SwiftUI view, for positioning an NSMenu under it.
final class MenuAnchor {
    weak var view: NSView?

    /// Shows `menu` below the anchored view, aligned with its left edge.
    @MainActor
    func popUp(_ menu: NSMenu) {
        guard let view else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4), in: view)
    }
}

struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        anchor.view = v
        return v
    }

    func updateNSView(_ v: NSView, context: Context) { anchor.view = v }
}
