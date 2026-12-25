import Foundation

/// Markdown as a Word document. AppKit's own OOXML export drops headings, lists and tables, so the parts are written here:
/// real heading styles, numbered and bulleted lists, and tables whose heading row repeats on each page.
enum DOCXWriter {
    static func data(markdown: String, paper: PaperSize) -> Data { data(blocks: MarkdownBlock.parse(markdown), pictures: [:], paper: paper) }

    /// `pictures`: what stands for an artifact, by the place of its block.
    static func data(blocks: [MarkdownBlock], pictures: [Int: [DocumentPicture]], paper: PaperSize) -> Data {
        var body = ""
        // One numbering instance per unbroken count; a new one where the numbers jump.
        var starts: [(level: Int, number: Int)] = []
        var numbers = ListNumbers()
        var counting: [Int: (id: Int, shown: Int)] = [:]
        var links: [URL] = [], media: [Data] = []
        for (place, block) in blocks.enumerated() {
            if case .list = block {} else { numbers.reset(); counting = [:] }
            switch block {
            case .paragraph(let text): body += paragraph(text, links: &links)
            case .heading(let level, let text): body += paragraph(text, style: "Heading\(min(level, 3))", links: &links)
            case .list(let items, let ordered):
                for item in items {
                    let level = min(item.indent, 2)
                    if let check = item.check {
                        body += paragraph((check.done ? "☑ " : "☐ ") + item.text, style: "ListParagraph",
                                          extra: "<w:ind w:left=\"\(360 * (level + 1))\" w:hanging=\"360\"/>", links: &links)
                        continue
                    }
                    var id = 1
                    if ordered {
                        let shown = numbers.next(item)
                        if let current = counting[level], current.shown + 1 == shown { id = current.id }
                        else { starts.append((level, shown)); id = 1 + starts.count }
                        counting = counting.filter { $0.key < level }
                        counting[level] = (id, shown)
                    }
                    body += paragraph(item.text, style: "ListParagraph",
                                      extra: "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(id)\"/></w:numPr>", links: &links)
                }
            case .quote(let text): body += paragraph(text, style: "Quote", links: &links)
            case .code(let code): body += "<w:p><w:pPr><w:pStyle w:val=\"Code\"/></w:pPr>\(run(code, font: "Menlo"))</w:p>"
            case .artifact where pictures[place]?.isEmpty == false:
                for picture in pictures[place]! {
                    media.append(picture.png)
                    // A line's own height is added to it: a little less than the page.
                    body += self.picture(picture, number: media.count, size: picture.size(textWidth: paper.textWidth, pageHeight: paper.height - paper.margins.top - paper.margins.bottom - 24))
                }
            case .artifact(let artifact) where artifact.kind == .draft: body += "<w:p><w:pPr><w:pStyle w:val=\"Draft\"/></w:pPr>\(run(artifact.source))</w:p>"
            case .artifact(let artifact): body += "<w:p><w:pPr><w:pStyle w:val=\"Code\"/></w:pPr>\(run(artifact.source, font: "Menlo"))</w:p>"
            case .table(let header, let rows): body += table(header, rows, width: paper.textWidth, links: &links)
            case .rule: body += "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"BBBBBB\"/></w:pBdr></w:pPr></w:p>"
            }
        }
        func twips(_ points: Double) -> Int { Int((points * 20).rounded()) }
        let m = paper.margins
        let section = "<w:sectPr><w:pgSz w:w=\"\(twips(paper.width))\" w:h=\"\(twips(paper.height))\"/>"
            + "<w:pgMar w:top=\"\(twips(m.top))\" w:right=\"\(twips(m.right))\" w:bottom=\"\(twips(m.bottom))\" w:left=\"\(twips(m.left))\" w:header=\"708\" w:footer=\"708\" w:gutter=\"0\"/></w:sectPr>"
        let document = prolog + "<w:document xmlns:w=\"\(w)\" xmlns:r=\"\(officeRels)\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"\(drawing)/main\" xmlns:pic=\"\(drawing)/picture\"><w:body>\(body)\(section)</w:body></w:document>"

        let relations = prolog + "<Relationships xmlns=\"\(packageRels)\">"
            + "<Relationship Id=\"rId1\" Type=\"\(officeRels)/styles\" Target=\"styles.xml\"/>"
            + "<Relationship Id=\"rId2\" Type=\"\(officeRels)/numbering\" Target=\"numbering.xml\"/>"
            + links.enumerated().map { "<Relationship Id=\"rLink\($0.offset)\" Type=\"\(officeRels)/hyperlink\" Target=\"\(ZipWriter.escape($0.element.absoluteString))\" TargetMode=\"External\"/>" }.joined()
            + media.indices.map { "<Relationship Id=\"rImage\($0 + 1)\" Type=\"\(officeRels)/image\" Target=\"media/image\($0 + 1).png\"/>" }.joined()
            + "</Relationships>"
        let types = prolog + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + (media.isEmpty ? "" : "<Default Extension=\"png\" ContentType=\"image/png\"/>")
            + "<Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/>"
            + "<Override PartName=\"/word/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml\"/>"
            + "<Override PartName=\"/word/numbering.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml\"/></Types>"
        let rootRelations = prolog + "<Relationships xmlns=\"\(packageRels)\"><Relationship Id=\"rId1\" Type=\"\(officeRels)/officeDocument\" Target=\"word/document.xml\"/></Relationships>"
        return ZipWriter.archive([
            ("[Content_Types].xml", Data(types.utf8)), ("_rels/.rels", Data(rootRelations.utf8)),
            ("word/document.xml", Data(document.utf8)), ("word/styles.xml", Data(styles.utf8)),
            ("word/numbering.xml", Data(numbering(starts).utf8)), ("word/_rels/document.xml.rels", Data(relations.utf8)),
        ] + media.enumerated().map { ("word/media/image\($0.offset + 1).png", $0.element) })
    }

    /// A paragraph with one picture that is part of the file.
    private static func picture(_ picture: DocumentPicture, number: Int, size: (width: Double, height: Double)) -> String {
        let extent = "cx=\"\(Int(size.width * 12_700))\" cy=\"\(Int(size.height * 12_700))\"", name = "id=\"\(number)\" name=\"Picture \(number)\""
        return "<w:p><w:pPr><w:spacing w:before=\"120\" w:after=\"120\" w:line=\"240\" w:lineRule=\"auto\"/></w:pPr><w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent \(extent)/>"
            + "<wp:docPr \(name) descr=\"\(ZipWriter.escape(picture.alt))\"/><a:graphic><a:graphicData uri=\"\(drawing)/picture\"><pic:pic>"
            + "<pic:nvPicPr><pic:cNvPr \(name)/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed=\"rImage\(number)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>"
            + "<pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext \(extent)/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>"
    }

    private static let prolog = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    private static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let officeRels = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let drawing = "http://schemas.openxmlformats.org/drawingml/2006"
    private static let packageRels = "http://schemas.openxmlformats.org/package/2006/relationships"

    /// One run; line breaks become `<w:br/>`.
    private static func run(_ text: String, properties: String = "", font: String? = nil) -> String {
        let fonts = font.map { "<w:rFonts w:ascii=\"\($0)\" w:hAnsi=\"\($0)\" w:cs=\"\($0)\"/>" } ?? ""
        let rPr = fonts + properties
        let parts = text.components(separatedBy: "\n").map { line in
            line.components(separatedBy: "\t").map { "<w:t xml:space=\"preserve\">\(ZipWriter.escape($0))</w:t>" }.joined(separator: "<w:tab/>")
        }
        return "<w:r>" + (rPr.isEmpty ? "" : "<w:rPr>\(rPr)</w:rPr>") + parts.joined(separator: "<w:br/>") + "</w:r>"
    }

    private static func runs(_ markdown: String, bold: Bool = false, links: inout [URL]) -> String {
        InlineText.runs(markdown).map { piece in
            var properties = ""
            if piece.bold || bold { properties += "<w:b/>" }
            if piece.italic { properties += "<w:i/>" }
            if piece.link != nil { properties += "<w:color w:val=\"0B57D0\"/><w:u w:val=\"single\"/>" }
            let text = run(piece.text, properties: properties, font: piece.code ? "Menlo" : nil)
            guard let link = piece.link else { return text }
            links.append(link)
            return "<w:hyperlink r:id=\"rLink\(links.count - 1)\">\(text)</w:hyperlink>"
        }.joined()
    }

    private static func paragraph(_ text: String, style: String? = nil, extra: String = "", links: inout [URL]) -> String {
        let properties = (style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? "") + extra
        return "<w:p>" + (properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>") + runs(text, links: &links) + "</w:p>"
    }

    private static func table(_ header: [String], _ rows: [[String]], width: Double, links: inout [URL]) -> String {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        guard columns > 0 else { return "" }
        let widths = ColumnWidths.fit(header: header, rows: rows, columns: columns, total: width * 20) { Double($0.count) * 110 + 240 }.map { Int($0) }
        let numeric = (0..<columns).map { c in ColumnWidths.isNumberColumn(rows, c) }
        func row(_ cells: [String], head: Bool) -> String {
            "<w:tr>" + (head ? "<w:trPr><w:cantSplit/><w:tblHeader/></w:trPr>" : "<w:trPr><w:cantSplit/></w:trPr>") + (0..<columns).map { c in
                let value = c < cells.count ? cells[c] : ""
                let alignment = numeric[c] ? "<w:jc w:val=\"right\"/>" : ""
                return "<w:tc><w:tcPr><w:tcW w:w=\"\(widths[c])\" w:type=\"dxa\"/>" + (head ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F2F2F2\"/>" : "")
                    + "</w:tcPr><w:p><w:pPr><w:pStyle w:val=\"TableText\"/>\(alignment)</w:pPr>" + runs(value, bold: head, links: &links) + "</w:p></w:tc>"
            }.joined() + "</w:tr>"
        }
        let border = ["top", "bottom", "insideH"].map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\"/>" }.joined()
        var xml = "<w:tbl><w:tblPr><w:tblW w:w=\"\(widths.reduce(0, +))\" w:type=\"dxa\"/><w:tblBorders>\(border)</w:tblBorders><w:tblLayout w:type=\"fixed\"/></w:tblPr>"
        xml += "<w:tblGrid>" + widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined() + "</w:tblGrid>"
        if !header.isEmpty { xml += row(header, head: true) }
        xml += rows.map { row($0, head: false) }.joined()
        // Word needs a paragraph between a table and what follows.
        return xml + "</w:tbl><w:p/>"
    }

    private static var styles: String {
        func style(_ id: String, _ name: String, _ pPr: String, _ rPr: String) -> String {
            "<w:style w:type=\"paragraph\" w:styleId=\"\(id)\"\(id == "Normal" ? " w:default=\"1\"" : "")><w:name w:val=\"\(name)\"/>"
                + (id == "Normal" ? "" : "<w:basedOn w:val=\"Normal\"/><w:next w:val=\"Normal\"/>") + "<w:pPr>\(pPr)</w:pPr><w:rPr>\(rPr)</w:rPr></w:style>"
        }
        func heading(_ level: Int, _ size: Int) -> String {
            style("Heading\(level)", "heading \(level)", "<w:keepNext/><w:spacing w:before=\"240\" w:after=\"100\"/><w:outlineLvl w:val=\"\(level - 1)\"/>",
                  "<w:b/><w:sz w:val=\"\(size)\"/>")
        }
        return prolog + "<w:styles xmlns:w=\"\(w)\">"
            + "<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=\"Helvetica Neue\" w:hAnsi=\"Helvetica Neue\" w:eastAsia=\"Helvetica Neue\" w:cs=\"Helvetica Neue\"/><w:sz w:val=\"21\"/></w:rPr></w:rPrDefault></w:docDefaults>"
            + style("Normal", "Normal", "<w:spacing w:after=\"140\" w:line=\"264\" w:lineRule=\"auto\"/>", "")
            + heading(1, 32) + heading(2, 26) + heading(3, 22)
            + style("ListParagraph", "List Paragraph", "<w:spacing w:after=\"60\"/>", "")
            + style("Quote", "Quote", "<w:ind w:left=\"360\"/>", "<w:color w:val=\"555555\"/>")
            + style("Draft", "Draft", "<w:pBdr><w:left w:val=\"single\" w:sz=\"12\" w:space=\"8\" w:color=\"BFBFBF\"/></w:pBdr><w:ind w:left=\"240\"/>", "")
            + style("Code", "Code", "<w:spacing w:after=\"140\" w:line=\"240\" w:lineRule=\"auto\"/>", "<w:sz w:val=\"18\"/>")
            + style("TableText", "Table Text", "<w:spacing w:before=\"40\" w:after=\"40\"/>", "<w:sz w:val=\"19\"/>")
            + "</w:styles>"
    }

    private static func numbering(_ starts: [(level: Int, number: Int)]) -> String {
        func abstract(_ id: Int, _ format: (Int) -> (String, String)) -> String {
            "<w:abstractNum w:abstractNumId=\"\(id)\">" + (0..<3).map { level in
                let (kind, text) = format(level)
                return "<w:lvl w:ilvl=\"\(level)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(kind)\"/><w:lvlText w:val=\"\(text)\"/><w:lvlJc w:val=\"left\"/>"
                    + "<w:pPr><w:ind w:left=\"\(360 * (level + 1))\" w:hanging=\"360\"/></w:pPr></w:lvl>"
            }.joined() + "</w:abstractNum>"
        }
        var xml = prolog + "<w:numbering xmlns:w=\"\(w)\">"
        xml += abstract(0) { ("bullet", ["•", "–", "•"][$0]) }
        xml += abstract(1) { (["decimal", "lowerLetter", "lowerRoman"][$0], "%\($0 + 1).") }
        xml += "<w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num>"
        for (index, start) in starts.enumerated() {
            xml += "<w:num w:numId=\"\(index + 2)\"><w:abstractNumId w:val=\"1\"/><w:lvlOverride w:ilvl=\"\(start.level)\"><w:startOverride w:val=\"\(start.number)\"/></w:lvlOverride></w:num>"
        }
        return xml + "</w:numbering>"
    }
}
