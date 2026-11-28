import AppKit
import CoreServices
import UniformTypeIdentifiers

/// Which app Finder opens photos with: Folio Viewer (inside Folio.app) or another one.
@MainActor
enum DefaultViewer {
    static let viewerBundleID = "local.morris.folio.viewer"
    static var viewer: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Folio Viewer.app") }

    /// Every image type Folio reads. Finder picks the app by a file's most specific type, so `public.image` alone is not enough.
    static var types: [UTType] {
        Set(ImageTypes.supported.compactMap { UTType(filenameExtension: $0) }.filter { !$0.isDynamic && $0.conforms(to: .image) })
            .sorted { $0.identifier < $1.identifier }
    }

    static var preview: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") }

    /// The app that opens JPEG files.
    static var current: URL? { NSWorkspace.shared.urlForApplication(toOpen: .jpeg) }

    static func isViewer(_ app: URL?) -> Bool {
        app.flatMap { Bundle(url: $0)?.bundleIdentifier } == viewerBundleID
    }

    /// Makes `app` open every image type; returns the types that could not be changed.
    static func set(_ app: URL) async -> [UTType] {
        // Launch Services only knows an embedded app once it is registered.
        LSRegisterURL(app as CFURL, true)
        var failed: [UTType] = []
        for t in types {
            do { try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: t) } catch { failed.append(t) }
        }
        return failed
    }
}
