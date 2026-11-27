import AppKit
import SwiftUI

struct PhotoViewer: View {
    let photos: [Photo]
    @Binding var current: URL?
    let onSlideshow: (URL) -> Void

    @AppStorage("viewerShowsInfo") private var showInfo = true
    @AppStorage("viewerShowsFaces") private var showFaces = false
    @FocusState private var focused: Bool

    private var index: Int { photos.firstIndex { $0.url == current } ?? 0 }
    private var photo: Photo { photos[index] }

    var body: some View {
        HStack(spacing: 0) {
            LargeImage(photo: photo, showFaces: showFaces)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .onTapGesture(count: 2) { current = nil }
            if showInfo {
                Divider()
                InfoPanel(photo: photo).frame(width: 320)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { go(-1) }
        .onKeyPress(.rightArrow) { go(1) }
        .onKeyPress(.escape) { current = nil; return .handled }
        .onKeyPress(.return) { current = nil; return .handled }
        .onKeyPress(characters: .init(charactersIn: "iIfF")) { press in
            if press.characters.lowercased() == "i" { showInfo.toggle() } else { showFaces.toggle() }
            return .handled
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { current = nil } label: { Label("Back to Grid", systemImage: "square.grid.2x2") }
                    .help("Back to grid (Esc)")
                Button { _ = go(-1) } label: { Label("Previous", systemImage: "chevron.left") }
                    .disabled(index == 0)
                Button { _ = go(1) } label: { Label("Next", systemImage: "chevron.right") }
                    .disabled(index == photos.count - 1)
            }
            ToolbarItemGroup {
                Toggle(isOn: $showInfo) { Label("Info", systemImage: "info.circle") }
                    .help("Show info (I)")
            }
        }
        .task(id: index) { preload(index + 1); preload(index - 1) }
    }

    private func go(_ delta: Int) -> KeyPress.Result {
        let next = index + delta
        guard photos.indices.contains(next) else { return .handled }
        current = photos[next].url
        return .handled
    }

    private func preload(_ i: Int) {
        guard photos.indices.contains(i) else { return }
        let p = photos[i]
        Task { _ = await ImageLoader.shared.image(p.url, maxPixel: LargeImage.maxPixel, rotation: p.rotation) }
    }
}

private struct LargeImage: View {
    let photo: Photo
    let showFaces: Bool
    @State private var image: CGImage?
    @State private var shownURL: URL?

    static var maxPixel: Int {
        let s = NSScreen.main.map { $0.frame.size.applying(.init(scaleX: $0.backingScaleFactor, y: $0.backingScaleFactor)) }
        return Int(max(s?.width ?? 2560, s?.height ?? 1600))
    }

    var body: some View {
        GeometryReader { geo in
            if let image {
                let fit = fittedRect(CGSize(width: image.width, height: image.height), in: geo.size)
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: fit.width, height: fit.height)
                    .position(x: fit.midX, y: fit.midY)
                if showFaces {
                    ForEach(Array(photo.displayFaces.enumerated()), id: \.offset) { _, face in
                        FaceBox(face: face, fit: fit)
                    }
                }
            }
        }
        .task(id: photo.url) {
            // Show a cached thumbnail at once, then the full-size image.
            if shownURL != photo.url {
                image = [512, 384, 256].lazy.compactMap {
                    ImageLoader.shared.cached(photo.url, maxPixel: $0, rotation: photo.rotation)
                }.first
            }
            if let full = await ImageLoader.shared.image(photo.url, maxPixel: Self.maxPixel, rotation: photo.rotation),
               !Task.isCancelled {
                image = full
                shownURL = photo.url
            }
        }
    }

    private func fittedRect(_ img: CGSize, in box: CGSize) -> CGRect {
        guard img.width > 0, img.height > 0 else { return .zero }
        let s = min(box.width / img.width, box.height / img.height)
        let w = img.width * s, h = img.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }
}

private struct FaceBox: View {
    let face: Face
    let fit: CGRect

    var body: some View {
        let r = CGRect(x: fit.minX + face.rect.minX * fit.width, y: fit.minY + face.rect.minY * fit.height,
                       width: face.rect.width * fit.width, height: face.rect.height * fit.height)
        Rectangle()
            .strokeBorder(.yellow, lineWidth: 2)
            .frame(width: r.width, height: r.height)
            .position(x: r.midX, y: r.midY)
        Text(face.name)
            .font(.caption.bold())
            .padding(.horizontal, 4)
            .background(.yellow, in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(.black)
            .fixedSize()
            .position(x: r.midX, y: r.maxY + 10)
    }
}

struct InfoPanel: View {
    let photo: Photo
    @State private var details: PhotoDetails?

    var body: some View {
        Form {
            Section {
                LabeledContent("Name", value: photo.name)
                if photo.embedded.captureDate == nil {
                    LabeledContent("Modified", value: photo.date.formatted(date: .abbreviated, time: .shortened))
                }
                LabeledContent("Folder") {
                    Button(photo.url.deletingLastPathComponent().lastPathComponent) {
                        NSWorkspace.shared.activateFileViewerSelecting([photo.url])
                    }
                    .buttonStyle(.link)
                    .help(photo.url.deletingLastPathComponent().path)
                }
                LabeledContent("Rating") {
                    if photo.rating > 0 {
                        Text(String(repeating: "★", count: min(photo.rating, 5))).foregroundStyle(.yellow)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
            }
            if let c = photo.caption {
                Section("Caption") { Text(c).textSelection(.enabled) }
            }
            if !photo.keywords.isEmpty {
                Section("Tags") { Text(photo.keywords.joined(separator: ", ")).textSelection(.enabled) }
            }
            if !photo.people.isEmpty {
                Section("People") { Text(photo.people.joined(separator: ", ")) }
            }
            if let d = details {
                rows("Camera", d.camera)
                rows("Exposure", d.exposure)
                rows("File", d.file)
                if !d.location.isEmpty {
                    Section("Location") {
                        ForEach(d.location, id: \.label) { LabeledContent($0.label, value: $0.value) }
                        if let url = d.mapsURL {
                            Button("Open in Maps") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
            }
            if let p = photo.picasa {
                Section("Picasa (.picasa.ini)") {
                    if p.starred { LabeledContent("Star", value: "Yes") }
                    if !p.keywords.isEmpty { LabeledContent("Tags", value: p.keywords.joined(separator: ", ")) }
                    if !p.faces.isEmpty { LabeledContent("Faces", value: p.faces.map(\.name).joined(separator: ", ")) }
                    if !p.albums.isEmpty { LabeledContent("Albums", value: p.albums.joined(separator: ", ")) }
                    if p.rotation != 0 { LabeledContent("Rotation", value: "\(p.rotation * 90)° clockwise") }
                }
            }
            if let s = photo.embedded.sidecar {
                Section("Sidecar") { Text(s.lastPathComponent) }
            }
        }
        .formStyle(.grouped)
        .task(id: photo.url) {
            let url = photo.url
            details = await Task.detached(priority: .userInitiated) { PhotoDetails(url) }.value
        }
    }

    @ViewBuilder
    private func rows(_ title: String, _ rows: [PhotoDetails.Row]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows, id: \.label) { LabeledContent($0.label, value: $0.value).textSelection(.enabled) }
            }
        }
    }
}
