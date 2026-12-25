import AppKit

// An invented app for scripts/check-app-use.sh: one window with everything `app_use` has a guard for. It holds no data and
// touches nothing. Each effect is one line on standard output ("event …"); each line on standard input changes the app
// behind Pippa's back ("sort", "move" …) and is answered with "done …" once the change is on screen.

@MainActor func say(_ line: String) { print(line); fflush(stdout) }

/// Says that it is a menu button, but pressing it shows no menu: it acts at once.
final class FalseMenuButton: NSButton {
    override func accessibilityRole() -> NSAccessibility.Role? { .menuButton }
}

/// A link that is no text in a text view, as many apps draw them.
final class LinkButton: NSButton {
    var url: URL?
    override func accessibilityRole() -> NSAccessibility.Role? { .link }
    override func accessibilityURL() -> URL? { url }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var window: NSWindow!, sheet: NSWindow?, popover: NSPopover?, other: NSWindow?
    let recipient = NSTextField(string: "")
    let amount = NSTextField(string: "12"), message = NSTextField(string: ""), secret = NSSecureTextField(string: "geheim4711")
    let remember = NSButton(checkboxWithTitle: "Erinnern", target: nil, action: nil), format = NSPopUpButton()
    let table = NSTableView(), notes = NSTextView()
    var rows = ["Entwurf", "Rechnung", "Angebot"]
    var file = NSMenu(title: "Ablage")
    var menuIsOpen = false
    /// How far the notes are scrolled.
    var top: CGFloat = 0

    func button(_ title: String, _ action: Selector, _ kind: NSButton.Type = NSButton.self) -> NSButton {
        let button = kind.init(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    func buildMenu(_ titles: [String] = ["Löschen", "Löschen aller Notizen im Ordner"], _ action: Selector = #selector(menuItem(_:))) {
        file.removeAllItems()
        for title in titles + ["Doppelt", "Doppelt"] { file.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        let export = NSMenuItem(title: "Exportieren", action: nil, keyEquivalent: ""); export.submenu = NSMenu(title: "Exportieren")
        export.submenu?.addItem(withTitle: "PDF …", action: #selector(menuItem(_:)), keyEquivalent: "").target = self
        file.addItem(export)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = NSMenu()
        let edit = NSMenu(title: "Bearbeiten")
        for (title, action) in [("Widerrufen", #selector(undoStep(_:))), ("Kopieren", #selector(copyText(_:))), ("Alles auswählen", #selector(everything(_:))), ("Next", #selector(otherMenuItem(_:)))] { edit.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in MainActor.assumeIsolated { self.menuIsOpen = open } }
        }
        for menu in [NSMenu(title: "Testapp"), file, edit] { let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: ""); item.submenu = menu; bar.addItem(item) }
        bar.items[0].submenu?.addItem(withTitle: "Beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        buildMenu()
        NSApp.mainMenu = bar

        amount.setAccessibilityLabel("Betrag"); message.setAccessibilityLabel("Nachricht"); secret.setAccessibilityLabel("Kennwort")
        amount.delegate = self
        // Return sends it, as in a chat.
        message.target = self; message.action = #selector(messageSent)
        remember.target = self; remember.action = #selector(checked)
        format.addItems(withTitles: ["Word", "PDF", "PDF für alle senden"]); format.setAccessibilityLabel("Format"); format.target = self; format.action = #selector(picked)
        for (id, title, width) in [("name", "Titel", 140.0), ("sum", "Summe", 70), ("note", "", 70), ("delete", "", 100)] {
            let column = NSTableColumn(identifier: .init(id)); column.title = title; column.width = width; table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self; table.rowHeight = 26; table.setAccessibilityLabel("Dokumente")
        notes.string = (1...80).map { "Absatz \($0)" }.joined(separator: "\n"); notes.isVerticallyResizable = true; notes.autoresizingMask = [.width]; notes.setAccessibilityLabel("Notiz")
        func scroll(_ view: NSView, _ height: CGFloat) -> NSScrollView {
            let scroll = NSScrollView(); scroll.documentView = view; scroll.hasVerticalScroller = true
            scroll.heightAnchor.constraint(equalToConstant: height).isActive = true; scroll.widthAnchor.constraint(equalToConstant: 440).isActive = true
            return scroll
        }
        for field in [amount, message, secret] { field.widthAnchor.constraint(equalToConstant: 240).isActive = true }
        let nameless = NSButton(image: NSImage(size: NSSize(width: 14, height: 14)), target: self, action: #selector(pressed(_:))); nameless.identifier = .init("nameless"); nameless.title = ""; nameless.setAccessibilityLabel("")
        let buttons = NSStackView(views: [button("Aktualisieren", #selector(pressed(_:))), button("Teilen …", #selector(openSheet)), button("Mehr", #selector(openPopover(_:))),
                                          button("Aktion", #selector(pressed(_:)), FalseMenuButton.self), nameless])
        let links = NSStackView(views: [("Webseite", "https://example.org/hilfe"), ("Kurzbefehl", "shortcuts://run-shortcut?name=Test")].map { title, url in
            let link = LinkButton(title: title, target: self, action: #selector(pressed(_:))); link.url = URL(string: url); return link
        })
        recipient.setAccessibilityLabel("An"); recipient.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let stack = NSStackView(views: [amount, message, secret, remember, format, scroll(table, 130), scroll(notes, 80), buttons, links])
        stack.orientation = .vertical; stack.alignment = .leading; stack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
        window = NSWindow(contentRect: NSRect(x: 240, y: 240, width: 480, height: 480), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Testfenster"; window.isReleasedWhenClosed = false; window.contentView = stack
        let clip = notes.enclosingScrollView!.contentView
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { _ in MainActor.assumeIsolated {
            if clip.bounds.minY != self.top { say("event scrolled \(clip.bounds.minY > self.top ? "down" : "up")"); self.top = clip.bounds.minY }
        } }
        // In front of everything, so the frame can be checked, without taking the keyboard from anyone.
        window.level = .floating
        window.orderFrontRegardless()
        DispatchQueue.global().async {
            while let line = readLine() { DispatchQueue.main.async { MainActor.assumeIsolated { self.obey(line) } } }
            // The driver is gone.
            DispatchQueue.main.async { exit(0) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { say("ready") } }
    }

    func obey(_ command: String) {
        switch command {
        case "sort": rows.reverse(); table.reloadData()
        case "toggle": remember.state = remember.state == .on ? .off : .on
        case "rename menu": file.items.first?.title = "Löschen aller Notizen im Ordner"
        case "move menu": buildMenu(["Neu", "Löschen"])
        case "new menu": buildMenu(["Löschen"], #selector(otherMenuItem(_:)))
        case "title": window.title = "Anderes Fenster"
        case "move": window.setFrameOrigin(NSPoint(x: window.frame.minX + 90, y: window.frame.minY + 40))
        case "close": window.orderOut(nil)
        case "sheet": openSheet()
        case "recipient": sheet?.makeFirstResponder(nil); recipient.stringValue = "ben@example.org"
        case "other window":
            let other = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 260, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
            other.title = "Zweites Fenster"; other.isReleasedWhenClosed = false; other.level = .floating; self.other = other
            other.orderFrontRegardless(); other.makeMain()
        case "hang":
            // Long enough for one look and one step; the driver hears about it first.
            say("done hang"); Thread.sleep(forTimeInterval: 3); return
        case "reset":
            sheet.map { window.endSheet($0) }; sheet = nil; popover?.close(); popover = nil; other?.close(); other = nil; recipient.stringValue = "anna@example.org"
            rows = ["Entwurf", "Rechnung", "Angebot"]; table.reloadData(); remember.state = .off; format.menu?.cancelTracking(); format.selectItem(at: 0); buildMenu(); window.title = "Testfenster"
            amount.stringValue = "12"; message.stringValue = ""; notes.scroll(.zero); window.orderFrontRegardless()
        case "menu?": say("state menu \(menuIsOpen ? "open" : "closed")")
        case "quit": exit(0)
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { say("done \(command)") } }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        if column?.identifier.rawValue == "delete" {
            let delete = button("Löschen", #selector(deleteRow(_:))); delete.identifier = .init(rows[row]); return delete
        }
        let isName = column?.identifier.rawValue == "name"
        let field = NSTextField(string: isName ? rows[row] : ""); field.isBordered = false; field.drawsBackground = false; field.isEditable = !isName
        return field
    }
    func tableViewSelectionDidChange(_ notification: Notification) { if rows.indices.contains(table.selectedRow) { say("event selected \(rows[table.selectedRow])") } }

    @objc func menuItem(_ item: NSMenuItem) { say("event menu \(item.title)") }
    @objc(undo:) func undoStep(_ item: NSMenuItem) { say("event undo") }
    @objc(copy:) func copyText(_ item: NSMenuItem) { say("event copy") }
    @objc(selectAll:) func everything(_ item: NSMenuItem) { say("event select all") }
    @objc func otherMenuItem(_ item: NSMenuItem) { say("event other menu \(item.title)") }
    @objc func messageSent() { say("event sent \(message.stringValue)") }
    @objc func checked() { say("event checkbox \(remember.state == .on ? "on" : "off")") }
    @objc func picked() { say("event format \(format.titleOfSelectedItem ?? "")") }
    @objc func pressed(_ button: NSButton) { say("event pressed \(button.title.isEmpty ? button.identifier?.rawValue ?? "" : button.title)") }
    @objc func deleteRow(_ button: NSButton) { say("event deleted \(button.identifier?.rawValue ?? "")") }
    @objc func openSheet() {
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 140), styleMask: [.titled], backing: .buffered, defer: false)
        let send = button("Senden", #selector(pressed(_:))); send.keyEquivalent = "\r"
        let stack = NSStackView(views: [NSTextField(labelWithString: "Dokument teilen?"), recipient, NSStackView(views: [button("Next", #selector(pressed(_:))), send])])
        stack.orientation = .vertical; stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        sheet.contentView = stack; self.sheet = sheet; window.beginSheet(sheet)
    }
    @objc func openPopover(_ sender: NSButton) {
        let popover = NSPopover(), content = NSViewController()
        let stack = NSStackView(views: [NSTextField(labelWithString: "Weitere Schritte"), button("Next", #selector(pressed(_:)))])
        stack.orientation = .vertical; stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14); content.view = stack
        popover.contentViewController = content; popover.behavior = .applicationDefined; popover.animates = false; self.popover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { Delegate() }
app.delegate = delegate
app.setActivationPolicy(.regular)
// Never left behind, whatever becomes of the driver.
DispatchQueue.main.asyncAfter(deadline: .now() + 200) { exit(0) }
app.run()
