import AppKit
import WebKit

// An invented app for scripts/check-selection.sh: one window with a text, a one-line field, a password field, a text nobody
// can change and a web page, and a second window with a text. It holds no data and touches nothing. Each line on standard input is one command, answered
// with "done <JSON string>" once it is on screen.

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 90)), fixed = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 40))
    let field = NSTextField(string: "One line that could be shorter."), secret = NSSecureTextField(string: "not-a-real-secret")
    let second = NSWindow(contentRect: NSRect(x: 720, y: 200, width: 300, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 460, height: 80))

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = NSMenu(), edit = NSMenu(title: "Edit"), item = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        item.submenu = edit
        bar.addItem(NSMenuItem(title: "Testapp", action: nil, keyEquivalent: ""))
        bar.addItem(item)
        NSApp.mainMenu = bar
        text.allowsUndo = true
        reset()
        fixed.isEditable = false
        fixed.string = "A text that nobody can change."
        web.loadHTMLString("<body contenteditable id=b>A web page with a sentence that could be shorter.</body>", baseURL: nil)
        let stack = NSStackView(views: [text, field, secret, fixed, web])
        stack.orientation = .vertical
        for (view, height) in [(text, 90), (field, 24), (secret, 24), (fixed, 40), (web, 80)] as [(NSView, CGFloat)] {
            view.widthAnchor.constraint(equalToConstant: 460).isActive = true
            view.heightAnchor.constraint(equalToConstant: height).isActive = true
        }
        window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 500, height: 340), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Selection test"
        window.contentView = stack
        let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        other.string = "A second window."
        second.isReleasedWhenClosed = false
        second.title = "Second window"
        second.contentView = other
        second.initialFirstResponder = other
        window.makeKeyAndOrderFront(nil)
        Thread.detachNewThread {
            while let line = readLine() { DispatchQueue.main.async { MainActor.assumeIsolated { self.run(line.split(separator: " ").map(String.init)) } } }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func reset() {
        text.string = "Hello.\nA made-up sentence that is much longer than it needs to be.\nRegards"
        text.undoManager?.removeAllActions()
        field.stringValue = "One line that could be shorter."
    }

    var focused: NSTextView? { window.firstResponder as? NSTextView }

    func run(_ words: [String]) {
        var reply = ""
        switch words.first {
        case "reset": second.orderOut(nil); window.makeFirstResponder(nil); reset()
        // As after a click on it in the Dock. The older call: a program started from a script may not ask nicely.
        case "front": NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        case "key": reply = NSApp.isActive && (window.isKeyWindow || second.isKeyWindow) ? "yes" : "no"
        // Another window comes to the front, as after a click; the first one keeps its selection.
        case "window":
            (words[1] == "second" ? second : window)?.makeKeyAndOrderFront(nil)
        case "focus":
            let views: [String: NSView] = ["text": text, "field": field, "secret": secret, "fixed": fixed, "web": web]
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(views[words[1]])
            if words[1] == "web" {
                web.evaluateJavaScript("const r=document.createRange();r.selectNodeContents(document.getElementById('b'));const s=getSelection();s.removeAllRanges();s.addRange(r);''") { _, _ in Self.done("") }
                return
            }
        case "select": focused?.setSelectedRange(NSRange(location: Int(words[1])!, length: Int(words[2])!))
        case "undo":
            // What ⌘Z does; without a key window, the same step on the field itself.
            if !NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) { window.firstResponder?.undoManager?.undo() }
        case "text" where words[1] == "web":
            web.evaluateJavaScript("document.getElementById('b').innerText") { text, _ in Self.done((text as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }
            return
        case "text": reply = words[1] == "field" ? (field.currentEditor()?.string ?? field.stringValue) : text.string
        case "type": focused?.insertText(words.dropFirst().joined(separator: " "), replacementRange: NSRange(location: 0, length: 0))
        default: reply = "?"
        }
        Self.done(reply)
    }

    static func done(_ reply: String) {
        print("done " + String(decoding: try! JSONEncoder().encode([reply]), as: UTF8.self))
        fflush(stdout)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared, delegate = Delegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
