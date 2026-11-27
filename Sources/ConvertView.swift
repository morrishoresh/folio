import SwiftUI

struct ConvertView: View {
    let photos: [Photo]
    let onFinished: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var analyses: [Converter.Analysis]?
    @State private var options = Converter.Options()
    @State private var progress: Int?
    @State private var errors: [(String, String)] = []
    @State private var done = false

    private var plans: [Converter.Plan] {
        (analyses ?? []).compactMap { Converter.plan($0, options) }
    }

    var body: some View {
        let plans = plans
        VStack(alignment: .leading, spacing: 14) {
            Text("Convert Picasa Metadata").font(.title2.bold())
            Text("Copies Picasa tags, captions, stars, named faces, albums and rotations from .picasa.ini (and legacy IPTC fields) into standard XMP, which Apple Photos, Lightroom, digiKam and most other apps read. .picasa.ini files are left in place.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if analyses == nil {
                ProgressView("Checking \(photos.count) photos…")
            } else if done {
                result(plans)
            } else {
                form(plans)
            }
        }
        .padding(20)
        .frame(width: 560)
        .task {
            let photos = photos
            analyses = await Task.detached(priority: .userInitiated) {
                photos.filter { $0.picasa != nil || $0.embedded.hasIIM }.map(Converter.Analysis.init)
            }.value
        }
    }

    @ViewBuilder
    private func form(_ plans: [Converter.Plan]) -> some View {
        let withData = analyses?.filter(\.hasLegacyData).count ?? 0
        Picker("Write to", selection: $options.mode) {
            Text("Image file (recommended)").tag(Converter.Mode.embed)
            Text("Sidecar .xmp only").tag(Converter.Mode.sidecar)
        }
        .pickerStyle(.radioGroup)
        .disabled(progress != nil)
        Text(options.mode == .embed
             ? "Metadata is added to JPEG, PNG, TIFF and HEIC files without re-encoding the image. RAW and other formats get a sidecar .xmp. Most apps (including Apple Photos) ignore sidecars for JPEGs."
             : "Originals are not modified. Lightroom and Apple Photos do not read sidecars for JPEG files.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        Grid(alignment: .leading, verticalSpacing: 4) {
            row("Tags → keywords", $options.keywords, plans.filter { $0.keywords != nil }.count)
            row("Captions → description", $options.captions, plans.filter { $0.caption != nil }.count)
            row("Stars → 5-star rating", $options.stars, plans.filter { $0.rating != nil }.count)
            row("Named faces → MWG face regions", $options.faces, plans.filter { $0.faces != nil }.count)
            row("Albums → keywords under “\(Converter.albumRoot)”", $options.albums, plans.filter { $0.hierarchical != nil }.count)
            row("Rotation → EXIF orientation", $options.rotation, plans.filter { $0.orientation != nil }.count)
        }
        .disabled(progress != nil)

        Toggle("Keep a copy of each changed file in a hidden \(Converter.backupFolderName) folder next to it", isOn: $options.backup)
            .disabled(progress != nil)

        let alreadyDone = withData - plans.count
        Text("\(withData) photos have Picasa or legacy IPTC data. \(plans.count) need writing\(alreadyDone > 0 ? "; \(alreadyDone) already converted" : "").")
            .font(.callout)

        if let progress {
            ProgressView(value: Double(progress), total: Double(max(plans.count, 1))) {
                Text("Writing \(progress) of \(plans.count)…")
            }
        }

        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(progress != nil)
            Button("Convert \(plans.count) Photos") { run(plans) }
                .keyboardShortcut(.defaultAction)
                .disabled(plans.isEmpty || progress != nil)
        }
    }

    private func row(_ title: String, _ on: Binding<Bool>, _ count: Int) -> some View {
        GridRow {
            Toggle(title, isOn: on)
            Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
        }
    }

    @ViewBuilder
    private func result(_ remaining: [Converter.Plan]) -> some View {
        Label(errors.isEmpty ? "Conversion finished." : "Finished with \(errors.count) errors.",
              systemImage: errors.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(errors.isEmpty ? .green : .orange)
        if !errors.isEmpty {
            List(errors, id: \.0) { name, message in
                VStack(alignment: .leading) {
                    Text(name).bold()
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(height: 160)
        }
        HStack {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private func run(_ plans: [Converter.Plan]) {
        progress = 0
        let backup = options.backup
        Task {
            var failures: [(String, String)] = []
            for (i, plan) in plans.enumerated() {
                let error = await Task.detached(priority: .userInitiated) { () -> String? in
                    do { try Converter.apply(plan, backup: backup); return nil } catch { return error.localizedDescription }
                }.value
                if let error { failures.append((plan.photo.url.path, error)) }
                progress = i + 1
            }
            errors = failures
            done = true
            onFinished()
        }
    }
}
