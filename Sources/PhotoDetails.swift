import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Camera, exposure, file and location details of one photo, read on demand for the info panel.
struct PhotoDetails {
    typealias Row = (label: String, value: String)

    var camera: [Row] = []
    var exposure: [Row] = []
    var file: [Row] = []
    var location: [Row] = []
    var coordinate: (latitude: Double, longitude: Double)?

    init(_ url: URL) {
        let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        let p = src.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let aux = p[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]

        // Camera
        let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces)
        let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
        if let model {
            // Many models already start with the make's first word ("Canon EOS 5D", make "Canon Inc.").
            let brand = make?.split(separator: " ").first.map { $0.lowercased() } ?? ""
            let name = make == nil || model.lowercased().hasPrefix(brand) ? model : "\(make!) \(model)"
            camera.append(("Camera", name))
        } else if let make {
            camera.append(("Camera", make))
        }
        if let lens = exif[kCGImagePropertyExifLensModel] as? String ?? aux[kCGImagePropertyExifAuxLensModel] as? String,
           !lens.isEmpty {
            camera.append(("Lens", lens))
        }
        if let software = tiff[kCGImagePropertyTIFFSoftware] as? String, !software.isEmpty {
            camera.append(("Software", software))
        }

        // Exposure
        if let f = Self.double(exif[kCGImagePropertyExifFocalLength]) {
            var s = "\(Self.trim(f)) mm"
            if let e = Self.double(exif[kCGImagePropertyExifFocalLenIn35mmFilm]), e > 0, Int(e) != Int(f.rounded()) {
                s += " (\(Int(e)) mm full-frame)"
            }
            exposure.append(("Focal length", s))
        }
        if let n = Self.double(exif[kCGImagePropertyExifFNumber]), n > 0 {
            exposure.append(("Aperture", "ƒ/\(Self.trim(n))"))
        }
        if let t = Self.double(exif[kCGImagePropertyExifExposureTime]), t > 0 {
            exposure.append(("Shutter", t < 1 ? "1/\(Int((1 / t).rounded())) s" : "\(Self.trim(t)) s"))
        }
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Any])?.first.flatMap(Self.double) {
            exposure.append(("ISO", "\(Int(iso))"))
        }
        if let ev = Self.double(exif[kCGImagePropertyExifExposureBiasValue]), abs(ev) > 0.01 {
            exposure.append(("Exposure comp.", String(format: "%+.1f EV", ev)))
        }
        if let v = exif[kCGImagePropertyExifExposureProgram] as? Int, let s = Self.programs[v] {
            exposure.append(("Mode", s))
        }
        if let v = exif[kCGImagePropertyExifMeteringMode] as? Int, let s = Self.metering[v] {
            exposure.append(("Metering", s))
        }
        if let v = exif[kCGImagePropertyExifFlash] as? Int {
            exposure.append(("Flash", v & 1 == 1 ? "Fired" : "Off"))
        }
        if let v = exif[kCGImagePropertyExifWhiteBalance] as? Int {
            exposure.append(("White balance", v == 0 ? "Auto" : "Manual"))
        }

        // File
        if let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
            file.append(("Taken", Self.formatExifDate(taken, offset: offset)))
        }
        if let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int {
            let mp = Double(w * h) / 1_000_000
            file.append(("Dimensions", "\(w) × \(h) (\(String(format: "%.1f", mp)) MP)"))
        }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        if let size = values?.fileSize {
            file.append(("File size", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))
        }
        if let type = values?.contentType {
            file.append(("Format", type.localizedDescription ?? type.preferredFilenameExtension?.uppercased() ?? type.identifier))
        }
        if let profile = p[kCGImagePropertyProfileName] as? String {
            file.append(("Color profile", profile))
        }

        // Location
        if let lat = Self.double(gps[kCGImagePropertyGPSLatitude]), let lon = Self.double(gps[kCGImagePropertyGPSLongitude]) {
            let la = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -lat : lat
            let lo = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -lon : lon
            coordinate = (la, lo)
            location.append(("Coordinates", String(format: "%.5f, %.5f", la, lo)))
            if let alt = Self.double(gps[kCGImagePropertyGPSAltitude]) {
                let below = (gps[kCGImagePropertyGPSAltitudeRef] as? Int) == 1
                location.append(("Altitude", "\(Int((below ? -alt : alt).rounded())) m"))
            }
        }
    }

    var mapsURL: URL? {
        coordinate.flatMap { URL(string: "maps://?ll=\($0.latitude),\($0.longitude)&q=\($0.latitude),\($0.longitude)") }
    }

    private static let programs = [1: "Manual", 2: "Program", 3: "Aperture priority", 4: "Shutter priority",
                                   5: "Creative", 6: "Action", 7: "Portrait", 8: "Landscape"]
    private static let metering = [1: "Average", 2: "Center-weighted", 3: "Spot", 4: "Multi-spot",
                                   5: "Multi-segment", 6: "Partial"]

    private static func double(_ v: Any?) -> Double? {
        switch v {
        case let d as Double: d
        case let n as NSNumber: n.doubleValue
        case let i as Int: Double(i)
        default: nil
        }
    }

    /// 50.0 → "50", 1.8 → "1.8", 0.333 → "0.3"
    private static func trim(_ d: Double) -> String {
        d == d.rounded() ? "\(Int(d))" : String(format: "%.1f", d)
    }

    private static func formatExifDate(_ s: String, offset: String?) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = offset != nil ? "yyyy:MM:dd HH:mm:ssZZZZZ" : "yyyy:MM:dd HH:mm:ss"
        guard let d = f.date(from: s + (offset ?? "")) ?? { f.dateFormat = "yyyy:MM:dd HH:mm:ss"; return f.date(from: s) }()
        else { return s }
        // Show the time as recorded by the camera, not converted to this Mac's time zone.
        let out = DateFormatter()
        out.dateStyle = .medium
        out.timeStyle = .short
        if let offset, let tz = TimeZone(secondsFromGMT: Self.seconds(offset)) { out.timeZone = tz }
        return out.string(from: d) + (offset.map { " (UTC\($0))" } ?? "")
    }

    private static func seconds(_ offset: String) -> Int {
        let sign = offset.hasPrefix("-") ? -1 : 1
        let parts = offset.dropFirst().split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return 0 }
        return sign * (parts[0] * 3600 + parts[1] * 60)
    }
}
