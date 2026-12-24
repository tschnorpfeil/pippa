import AppKit
import Network
import PippaCore
import WebKit

/// An artifact's page in its real web view, in no window: whatever stands in it, a click, a form, the keyboard and the
/// pointer reach nothing. The same page in an ordinary web view shows that the listener would notice.
@MainActor
func runShutPageChecks() async {
    NSApplication.shared.setActivationPolicy(.prohibited)

    /// Counts what connects to a free port on this Mac; that alone tells somebody that the page was looked at.
    final class Listener: @unchecked Sendable {
        private let listener: NWListener, lock = NSLock()
        private var count = 0
        var hits: Int { lock.withLock { count } }
        var home: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }
        init() throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                self?.lock.withLock { self?.count += 1 }
                connection.cancel()
            }
            listener.start(queue: .global())
        }
        func start() async { for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try? await Task.sleep(for: .milliseconds(20)) } }
        func stop() { listener.cancel() }
    }
    guard let trap = try? Listener(), let control = try? Listener() else { return check("Shut page: the listeners start") { false } }
    await trap.start(); await control.start()
    defer { trap.stop(); control.stop() }

    /// Everything that leads somewhere when it is pressed.
    func ways(_ home: String) -> String {
        """
        <a id="link" href="\(home)/link" ping="\(home)/ping">link</a><map name="m"><area id="area" shape="rect" coords="0,0,9,9" href="\(home)/area"></map>
        <svg width="90" height="90"><a id="drawn" href="\(home)/drawn"><rect width="90" height="90"/></a><a id="moved"><set attributeName="href" to="\(home)/moved"/><text>x</text></a></svg>
        <svg width="90" height="90"><use id="used" href="data:image/svg+xml;base64,\(Data("<svg xmlns='http://www.w3.org/2000/svg'><a id='a' href='\(home)/used'><rect width='90' height='90'/></a></svg>".utf8).base64EncodedString())#a"/></svg>
        <math><mi id="math" href="\(home)/math">x</mi></math>
        <form id="form" action="\(home)/form"><input name="a" value="b"><button id="send" formaction="\(home)/send">Send</button><input id="picture" type="image" src="\(home)/picture"></form>
        <style>a:hover, a:focus { background: url("\(home)/style") }</style>
        """
    }
    /// Names a page can put before the ones a script asks for.
    let names: [(name: String, source: String)] = [
        ("an ordinary page", ""),
        ("a picture named querySelectorAll", "<img name=\"querySelectorAll\"><img name=\"createTreeWalker\">"),
        ("a form named querySelectorAll", "<form name=\"querySelectorAll\"></form><form name=\"getElementById\"></form>"),
        ("pictures named body and documentElement", "<img name=\"body\"><img name=\"documentElement\"><img id=\"createElement\" name=\"x\">"),
        ("fields named like what takes an address away", "<form action=\"HOME/first\"><input name=\"removeAttribute\"><input name=\"attributes\"><input id=\"getAttributeNames\"><input name=\"style\"><input name=\"children\"><input name=\"childNodes\"><input name=\"action\"><img name=\"localName\"><img id=\"namespaceURI\"></form>"),
        ("a part named like Pippa's own", "<p id=\"pippaUndress\">x</p><p id=\"known\">x</p><div id=\"pippa-artifact\">x</div>"),
        ("a tree of its own", "<div id=\"host\"><template shadowrootmode=\"open\"><a id=\"in\" href=\"HOME/shadow\">x</a></template></div><div><TEMPLATE\nshadowrootmode=closed><a href=\"HOME/closed\">x</a></TEMPLATE></div>"),
    ]
    /// What a hand does, sent past every name in the page: the pointer over it, a click, the keyboard, a form sent.
    let press = """
    const find = (id) => Document.prototype.querySelector.call(document, '#' + id);
    for (const id of ['link', 'area', 'drawn', 'moved', 'used', 'math', 'send', 'picture']) {
        const el = find(id);
        for (const type of ['mouseover', 'mousemove', 'mousedown', 'mouseup', 'click']) EventTarget.prototype.dispatchEvent.call(el, new MouseEvent(type, { bubbles: true, cancelable: true, view: window }));
        if (el instanceof HTMLElement) HTMLElement.prototype.focus.call(el);
        for (const type of ['keydown', 'keypress', 'keyup']) EventTarget.prototype.dispatchEvent.call(el, new KeyboardEvent(type, { key: 'Enter', keyCode: 13, bubbles: true, cancelable: true }));
    }
    const form = find('form');
    HTMLFormElement.prototype.requestSubmit.call(form);
    HTMLFormElement.prototype.submit.call(form);
    """
    func wait(_ seconds: Double = 8, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(15)) }
    }
    final class Page: ShutPage {
        var isReady = false
        override func ready() { isReady = true }
    }
    func open(_ source: String, _ guardian: ShutPage.Guardian, kind: Artifact.Kind = .html) async -> Page {
        let page = Page(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: ShutPage.configuration())
        page.navigationDelegate = guardian; page.uiDelegate = guardian
        guardian.show(ArtifactPage.html(Artifact(kind: kind, source: source, complete: true)), in: page)
        await wait { page.isReady }
        return page
    }

    func verify(_ name: String, _ body: @MainActor () async -> Bool) async { let isTrue = await body(); check(name) { isTrue } }

    let guardian = ShutPage.Guardian()
    for (name, source) in names {
        await verify("Shut page: nothing in it connects when it is clicked, sent, focused or pointed at – \(name)") {
            let page = await open(source.replacingOccurrences(of: "HOME", with: trap.home) + ways(trap.home), guardian), before = trap.hits
            _ = try? await page.callAsyncJavaScript(press, arguments: [:], in: nil, contentWorld: .defaultClient)
            try? await Task.sleep(for: .milliseconds(500))
            let left = try? await page.callAsyncJavaScript("return [...Document.prototype.querySelectorAll.call(document, '[href], [action], [formaction], [ping], [src]')].length + Document.prototype.querySelectorAll.call(document, 'template').length + [...Document.prototype.querySelectorAll.call(document, '*')].filter((e) => Object.getOwnPropertyDescriptor(Element.prototype, 'shadowRoot').get.call(e)).length", arguments: [:], in: nil, contentWorld: .defaultClient) as? Int
            if trap.hits != before || left != 0 || !page.isShut || page.isStill { print("    \(trap.hits - before) connections, \(left ?? -1) addresses left, shut \(page.isShut), a picture \(page.isStill)") }
            return trap.hits == before && left == 0 && page.isShut && !page.isStill && page.url?.absoluteString == "about:blank" && page.hitTest(NSPoint(x: 50, y: 50)) != nil
        }
    }
    await verify("Shut page: whatever an ordinary page is made of, it is shown as a page and not as a picture") {
        var state: UInt64 = 29
        func next() -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(state >> 33) }
        let tags = ["a", "p", "div", "img", "form", "input", "button", "select", "video", "audio", "source", "table", "td", "map", "area", "q", "del", "label", "details", "svg", "rect", "use", "image", "text", "set", "animate", "linearGradient", "math", "mi", "span", "body", "html", "x-foo", "font"]
        let keys = ["href", "xlink:href", "src", "srcset", "action", "formaction", "ping", "poster", "background", "data", "cite", "usemap", "name", "id", "class", "alt", "title", "style", "data-url", "data-a", "attributeName", "to", "values", "form", "type", "value", "http-equiv", "content", "xmlns", "aria-label", "fill", "lang", "manifest", "XLINK:HREF", "Foo"]
        let values = ["", "#a", "  #a", "x", "https://example.org/a", " //example.org", "HTTP://EXAMPLE.ORG", "javascript:x()", "mailto:a@example.org", "data:image/png;base64,iVBORw0KGgo=", "DATA:image/gif;base64,R0lGOD", "data:text/html,x", "href", "xlink:href", "submit", "image", "color:red", "url(#a)",
                      "querySelectorAll", "body", "removeAttributeNode", "a b", "refresh"]
        for _ in 0..<12 {
            let source = (0..<400).map { _ -> String in
                let tag = tags[next() % tags.count], attributes = (0..<(next() % 5)).map { _ in " \(keys[next() % keys.count])=\"\(values[next() % values.count])\"" }.joined()
                return next() % 4 == 0 ? "</\(tag)>" : "<\(tag)\(attributes)>" + (next() % 3 == 0 ? "Text" : "")
            }.joined()
            let page = await open(source, guardian)
            if !page.isShut || page.isStill {
                print("    shut \(page.isShut), a picture \(page.isStill)")
                return false
            }
        }
        return true
    }
    await verify("Shut page: the listener would notice: the same link and form in an ordinary web view connect") {
        for script in ["document.getElementById('link').click()", "document.getElementById('form').submit()"] {
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400)), before = control.hits
            view.loadHTMLString("<a id=\"link\" href=\"\(control.home)/link\">link</a><form id=\"form\" action=\"\(control.home)/form\"></form>", baseURL: nil)
            await wait { !view.isLoading }
            try? await Task.sleep(for: .milliseconds(100))
            _ = try? await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient)
            await wait(3) { control.hits > before }
            if control.hits == before { print("    not noticed: \(script)"); return false }
        }
        return true
    }
    /// Opened as a file of its own, as in a browser: nothing of Pippa's guards it.
    func browse(_ file: String) async {
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.load(Data(file.utf8), mimeType: "image/svg+xml", characterEncodingName: "utf-8", baseURL: URL(string: "about:blank")!)
        await wait { !view.isLoading }
        try? await Task.sleep(for: .milliseconds(250))
    }
    await verify("Saved drawing: whatever a style is made of, the file it is saved in connects to nothing") {
        var random = Dice(state: 41)
        func pick(_ all: [String]) -> String { all[Int(random.next() % UInt64(all.count))] }
        func styles(_ home: String) -> [String] {
            let whole = ["svg{background-image:url(\(home)/a)}", "url('\(home)/b')", "url(#a)", "url( \"#a\" )", "image-set('\(home)/c' 1x)", "@import '\(home)/d';", "@font-face{font-family:q;src:url(\(home)/e)}", "text{font-family:q}", "svg{background-image:", "rect{fill:", "calc(1px + 2px)", "rgb(1 2 3)",
                         ".a{--x://**/*}", ".b{content:\"*/}", "\"}", "url/**/('\(home)/g')", "svg{background-image:url/**/('\(home)/h')}", "svg{background-image:image-set/**/('\(home)/i' 1x)}"]
            let parts = ["/*", "*/", "/", "*", "\"", "'", "{", "}", "(", ")", ";", ":", ",", " ", "\n", "\\", "\\75 rl(", "u", "rl(", "URL(", "--x:", ".a{", "content:", "\u{301}", "\u{A0}", "!", "-", "#", "\(home)/f"]
            return [".a{--x://**/*}.b{content:\"*/}svg{background-image:url(\(home)/j)}\"}"] + (0..<6_000).map { _ in (0..<Int(random.next() % 7 + 1)).map { _ in random.next() % 2 == 0 ? pick(whole) : pick(parts) }.joined() }
        }
        /// Many style sheets in one drawing: each is read on its own.
        func drawing(_ sheets: ArraySlice<String>) -> String { "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"90\" height=\"90\">" + sheets.map { "<style><![CDATA[\($0)]]></style>" }.joined() + "<rect class=\"a\" width=\"90\" height=\"90\"/><text y=\"20\">q</text></svg>" }
        let kept = styles(trap.home).filter { ArtifactPage.file(svg: Artifact(kind: .svg, source: drawing([$0]), complete: true)) != nil }, raw = styles(control.home)
        for start in stride(from: 0, to: kept.count, by: 200) {
            let before = trap.hits, sheets = kept[start..<min(start + 200, kept.count)]
            guard let file = ArtifactPage.file(svg: Artifact(kind: .svg, source: drawing(sheets), complete: true)) else { print("    refused together"); return false }
            await browse(file)
            if trap.hits != before { print("    \(trap.hits - before) connections: \(sheets.filter { $0.contains(trap.home) }.prefix(3))"); return false }
        }
        let before = control.hits
        await browse(drawing(raw.prefix(200)))
        await wait(3) { control.hits > before }
        if control.hits == before || kept.count < 400 { print("    \(kept.count) kept, \(control.hits - before) connections as they came") }
        return control.hits > before && kept.count >= 400 && kept.contains { $0.contains(trap.home) }
    }
    for (name, script) in [("breaks", "throw new Error('x')"), ("says it is done and did nothing", "return true"), ("says nothing", "return undefined")] {
        await verify("Shut page: where the preparation \(name), a picture takes the place of the page, and nothing can be pressed before") {
            let page = Page(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: ShutPage.configuration())
            let isOpen = page.hitTest(NSPoint(x: 50, y: 50)) != nil || page.acceptsFirstResponder
            // Loaded without its guardian, so that only the broken preparation runs.
            page.loadHTMLString(ArtifactPage.html(Artifact(kind: .html, source: "<p>Text</p>" + ways(trap.home) + "<div style='height:900px'></div><p style='background:#f00;height:90px'>End</p>", complete: true)), baseURL: nil)
            await wait { !page.isLoading }
            page.navigationDelegate = guardian; page.uiDelegate = guardian
            await page.prepare(with: script)
            await wait { page.isShut && page.isStill }
            let left = try? await page.callAsyncJavaScript("return [document.querySelectorAll('a, form, area').length, document.querySelectorAll('img').length, document.querySelector('img')?.getBoundingClientRect().height > 1000].join()", arguments: [:], in: nil, contentWorld: .defaultClient) as? String
            // The end of the page is in the picture, not only what the card had room for.
            let red = try? await page.callAsyncJavaScript("const image = document.querySelector('img'), pen = document.createElement('canvas').getContext('2d'); pen.canvas.width = image.naturalWidth; pen.canvas.height = image.naturalHeight; pen.drawImage(image, 0, 0); return [...pen.getImageData(image.naturalWidth - 200, image.naturalHeight - 120, 1, 1).data].join()", arguments: [:], in: nil, contentWorld: .defaultClient) as? String
            let isRed = red.map { $0.split(separator: ",").compactMap { Int($0) } }.map { $0[0] > 200 && $0[1] < 80 } ?? false
            if !isRed { print("    near the end of the picture: \(red ?? "–")") }
            if isOpen || !page.isStill || left != "0,1,true" { print("    open before: \(isOpen), a picture: \(page.isStill), links and pictures: \(left ?? "–")") }
            return !isOpen && page.isStill && left == "0,1,true" && isRed
        }
    }
}
