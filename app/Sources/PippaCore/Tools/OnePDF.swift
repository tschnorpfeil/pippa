import Foundation
import UniformTypeIdentifiers

/// When "Make one PDF" is offered.
public enum OnePDF {
    /// Everything attached is a photo or a PDF, and there is something to make: one PDF alone already is one.
    public static func isOffered(for files: [URL]) -> Bool {
        let types = files.map { UTType(filenameExtension: $0.pathExtension.lowercased()) }
        guard !types.isEmpty, types.allSatisfy({ $0?.conforms(to: .image) == true || $0?.conforms(to: .pdf) == true }) else { return false }
        return types.count > 1 || types[0]?.conforms(to: .pdf) != true
    }
}
