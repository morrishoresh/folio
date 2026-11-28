import AppKit
import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library

    var body: some View {
        @Bindable var library = library
        TabView {
            Form {
                Section {
                    ListField(title: "Ignore folders named", items: $library.settings.ignoredFolderNames,
                              prompt: "foo, @eaDir, Thumbs")
                    ListField(title: "Ignore file types", items: $library.settings.ignoredExtensions, prompt: "gif, bmp",
                              normalize: IgnoreRules.normalizeExtension)
                } header: {
                    Text("All Albums")
                } footer: {
                    Text("Comma-separated. Folder names match at any depth, ignoring case; * and ? are wildcards. Hidden folders (such as Picasa's .picasaoriginals) are always skipped. Each album can add its own in Album Settings.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tabItem { Label("Ignore", systemImage: "eye.slash") }

            Form {
                Slider(value: $library.settings.slideshow.interval, in: 1...30, step: 1) {
                    Text("Seconds per photo: \(Int(library.settings.slideshow.interval))")
                }
                Toggle("Shuffle", isOn: $library.settings.slideshow.shuffle)
                Toggle("Loop", isOn: $library.settings.slideshow.loop)
                Toggle("Crossfade", isOn: $library.settings.slideshow.fade)
                Toggle("Show captions", isOn: $library.settings.slideshow.showCaption)
            }
            .tabItem { Label("Slideshow", systemImage: "play.rectangle") }

            FinderSettings()
                .tabItem { Label("Finder", systemImage: "macwindow") }

            CacheSettings()
                .tabItem { Label("Cache", systemImage: "internaldrive") }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 320)
    }
}

private struct FinderSettings: View {
    @State private var handler = DefaultViewer.current
    @State private var busy = false
    @State private var failed: [String] = []

    var body: some View {
        Form {
            Section {
                LabeledContent("Photos open in") {
                    Text(handler.map { FileManager.default.displayName(atPath: $0.path) } ?? "—")
                }
                HStack {
                    Button("Use Folio Viewer") { change(to: DefaultViewer.viewer) }
                        .disabled(busy || DefaultViewer.isViewer(handler))
                    Button("Use Preview") { if let p = DefaultViewer.preview { change(to: p) } }
                        .disabled(busy || DefaultViewer.preview == nil || handler == DefaultViewer.preview)
                }
            } footer: {
                Text("For JPEG, PNG, HEIC, TIFF, GIF, WebP, RAW and the other formats Folio reads. Folio Viewer is a separate app inside Folio: a photo opened from Finder shows in its own window, with the other photos in its folder in the thumbnail strip, without opening or changing Folio.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !failed.isEmpty {
                Text("Not changed: \(failed.joined(separator: ", "))").foregroundStyle(.secondary)
            }
        }
    }

    private func change(to app: URL) {
        busy = true
        Task {
            failed = await DefaultViewer.set(app).map { $0.preferredFilenameExtension ?? $0.identifier }
            handler = DefaultViewer.current
            busy = false
        }
    }
}

private struct CacheSettings: View {
    @Environment(Library.self) private var library
    @State private var size: Int64?

    var body: some View {
        Form {
            LabeledContent("Location") {
                Button(AppFolders.cache.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
                    NSWorkspace.shared.open(AppFolders.support)
                }
                .buttonStyle(.link)
            }
            LabeledContent("Size", value: size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "…")
            @Bindable var library = library
            Picker("Thumbnail limit", selection: $library.settings.thumbnailCacheLimitMB) {
                Text("512 MB").tag(512)
                Text("1 GB").tag(1024)
                Text("2 GB").tag(2048)
                Text("5 GB").tag(5120)
                Text("10 GB").tag(10240)
                Text("No limit").tag(0)
            }
            Text("Album scans and thumbnails. Nothing is written to album folders. Trimmed automatically: data of deleted albums and thumbnails of photos no longer in any album are removed, then the least recently used thumbnails beyond the limit.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Clear Cache") {
                library.clearCache()
                size = 0
            }
        }
        .task { size = await Task.detached { CacheStore.size() }.value }
    }
}
