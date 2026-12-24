import Foundation
import UniformTypeIdentifiers

/// Files from web pages. The name comes from the page or its server, so it is cleaned before anyone reads it, shown
/// before anything is saved, and never decides where the file goes. The file keeps macOS's quarantine mark, which makes
/// macOS check it when the person opens it; Pippa never opens one herself.
public enum BrowserDownloads {
    public enum Failure: Error, Equatable { case protected, notMarked, notSaved }

    /// One plain file name: no folders, no hidden or control characters, nothing that turns the text around ("exe.pdf"),
    /// no long gap before the real ending, never hidden in the Finder.
    public static func fileName(_ suggested: String?, fallback: String) -> String {
        func clean(_ raw: String) -> String {
            let last = raw.split(whereSeparator: { "/\\".contains($0) }).last.map(String.init) ?? ""
            let turning: Set<UInt32> = [0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2060, 0x2066, 0x2067, 0x2068, 0x2069, 0x061C, 0xFEFF]
            let kept = last.unicodeScalars.filter { $0.value >= 32 && !(0x7F...0x9F).contains($0.value) && !turning.contains($0.value) }
            var text = String(String.UnicodeScalarView(kept)).replacingOccurrences(of: ":", with: "-")
            text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            text = text.replacingOccurrences(of: " +\\.", with: ".", options: .regularExpression)
            return text.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        }
        var name = clean(suggested ?? "")
        if name.isEmpty { name = clean(fallback) }
        if name.isEmpty { name = "Download" }
        var base = (name as NSString).deletingPathExtension
        let ext = String((name as NSString).pathExtension.prefix(20))
        while base.count > 100 || base.utf8.count > 180 { base.removeLast() }
        base = base.trimmingCharacters(in: .whitespaces)
        return ext.isEmpty ? base : base + "." + ext
    }

    /// Something that can run or install: the question says so.
    public static func isProgram(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        let known: Set<String> = ["app", "pkg", "mpkg", "dmg", "iso", "command", "tool", "terminal", "workflow", "action", "scpt", "scptd", "applescript",
                                  "sh", "zsh", "bash", "csh", "py", "rb", "pl", "js", "jse", "jar", "jnlp", "exe", "msi", "bat", "cmd", "com", "scr", "ps1", "vbs",
                                  "mobileconfig", "configprofile", "prefpane", "kext", "webloc", "inetloc", "fileloc", "url", "dylib", "bundle", "plugin", "xip"]
        if known.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return [UTType.executable, .application, .script, .diskImage, .bundle].contains { type.conforms(to: $0) }
    }

    /// Moves a finished download into `folder` under a free name. Marked first: a file that cannot carry the mark is not
    /// kept. Never overwrites, and never ends up in a protected folder, also not through a link in place of the folder.
    public static func keep(_ file: URL, as name: String, in folder: URL, from page: URL?, protected: ProtectedPaths = .app()) throws -> URL {
        let manager = FileManager.default
        do {
            let target = try authorized(folder, protected)
            try mark(file, from: page)
            let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
            for n in 1...500 {
                let candidate = target.appendingPathComponent(n == 1 ? name : "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
                guard candidate.deletingLastPathComponent().standardizedFileURL == target.standardizedFileURL else { throw Failure.notSaved }
                do { try manager.moveItem(at: file, to: candidate) }
                catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
                guard isMarked(candidate) else { try? manager.removeItem(at: candidate); throw Failure.notMarked }
                return candidate
            }
            throw Failure.notSaved
        } catch {
            try? manager.removeItem(at: file)
            throw error
        }
    }

    /// Asked before the question, too: nobody is asked about a file that has nowhere to go.
    public static func authorized(_ folder: URL, _ protected: ProtectedPaths = .app()) throws -> URL {
        guard let target = try? protected.authorizedURL(folder) else { throw Failure.protected }
        return target
    }

    static func mark(_ file: URL, from page: URL?) throws {
        var properties: [String: Any] = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
                                         kLSQuarantineAgentNameKey as String: "Pippa"]
        // The site only: an address can carry a sign-in.
        if let page, let host = PippaMCPBrowserTool.normalizedHost(page), let site = URL(string: "https://\(host)/") { properties[kLSQuarantineOriginURLKey as String] = site }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        var file = file
        try file.setResourceValues(values)
        guard isMarked(file) else { throw Failure.notMarked }
    }

    public static func isMarked(_ file: URL) -> Bool { getxattr(file.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0 }

    /// The question before a file is saved.
    public static func prompt(name: String, bytes: Int64?, site: String, folder: String) -> (title: String, message: String) {
        var facts = [L("File: %@", table: "Tools", name)]
        if let bytes, bytes > 0 { facts.append(L("Size: %@", table: "Tools", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))) }
        var message = L("Pippa wants to save a file from %@ in %@.", table: "Tools", site, folder) + "\n\n" + facts.joined(separator: "\n")
        if isProgram(name) { message += "\n\n" + L("This kind of file can start something on your Mac. Only save it if you trust the website.", table: "Tools") }
        return (L("May Pippa save this file?", table: "Tools"), message)
    }
}
