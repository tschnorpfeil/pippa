import CoreGraphics
import Foundation
import PDFKit
import PippaCore
import Vision

/// Text recognition (PippaCore/DocumentOCR.swift): tables as Markdown without invented cells, fallback to the classic
/// request, scanned PDF pages recognized once per session. Speed only with PIPPA_PERF=1.
func runOCRChecks() async {
    typealias Cell = DocumentOCR.TableCell

    check("OCR table: cells as Markdown, missing and spanned cells stay empty, | is escaped") {
        let cells = [Cell(row: 0, column: 0, text: "Leistung"), Cell(row: 0, column: 1, text: "Betrag"), Cell(row: 0, column: 2, text: "Notiz"),
                     Cell(row: 1, column: 0, text: "Wände streichen"), Cell(row: 1, column: 1, text: "630,00 €"),
                     Cell(row: 2, column: 0, text: "Decke\nspachteln"), Cell(row: 2, column: 2, text: "a|b")]
        return DocumentOCR.markdownTable(cells) == """
            | Leistung | Betrag | Notiz |
            | --- | --- | --- |
            | Wände streichen | 630,00 € |  |
            | Decke spachteln |  | a\\|b |
            """
    }
    check("OCR table: below 2 × 2 or without text no table (stays running text)") {
        DocumentOCR.markdownTable([Cell(row: 0, column: 0, text: "a"), Cell(row: 1, column: 0, text: "b")]) == nil
            && DocumentOCR.markdownTable([Cell(row: 0, column: 0, text: ""), Cell(row: 1, column: 1, text: " ")]) == nil
            && DocumentOCR.markdownTable([]) == nil
    }
    check("OCR layout: table sits between the lines above and below, its lines not duplicated") {
        let lines: [(box: CGRect, text: String)] = [
            (CGRect(x: 0.1, y: 0.90, width: 0.3, height: 0.02), "Rechnung 2026-0815"),
            (CGRect(x: 0.1, y: 0.60, width: 0.2, height: 0.02), "Leistung"),     // inside the table
            (CGRect(x: 0.6, y: 0.10, width: 0.3, height: 0.02), "1.739,42 €"),
            (CGRect(x: 0.1, y: 0.10, width: 0.3, height: 0.02), "Gesamtbetrag"),
        ]
        let table = (box: CGRect(x: 0.05, y: 0.4, width: 0.9, height: 0.3), markdown: "| Leistung | Betrag |\n| --- | --- |\n| Wände | 630,00 € |")
        return DocumentOCR.layout(lines: lines, tables: [table]) == """
            Rechnung 2026-0815

            | Leistung | Betrag |
            | --- | --- |
            | Wände | 630,00 € |

            Gesamtbetrag 1.739,42 €
            """
    }

    check("OCR: a failed recognition is tried again, then with the fast model; a cancelled one is not") {
        func run(_ level: VNRequestTextRecognitionLevel, failing: Int, cancelled: Bool = false) -> [VNRequestTextRecognitionLevel] {
            var tried: [VNRequestTextRecognitionLevel] = []
            DocumentOCR.attempts(level) { next in
                tried.append(next)
                if cancelled { throw NSError(domain: VNErrorDomain, code: VNErrorCode.requestCancelled.rawValue) }
                if tried.count <= failing { throw NSError(domain: "TextRecognition.CRImageReaderError", code: 13) }
            }
            return tried
        }
        return run(.accurate, failing: 0) == [.accurate] && run(.accurate, failing: 1) == [.accurate, .accurate]
            && run(.accurate, failing: 9) == [.accurate, .accurate, .fast] && run(.fast, failing: 9) == [.fast, .fast]
            && run(.accurate, failing: 9, cancelled: true) == [.accurate]
    }

    let image = ToolFixtures.textImage(["Summe 23,45 EUR", "Fällig 06.11.2026"], width: 1200, height: 900)
    check("OCR: accurate recognition reads amount, date and umlaut (default path)") {
        guard let image else { return false }
        let page = DocumentOCR.recognize(image, engine: .accurate)
        return page.engine == .accurate && ocrContains(page.text, ["23,45", "06.11.2026", "Fällig"])
    }
    check("OCR check tolerance: strict on a real Mac; on the CI VM only a space before a dot and missing umlauts") {
        let ci = ["GITHUB_ACTIONS": "true"]
        return ocrContains("Fällig 06.11.2026", ["Fällig", "06.11.2026"], environment: [:])
            && !ocrContains("Fallig 06.11 .2026", ["Fällig", "06.11.2026"], environment: [:])
            && ocrContains("Fallig 06.11 .2026", ["Fällig", "06.11.2026"], environment: ci)
            && !ocrContains("Fallig 06.12.2026", ["Fällig", "06.11.2026"], environment: ci)
            && !ocrContains("Summe 23 45", ["23,45"], environment: ci)
    }
    // Vision may give the document request no answer in time (seen for minutes with the display off); then the classic one
    // has to read the page. Which of them did is printed, so a document request that never works stays visible.
    check("OCR: document recognition reads the same words, or the classic request does in its place") {
        guard let image else { return false }
        let page = DocumentOCR.recognize(image, engine: .documents)
        if page.engine != .documents { print("    no answer from document recognition; read by: \(page.engine.rawValue)") }
        return page.text.contains("23,45") && page.text.contains("06.11.2026")
    }
    check("OCR: image without readable content under document recognition returns empty text instead of an error") {
        guard let blank = ToolFixtures.textImage([], width: 8, height: 8) else { return false }
        return DocumentOCR.recognize(blank, engine: .documents).text.isEmpty
    }

    await checkAsync("OCR: scanned PDF is recognized only once per session; changed file anew") {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-ocr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let scan = folder.appendingPathComponent("Scan.pdf")
        func write(_ marker: String) -> Bool {
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            guard let ctx = CGContext(scan as CFURL, mediaBox: &box, nil) else { return false }
            for page in 1...3 {
                ctx.beginPDFPage(nil)
                if let image = ToolFixtures.textImage(["Mietvertrag Seite \(page)", "Kaution \(marker) Euro"], width: 900, height: 1200) { ctx.draw(image, in: box) }
                ctx.endPDFPage()
            }
            ctx.closePDF()
            return true
        }
        guard write("1200") else { return false }
        let pages = LockedBox<[Int]>([])
        var options = TextReader.Options(maxPages: 12, ocr: true)
        options.onRecognize = { page, _ in pages.mutate { $0.append(page) } }
        let first = TextReader.read(scan, options: options)
        let firstPages = pages.value
        let again = TextReader.read(scan, options: options)
        guard write("1350") else { return false }
        let changed = TextReader.read(scan, options: options)
        return firstPages == [1, 2, 3] && pages.value == [1, 2, 3, 1, 2, 3]
            && first.usedOCR && again.usedOCR && again.pages == first.pages
            && first.pages.enumerated().allSatisfy { $0.element.contains("Seite \($0.offset + 1)") }
            && first.fullText.contains("1200") && changed.fullText.contains("1350") && !changed.fullText.contains("1200")
    }

    // Only on request (PIPPA_PERF=1, not in CI): read 5 scanned pages; target first line ≤ 3 s, whole page ≤ 2 s.
    if ProcessInfo.processInfo.environment["PIPPA_PERF"] == "1" {
        await checkAsync("OCR speed: read 5 scanned pages (300 dpi)") {
            let scan = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-ocr-perf-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: scan) }
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            guard let ctx = CGContext(scan as CFURL, mediaBox: &box, nil) else { return false }
            for page in 1...5 {
                ctx.beginPDFPage(nil)
                let lines = (1...6).map { "Zeile \($0) auf Seite \(page): Nachzahlung 286,34 EUR bis 14.11.2026, Größe ß" }
                if let image = ToolFixtures.textImage(lines, width: 2480, height: 3508) { ctx.draw(image, in: box) }
                ctx.endPDFPage()
            }
            ctx.closePDF()
            var load = [Double](repeating: 0, count: 3)
            getloadavg(&load, 3)
            let started = Date()
            let doc = TextReader.read(scan, options: TextReader.Options(maxPages: 12, ocr: true))
            let seconds = Date().timeIntervalSince(started)
            print(String(format: "  5 pages: %.2f s (%.2f s/page, load %.1f, engine %@)", seconds, seconds / 5, load[0], DocumentOCR.preferred.rawValue))
            return doc.pages.count == 5 && doc.usedOCR && seconds / 5 <= 2
        }
    }
}

/// Recognized text contains every expected word. Strict on a real Mac. On GitHub's virtual Macs (no Apple Neural Engine
/// scaler, "IOServiceMatching failed for AppleM2ScalerParavirtDriver") Vision reads the same image slightly differently
/// since the runner update of 9 Oct 2026, measured on unchanged main: "06.11 .2026" and "Fallig". There, and only there, a
/// space before a dot and missing diacritics are tolerated; digits and words must still be there. The text is printed
/// when it does not match, so a real regression stays visible.
func ocrContains(_ text: String, _ expected: [String], environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
    if expected.allSatisfy(text.contains) { return true }
    guard environment["GITHUB_ACTIONS"] == "true" else {
        print("    recognized: \(text.replacingOccurrences(of: "\n", with: " | "))")
        return false
    }
    func loose(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+\."#, with: ".", options: .regularExpression)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }
    let ok = expected.allSatisfy { loose(text).contains(loose($0)) }
    print("    recognized on the virtual CI Mac (\(ok ? "accepted with its known quirks" : "does not match")): \(text.replacingOccurrences(of: "\n", with: " | "))")
    return ok
}

