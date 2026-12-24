import AppKit

/// The plain text of a word processing document, read by AppKit.
enum NSAttributedStringReader {
    static func string(_ url: URL) throws -> String {
        let types: [String: NSAttributedString.DocumentType] = ["docx": .officeOpenXML, "doc": .docFormat, "rtf": .rtf, "odt": .openDocument]
        guard let type = types[url.pathExtension.lowercased()] else { throw CocoaError(.fileReadUnsupportedScheme) }
        return try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil).string
    }
}
