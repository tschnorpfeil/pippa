import AppKit
import ImageIO

/// A finished picture for a document: a chart or drawing from an answer. A tall one comes as several, one below the other.
public struct DocumentPicture: Equatable, Sendable {
    public var png: Data
    /// Its size on screen, in points; a document scales it to the width of its text.
    public var width: Double, height: Double
    /// What it shows, for people who cannot see it.
    public var alt: String

    public init(png: Data, width: Double, height: Double, alt: String) {
        self.png = png; self.width = width; self.height = height; self.alt = alt
    }

    var image: CGImage? {
        CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// As wide as the text, or as much of it as one page is high.
    func size(textWidth: Double, pageHeight: Double) -> (width: Double, height: Double) {
        guard width > 0, height > 0 else { return (0, 0) }
        let scale = min(textWidth / width, pageHeight / height)
        return (width * scale, height * scale)
    }
}

extension DocumentExport {
    /// An answer as a document. `pictures`: what stands for a chart or drawing, by the place of its block; one without a
    /// picture is printed as its own text, so nothing is silently missing.
    public static func data(blocks: [MarkdownBlock], pictures: [Int: [DocumentPicture]], format: DocumentFormat, title: String? = nil,
                            paper: PaperSize = .of()) throws -> Data {
        guard !blocks.isEmpty else { throw Failure.empty }
        switch format {
        case .pdf: return try PDFWriter.data(blocks: blocks, pictures: pictures, paper: paper, title: title)
        case .docx: return DOCXWriter.data(blocks: blocks, pictures: pictures, paper: paper)
        case .rtf, .csv, .xlsx: throw Failure.noTable
        }
    }

    /// The same as one picture (PNG), on a sheet as long as it takes. `nil`: too long for a picture.
    public static func picture(blocks: [MarkdownBlock], pictures: [Int: [DocumentPicture]], scale: Double = 2) throws -> Data? {
        guard !blocks.isEmpty else { throw Failure.empty }
        var paper = PaperSize.a4
        paper.margins = .init(top: 36, left: 40, bottom: 36, right: 40)
        let data = try PDFWriter.data(blocks: blocks, pictures: pictures, paper: paper, title: nil, onePage: true)
        guard let page = CGDataProvider(data: data as CFData).flatMap({ CGPDFDocument($0) })?.page(at: 1) else { throw Failure.notWritten }
        let box = page.getBoxRect(.mediaBox)
        guard box.height <= 12_000 else { return nil }
        guard let context = CGContext(data: nil, width: Int(box.width * scale), height: Int(box.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        context.drawPDFPage(page)
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}
