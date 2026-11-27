import CoreGraphics
import Foundation

/// Reads Picasa's per-folder .picasa.ini files.
///
/// Relevant keys per file section: star=yes, caption=, keywords=a,b,
/// faces=rect64(hex),contactid;..., albums=token,..., rotate=rotate(n).
/// [Contacts2] maps contact ids to names; [.album:token] sections name albums.
enum Picasa {
    static let iniNames = [".picasa.ini", "Picasa.ini", "picasa.ini"]
    private static let unknownContact = "ffffffffffffffff"

    /// Names from Picasa's global contacts database, if Picasa was installed on this Mac.
    static let globalContacts: [String: String] = {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Picasa3/contacts/contacts.xml")
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let delegate = ContactsParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.contacts
    }()

    static func iniURLs(in folder: URL) -> [URL] {
        let fm = FileManager.default
        var seen = Set<String>()
        return iniNames.map { folder.appendingPathComponent($0) }.filter { url in
            guard fm.fileExists(atPath: url.path) else { return false }
            // On a case-insensitive volume, Picasa.ini and picasa.ini are the same file.
            let id = (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier)
                .map { "\($0)" } ?? url.path
            return seen.insert(id).inserted
        }
    }

    /// Entries for every file mentioned in the folder's ini file(s), keyed by lowercased file name.
    static func load(folder: URL) -> [String: PicasaEntry] {
        var sections: [String: [String: String]] = [:]
        var order: [String] = []
        for url in iniURLs(in: folder) {
            for (name, values) in parseIni(url) {
                if sections[name] == nil { order.append(name) }
                sections[name, default: [:]].merge(values) { old, _ in old }
            }
        }
        guard !sections.isEmpty else { return [:] }

        var contacts = globalContacts
        for (id, value) in sections["Contacts2"] ?? sections["contacts2"] ?? [:] {
            let name = value.split(separator: ";", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            if !name.isEmpty { contacts[id] = name }
        }
        var albumNames: [String: String] = [:]
        for (section, values) in sections where section.hasPrefix(".album:") {
            let token = String(section.dropFirst(".album:".count))
            if let name = values["name"], !name.isEmpty { albumNames[token] = name }
        }

        var result: [String: PicasaEntry] = [:]
        for section in order where !section.hasPrefix(".") && section.lowercased() != "picasa"
            && section.lowercased() != "contacts2" && section.lowercased() != "contacts" {
            let v = sections[section]!
            var e = PicasaEntry()
            e.starred = v["star"]?.lowercased() == "yes"
            if let c = v["caption"], !c.isEmpty { e.caption = c }
            e.keywords = splitList(v["keywords"], separator: ",")
            e.albums = splitList(v["albums"], separator: ",").compactMap { albumNames[$0] }
            e.rotation = parseRotation(v["rotate"])
            e.faces = parseFaces(v["faces"], contacts: contacts)
            if !e.isEmpty { result[section.lowercased()] = e }
        }
        return result
    }

    static func parseIni(_ url: URL) -> [(String, [String: String])] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? ""
        var out: [(String, [String: String])] = []
        var current: String?
        var values: [String: String] = [:]
        func flush() { if let c = current { out.append((c, values)) } }
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("["), line.hasSuffix("]") {
                flush()
                current = String(line.dropFirst().dropLast())
                values = [:]
            } else if let eq = line.firstIndex(of: "="), current != nil {
                let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                values[key] = String(line[line.index(after: eq)...])
            }
        }
        flush()
        return out
    }

    private static func splitList(_ s: String?, separator: Character) -> [String] {
        guard let s else { return [] }
        return s.split(separator: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func parseRotation(_ s: String?) -> Int {
        guard let s, let open = s.firstIndex(of: "("), let close = s.firstIndex(of: ")"),
              let n = Int(s[s.index(after: open)..<close]) else { return 0 }
        return ((n % 4) + 4) % 4
    }

    static func parseFaces(_ s: String?, contacts: [String: String]) -> [Face] {
        splitList(s, separator: ";").compactMap { item in
            let parts = item.split(separator: ",", maxSplits: 1).map(String.init)
            guard parts.count == 2, let rect = parseRect64(parts[0]) else { return nil }
            let id = parts[1].trimmingCharacters(in: .whitespaces)
            guard id != unknownContact, let name = contacts[id] else { return nil }
            return Face(name: name, rect: rect)
        }
    }

    /// rect64(hex): four 16-bit fractions of 65535 — left, top, right, bottom.
    /// Picasa drops leading zeros, so the hex string may be shorter than 16 digits.
    static func parseRect64(_ s: String) -> CGRect? {
        guard s.hasPrefix("rect64("), s.hasSuffix(")") else { return nil }
        let hex = s.dropFirst("rect64(".count).dropLast()
        guard let v = UInt64(hex, radix: 16) else { return nil }
        func part(_ shift: UInt64) -> CGFloat { CGFloat((v >> shift) & 0xFFFF) / 65535 }
        let l = part(48), t = part(32), r = part(16), b = part(0)
        guard r > l, b > t else { return nil }
        return CGRect(x: l, y: t, width: r - l, height: b - t)
    }

    /// Removes `key=` lines from one file's section of the folder's ini file(s).
    /// Used after Picasa's rotation has been baked into the image, so it is not applied twice.
    static func removeKey(_ key: String, forFile fileName: String, in folder: URL) throws {
        for url in iniURLs(in: folder) {
            let data = try Data(contentsOf: url)
            let utf8 = String(data: data, encoding: .utf8)
            guard let text = utf8 ?? String(data: data, encoding: .windowsCP1252) else { continue }
            var inSection = false
            var changed = false
            var lines: [String] = []
            for line in text.components(separatedBy: "\n") {
                let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.hasPrefix("["), t.hasSuffix("]") {
                    inSection = t.dropFirst().dropLast().lowercased() == fileName.lowercased()
                } else if inSection, t.lowercased().hasPrefix(key.lowercased() + "=") {
                    changed = true
                    continue
                }
                lines.append(line)
            }
            if changed {
                let out = lines.joined(separator: "\n")
                guard let outData = out.data(using: utf8 != nil ? .utf8 : .windowsCP1252) else { continue }
                try outData.write(to: url, options: .atomic)
            }
        }
    }
}

private final class ContactsParser: NSObject, XMLParserDelegate {
    var contacts: [String: String] = [:]
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        guard name == "contact", let id = attributes["id"],
              let n = attributes["name"] ?? attributes["display"], !n.isEmpty else { return }
        contacts[id] = n
    }
}
