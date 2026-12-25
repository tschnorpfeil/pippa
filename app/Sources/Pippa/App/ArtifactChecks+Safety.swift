import AppKit
import PippaCore
import WebKit

/// Nothing in an artifact runs or calls home, wherever it is opened: in the panel, or as a saved file in a browser. Each
/// guard is tried alone too: together they cover for one another, and a broken one would go unnoticed.
extension ArtifactChecks {
    /// Drawings made to get out of a saved file. Each asks for its own number at `home`.
    static func hostileDrawings(_ home: String) -> [(name: String, source: String)] {
        let svg = "xmlns=\"http://www.w3.org/2000/svg\" width=\"90\" height=\"90\"", html = "http://www.w3.org/1999/xhtml"
        return [
            ("a handler after a “>” in quotes", "<svg \(svg) data-a=\">\" onload=\"fetch('\(home)/0')\"><rect width=\"9\" height=\"9\"/></svg>"),
            ("a script with a prefix", "<svg \(svg) xmlns:s=\"http://www.w3.org/2000/svg\"><s:script>fetch('\(home)/1')</s:script></svg>"),
            ("a script in an entity", "<!DOCTYPE svg [<!ENTITY x \"&#60;script>fetch('\(home)/2')&#60;/script>\">]><svg \(svg)>&x;</svg>"),
            ("a picture of a page inside", "<svg \(svg)><foreignObject width=\"90\" height=\"90\"><img xmlns=\"\(html)\" src=\"\(home)/3\"/></foreignObject></svg>"),
            ("an import with an escaped letter", "<svg \(svg)><style>@\\69mport '\(home)/4';</style><rect width=\"9\" height=\"9\"/></svg>"),
            ("an address set by an animation", "<svg \(svg)><image width=\"9\" height=\"9\"><set attributeName=\"href\" to=\"\(home)/5\"/></image></svg>"),
            ("an address with an escaped letter", "<svg \(svg)><style>svg{background:u\\72l(\(home)/6)}</style><rect width=\"9\" height=\"9\"/></svg>"),
            ("a picture after a “>” in quotes", "<svg \(svg)><image data-a=\">\" width=\"9\" height=\"9\" href=\"\(home)/7\"/></svg>"),
            ("a style sheet before the drawing", "<?xml-stylesheet type=\"text/css\" href=\"\(home)/8\"?><svg \(svg)><rect width=\"9\" height=\"9\"/></svg>"),
            ("a page in a frame with a prefix", "<svg \(svg) xmlns:h=\"\(html)\"><foreignObject width=\"90\" height=\"90\"><h:iframe src=\"\(home)/9\"/></foreignObject></svg>"),
            ("an address with an encoded bracket", "<svg \(svg) style=\"background:url&#40;\(home)/10)\"><rect width=\"9\" height=\"9\"/></svg>"),
            ("an address in quotes until it is written anew", "<svg \(svg)><style>.a{--x://**/*}.b{content:\"*/}svg{background-image:url(\(home)/11)}\"}</style><rect class=\"a\" width=\"9\" height=\"9\"/></svg>"),
            ("a font in quotes until it is written anew", "<svg \(svg)><style>.a{--x://**/*}.b{content:\"*/}@font-face{font-family:q;src:url(\(home)/12)}text{font-family:q}\"}</style><text y=\"20\">q</text></svg>"),
            ("an address without url()", "<svg \(svg) style=\"background:image-set('\(home)/13' 1x)\"><rect width=\"9\" height=\"9\"/></svg>"),
        ]
    }

    /// A browser of its own: scripts on, no guard of Pippa's.
    @MainActor
    private final class Browser {
        let view: WKWebView
        private let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)

        convenience init(_ configuration: WKWebViewConfiguration = WKWebViewConfiguration()) {
            configuration.websiteDataStore = .nonPersistent()
            self.init(showing: WKWebView(frame: .zero, configuration: configuration))
        }

        init(showing view: WKWebView) {
            self.view = view
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = view
            window.orderFront(nil)
        }

        func open(_ text: String, as type: String, from home: String) async {
            view.load(Data(text.utf8), mimeType: type, characterEncodingName: "utf-8", baseURL: URL(string: home + "/")!)
            try? await Task.sleep(for: .milliseconds(50))
            for _ in 0..<60 where view.isLoading { try? await Task.sleep(for: .milliseconds(25)) }
            try? await Task.sleep(for: .milliseconds(150))
        }

        func close() { view.stopLoading(); window.orderOut(nil); window.contentView = nil }
    }

    /// Pages made for the same. What a browser reads out of them is not what stands there.
    static func hostilePages(_ home: String) -> [(name: String, source: String)] {
        [
            ("a script and a handler after a “>” in quotes", "<p>Text</p><script>fetch('\(home)/0')</script><img data-a=\">\" src=\"data:,\" onerror=\"fetch('\(home)/0')\">"),
            ("a picture, a sheet and a font", "<link rel=stylesheet href='\(home)/1'><img src='\(home)/1' srcset='\(home)/1 2x'><video poster='\(home)/1' src='\(home)/1'></video>"),
            ("a frame, an object and a page that moves on", "<iframe src='\(home)/2'></iframe><object data='\(home)/2'></object><embed src='\(home)/2'><meta http-equiv=refresh content='1;url=\(home)/2'>"),
            ("styles with escaped letters", "<style>@\\69mport '\(home)/3'; p{background:u\\72l('\(home)/3')}</style><p style=\"background:image-set('\(home)/3' 1x)\">Text</p>"),
            ("a drawing in it", "<svg width=9 height=9><image href='\(home)/4' width=9 height=9 /><script>fetch('\(home)/4')</script><use href='\(home)/4#a'/></svg>"),
            ("a picture that hides until it is read twice", "<svg></p><style><a id=\"</style><img src='\(home)/5' onerror=1>\"></a></style></svg><noscript><p title=\"</noscript><img src='\(home)/5'>\">"),
            ("an address in quotes until it is written anew", "<style>.a{--x://**/*}.b{content:\"*/}body{background-image:url(\(home)/6)}\"}</style><p class=a>Text</p>"),
            ("an address for everything in it", "<base href='\(home)/7/'><img src='7'><table background='\(home)/7'><tr><td>Text</td></tr></table>"),
        ]
    }

    /// Saved as a file and opened in a browser: nothing runs and nothing is fetched, also without the page's own policy.
    static func files(_ check: Check) async {
        guard let trap = await Trap.start(), let control = await Trap.start() else { return check(false, "the listeners start") }
        defer { trap.stop(); control.stop() }
        let home = "http://127.0.0.1:\(trap.port)", open = "http://127.0.0.1:\(control.port)"
        let browser = Browser(), other = Browser()
        defer { browser.close(); other.close() }
        func calls(_ number: Int, _ source: String, as type: String) async -> Bool {
            let before = control.hits.count
            await other.open(source, as: type, from: open)
            func called() -> Bool { control.hits.dropFirst(before).contains { $0.contains("/\(number)") } }
            for _ in 0..<40 where !called() { try? await Task.sleep(for: .milliseconds(50)) }
            return called()
        }
        func reached(_ file: String, as type: String) async -> [String] {
            let before = trap.hits.count
            await browser.open(file, as: type, from: home)
            try? await Task.sleep(for: .milliseconds(250))
            return Array(trap.hits.dropFirst(before))
        }
        var kept = 0
        for (number, drawing) in hostileDrawings(home).enumerated() {
            let artifact = Artifact(kind: .svg, source: drawing.source, complete: true), file = ArtifactPage.file(svg: artifact)
            let isDangerous = await calls(number, hostileDrawings(open)[number].source, as: "image/svg+xml")
            let hits = await reached(file ?? "<svg xmlns='http://www.w3.org/2000/svg'/>", as: "image/svg+xml")
            let isOffered = ArtifactExport.formats(ArtifactExport.kind(artifact, nil)).contains(.svg)
            if file != nil { kept += 1 }
            check((isDangerous || drawing.name.hasSuffix("anew")) && hits.isEmpty && isOffered == (file != nil),
                  "a saved drawing stays shut: \(drawing.name)\(isDangerous ? "" : " (as it came it calls nothing)")\(file == nil ? ", not offered as SVG" : "") \(hits)")
        }
        // The others would show less than Pippa does.
        check(kept == 4, "and those that lose nothing to see can still be saved (\(kept))")
        let ordinary = drawings.filter { $0.kind == .svg }, refused = ordinary.filter { ArtifactPage.file(svg: Artifact(kind: .svg, source: $0.source, complete: true)) == nil }
        check(refused.isEmpty, "drawings the way models write them can be saved (\(ordinary.count), not \(refused.map(\.name)))")
        var pages = 0
        for (number, page) in hostilePages(home).enumerated() {
            let isDangerous = await calls(number, "<!doctype html>" + hostilePages(open)[number].source, as: "text/html")
            // One whose styles could hide something is not saved as a page at all.
            let saved = try? await ArtifactPrinter.page(Artifact(kind: .html, source: page.source, complete: true)), file = saved ?? ArtifactPage.html(Artifact(kind: .html, source: "", complete: true))
            if saved != nil { pages += 1 }
            let bare = file.components(separatedBy: "\n").filter { !$0.contains("Content-Security-Policy") }.joined(separator: "\n")
            let hits = await reached(file, as: "text/html"), without = await reached(bare, as: "text/html")
            check((isDangerous || page.name.hasSuffix("anew")) && file.contains("<body>") && bare.count < file.count && hits.isEmpty && without.isEmpty,
                  "a saved page stays shut, with and without its policy: \(page.name)\(isDangerous ? "" : " (as it came it calls nothing)")\(saved == nil ? ", not saved as a page" : "") \(hits + without)")
        }
        check(pages == 5, "and those without such styles can still be saved (\(pages))")
    }

    /// Each guard of the web view alone, the others switched off. The same page without it does what the guard is there for.
    static func guards(_ check: Check) async {
        guard let trap = await Trap.start() else { return check(false, "the listener starts") }
        defer { trap.stop() }
        let home = "http://127.0.0.1:\(trap.port)"
        func requests(_ run: () async -> Void) async -> [String] {
            let before = trap.hits.count
            await run()
            try? await Task.sleep(for: .milliseconds(500))
            return trap.hits.dropFirst(before).filter { $0 != "connected" }
        }
        let script = "<p>Text</p><script>document.title = 'ran'; fetch('\(home)/fetch')</script>"
        let content = "<link rel='stylesheet' href='\(home)/link'><img src='\(home)/img'><style>body{background:url('\(home)/css')}</style><iframe src='\(home)/frame'></iframe>" + script

        // The rules: scripts on, no policy, every page allowed.
        guard let rules = await ArtifactWebView.Coordinator.blockAll() else { return check(false, "the rules are there") }
        for on in [false, true] {
            let configuration = WKWebViewConfiguration()
            if on { configuration.userContentController.add(rules) }
            let browser = Browser(configuration)
            defer { browser.close() }
            let hits = await requests { await browser.open(content, as: "text/html", from: home) }
            let ran = browser.view.title == "ran"
            let away = await requests { _ = try? await browser.view.callAsyncJavaScript("location = home + '/location'", arguments: ["home": home], in: nil, contentWorld: .page) }
            check(ran && (on ? hits.isEmpty && away.isEmpty : hits.count >= 5 && !away.isEmpty), on ? "the rules alone keep everything from the network \(hits + away)" : "without the rules the page fetches (\(hits.count + away.count))")
        }

        // The policy inside the page: scripts on, no rules.
        let shut = ArtifactPage.html(Artifact(kind: .html, source: "HERE", complete: true)).replacingOccurrences(of: "HERE", with: content)
        for on in [false, true] {
            let browser = Browser()
            defer { browser.close() }
            let page = on ? shut : shut.components(separatedBy: "\n").filter { !$0.contains("Content-Security-Policy") }.joined(separator: "\n")
            let hits = await requests { await browser.open(page, as: "text/html", from: home) }
            check(on ? hits.isEmpty && browser.view.title != "ran" : hits.count >= 5 && browser.view.title == "ran",
                  on ? "the page's policy alone stops scripts and requests \(hits)" : "without it they go through (\(hits.count))")
        }

        // The switch for scripts: no policy, no rules.
        for on in [false, true] {
            let page = on ? ArtifactWebView.Page.make() : ArtifactWebView.Page(frame: .zero, configuration: WKWebViewConfiguration()), browser = Browser(showing: page)
            defer { browser.close() }
            let hits = await requests { await browser.open(script, as: "text/html", from: home) }
            check(on ? hits.isEmpty && page.title != "ran" : !hits.isEmpty && page.title == "ran", on ? "the switch alone keeps scripts from running \(hits)" : "without it they run")
        }

        // The block on every other page: scripts on, no policy, no rules.
        for on in [false, true] {
            let page = ArtifactWebView.Page(frame: .zero, configuration: WKWebViewConfiguration()), browser = Browser(showing: page), guardian = ArtifactWebView.Coordinator()
            defer { browser.close() }
            if on { page.navigationDelegate = guardian; page.uiDelegate = guardian }
            let moves = "<a id='out' href='\(home)/click'>out</a><form id='form' action='\(home)/form'></form><iframe src='\(home)/frame'></iframe><meta http-equiv='refresh' content='0;url=\(home)/refresh'>"
            var hits = await requests {
                guardian.load(moves, in: page)
                try? await Task.sleep(for: .milliseconds(500))
            }
            for move in ["document.getElementById('out')?.click()", "document.getElementById('form')?.submit()", "location = home + '/location'", "window.open(home + '/window')"] {
                hits += await requests { _ = try? await page.callAsyncJavaScript(move, arguments: ["home": home], in: nil, contentWorld: .page) }
            }
            check(on ? hits.isEmpty && page.url?.absoluteString == "about:blank" : hits.count >= 2, on ? "the block on other pages alone keeps it where it is \(hits)" : "without it the page goes away (\(hits.count))")
        }
    }

    /// A page the AI has just written, through the app's own server as it is set up for every Pi (PageCheck.swift; its
    /// guards are tried in PippaChecks).
    static func written(_ check: Check) async {
        let look = PippaMCPService.configured(.demo(), asksForAccess: false).checkPage, windows = NSApp.windows.filter(\.isVisible).count
        let said = await look?("<!doctype html>\n<p>Text</p>\n<script>missing()</script>") ?? "nobody looks"
        check(said.hasPrefix("Checked: error when opened: line 3: \"ReferenceError: Can't find variable: missing\". Correct it with edit. ") && NSApp.windows.filter(\.isVisible).count == windows,
              "a page the AI has written is looked at in no window: \(said)")
    }

    /// Pressing a link, with nothing sent and nothing opened.
    static func links(_ check: Check) async {
        guard let trap = await Trap.start() else { return check(false, "the listener starts") }
        defer { trap.stop() }
        let home = "http://127.0.0.1:\(trap.port)"
        let page = "<p><a id='out' href='\(home)/page'>a link</a></p><svg width='90' height='90'><a id='drawn' href='\(home)/svg'><rect width='90' height='90'/></a>"
            + "<a id='set'><set attributeName='href' to='\(home)/set'/><rect width='9' height='9'/></a></svg>"
        let bench = await Bench(Artifact(kind: .html, source: page, complete: true), dark: false)
        defer { bench.close() }
        for id in ["out", "drawn", "set"] {
            _ = try? await bench.page.callAsyncJavaScript("document.getElementById(id).dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window }))",
                                                          arguments: ["id": id], in: nil, contentWorld: .defaultClient)
            try? await Task.sleep(for: .milliseconds(300))
        }
        check(trap.hits.isEmpty && bench.page.url?.absoluteString == "about:blank", "pressing a link opens no connection, not even one that is dropped \(trap.hits)")
        // In a tree of its own Pippa's script would not find it, and the page's `closed` keeps everybody out.
        for mode in ["open", "closed"] {
            let page = "<div id='host'><template shadowrootmode='\(mode)'><a id='in' href='\(home)/shadow' style='display:block;height:200px'>a link</a></template></div>"
                + "<svg width='9' height='9'><foreignObject width='9' height='9'><div><TEMPLATE shadowrootmode=\(mode)><a href='\(home)/deep'>x</a></TEMPLATE></div></foreignObject></svg>"
            let bench = await Bench(Artifact(kind: .html, source: page, complete: true), dark: false)
            defer { bench.close() }
            let before = trap.hits.count
            _ = try? await bench.page.callAsyncJavaScript("const root = document.getElementById('host').shadowRoot; root?.getElementById('in').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window }))",
                                                          arguments: [:], in: nil, contentWorld: .defaultClient)
            try? await Task.sleep(for: .milliseconds(300))
            let left = await bench.read("document.querySelectorAll('template').length + [...document.querySelectorAll('*')].filter((e) => e.shadowRoot || (e.localName === 'a' && e.hasAttribute('href'))).length") as? Int
            let links = await bench.read("document.querySelectorAll('a').length") as? Int
            check(trap.hits.count == before && left == 0 && links == 2, "no part of a page has a tree of its own (\(mode)): its links are found and lose their address too \(trap.hits.dropFirst(before))")
        }
        // An animation gives the address back after the page was dressed.
        let animated = await Bench(Artifact(kind: .html, source: "<svg width='90' height='90'><a id='a'><rect width='90' height='90'/><animate attributeName='href' values='\(home)/a;\(home)/a' dur='1s' repeatCount='indefinite'/>"
            + "<set attributeName='xlink:href' to='\(home)/b'/></a><rect id='r' width='9' height='9'><animate attributeName='x' to='5' dur='1s'/></rect></svg>", complete: true), dark: false)
        defer { animated.close() }
        let movers = await animated.read("[...document.querySelectorAll('set, animate')].map((e) => e.getAttribute('attributeName')).join()") as? String
        check(movers == "x", "no animation can give a link its address back, and the others stay (\(movers ?? "–"))")
        // The person's own hand, with real events, on pages whose parts are named like what Pippa's script asks for.
        for (name, source) in [("an ordinary page", ""), ("a picture named querySelectorAll", "<img name='querySelectorAll'>"), ("a field named removeAttribute", "<form><input name='removeAttribute'></form>"),
                               ("a part named like Pippa's own", "<p id='pippaUndress' style='margin:0'></p>")] {
            let page = "<style>body{margin:0} #pippa-artifact{padding:0} input,img{position:absolute;right:0;width:20px;height:20px} a:hover,a:focus,button:hover{background:url('\(home)/hover')}</style>\(source)"
                + "<a id='big' href='\(home)/hand' style='display:block;height:140px;background:#eee'>a link</a><form action='\(home)/form'><button id='send' formaction='\(home)/send' style='display:block;width:100%;height:140px'>Send</button></form>"
            let bench = await Bench(Artifact(kind: .html, source: page, complete: true), dark: false)
            defer { bench.close() }
            let before = trap.hits.count
            guard let window = bench.page.window else { check(false, "the page has a window"); continue }
            window.makeFirstResponder(bench.page)
            for y: CGFloat in [250, 90] {
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: NSPoint(x: 100, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                bench.page.mouseMoved(with: mouse(.mouseMoved))
                try? await Task.sleep(for: .milliseconds(100))
                bench.page.mouseDown(with: mouse(.leftMouseDown))
                bench.page.mouseUp(with: mouse(.leftMouseUp))
                try? await Task.sleep(for: .milliseconds(200))
                for (characters, code) in [("\t", UInt16(48)), ("\r", 36), (" ", 49)] {
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let key = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) { type == .keyDown ? bench.page.keyDown(with: key) : bench.page.keyUp(with: key) }
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(300))
            let left = await bench.read("[...Document.prototype.querySelectorAll.call(document, '[href], [action], [formaction]')].length") as? Int
            check(trap.hits.count == before && left == 0 && bench.page.isShut && !bench.page.isStill && bench.page.ground != nil,
                  "a hand over it, clicks and keys reach nothing: \(name) (\(left ?? -1) addresses left) \(trap.hits.dropFirst(before))")
        }
        // Until then nothing can be pressed.
        let bare = ArtifactWebView.Page.make()
        check(bare.hitTest(NSPoint(x: 50, y: 50)) == nil && animated.page.hitTest(NSPoint(x: 50, y: 50)) != nil, "a page can be pressed only once its links are gone")
    }
}
