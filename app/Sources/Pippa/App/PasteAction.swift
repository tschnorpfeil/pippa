import AppKit
import PippaCore

/// ⌘V: files copied in the Finder and a copied picture become attachments; anything else is pasted by the text field.
@MainActor
enum PasteAction {
    enum Content: Equatable { case files([URL]), picture, text }

    /// A picture counts only without text beside it: Excel copies cells with a picture of them.
    static func content(_ pasteboard: NSPasteboard) -> Content {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return .files(files) }
        let types = pasteboard.types ?? []
        return !types.contains(.string) && (types.contains(.png) || types.contains(.tiff)) ? .picture : .text
    }

    static func menuItem() -> NSMenuItem {
        let paste = #selector(NSText.paste(_:))
        return MenuAction.item(T("Paste", table: "App"), key: "v", modifiers: [.command], validate: { item in
            takesFiles && content(.general) != .text || NSApp.target(forAction: paste, to: nil, from: item) != nil
        }) {
            if takesFiles, attach(from: .general, to: .shared) { return }
            NSApp.sendAction(paste, to: nil, from: nil)
        }
    }

    /// Only where the question is written, and not while an answer runs (the field takes no files then).
    private static var takesFiles: Bool {
        (ChatWindow.shared.isKey || Island.shared.isOpen) && !PaletteModel.shared.isOpen && SidebarModel.shared.renaming == nil && !ChatModel.shared.isAnswering
    }

    /// `false`: nothing to attach; the text field pastes.
    @discardableResult
    static func attach(from pasteboard: NSPasteboard, to chat: ChatModel) -> Bool {
        switch content(pasteboard) {
        case .text: return false
        case .files(let files): chat.attach(files)
        case .picture:
            guard let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) else { return false }
            let name = T("Pasted Picture", table: "Composer") + ".png"
            Task {
                // A TIFF from another app is many times the size of the same picture as PNG.
                let png = await Task.detached(priority: .userInitiated) {
                    data.starts(with: [0x89, 0x50]) ? data : NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) ?? data
                }.value
                await chat.attachLocalPhotoData(png, suggestedName: name)
            }
        }
        chat.composerFocus += 1
        return true
    }
}
