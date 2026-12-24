import AppKit

/// An independent reader for Word files: AppKit's own, not Pippa's writer.
enum NSAttributedStringCheck {
    static func text(_ data: Data) throws -> String {
        try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil).string
    }
}
