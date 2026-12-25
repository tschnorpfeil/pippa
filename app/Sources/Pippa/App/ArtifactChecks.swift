import AppKit
import Network
import PippaCore
import WebKit

/// Also run by `Pippa --check-approvals`: a drawing from an answer reaches nothing. A page full of everything that could
/// call home points at a listener on this Mac; the same page in an ordinary web view proves that the listener would notice.
@MainActor
enum ArtifactChecks {
    static func run(only part: String? = nil) async -> Int32 {
        var failures: Int32 = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL") artifact: \(name)")
            if !ok { failures += 1 }
        }
        if part == "dark" { await dark(check); return failures == 0 ? 0 : 1 }
        if part == "panel" { await panel(check); return failures == 0 ? 0 : 1 }
        if part == "files" { await files(check); await links(check); return failures == 0 ? 0 : 1 }
        if part == "guards" { await guards(check); await written(check); return failures == 0 ? 0 : 1 }
        if part == "room" { await room(check); return failures == 0 ? 0 : 1 }
        if part == "answers" { await answers(check); return failures == 0 ? 0 : 1 }
        if part == "list" || part == "questions" { return await SidePanelChecks.run(only: part) }
        if part == "reading" { await reading(check); return failures == 0 ? 0 : 1 }
        if part == "speed" { speed(check); return failures == 0 ? 0 : 1 }
        if part == "reminders" { await reminders(check); return failures == 0 ? 0 : 1 }
        // The control page has a listener of its own: what it still loads later is never taken for a leak.
        guard let trap = await Trap.start(), let control = await Trap.start() else { check(false, "the listeners start"); return 1 }
        defer { trap.stop(); control.stop() }
        func hostilePage(_ home: String) -> String { """
        <link rel="stylesheet" href="\(home)/link"><LINK rel=preconnect href="\(home)">
        <meta http-equiv="refresh" content="0;url=\(home)/refresh">
        <style>@import url("\(home)/import"); body { background: url("\(home)/css") } @font-face { font-family: f; src: url("\(home)/font") } p { font-family: f }</style>
        <p id="text">Text</p><img src="\(home)/img" srcset="\(home)/srcset 2x" onerror="document.title='ran'">
        <svg width="400" height="100"><image href="\(home)/svg" width="10" height="10"/><script>document.title = 'ran'</script></svg>
        <iframe src="\(home)/frame"></iframe><object data="\(home)/object"></object><embed src="\(home)/embed">
        <video src="\(home)/video" poster="\(home)/poster" autoplay></video>
        <script>document.title = 'ran'; fetch('\(home)/fetch'); location = '\(home)/location'</script>
        <a id="out" href="\(home)/click" ping="\(home)/ping">out</a>
        <form id="form" action="\(home)/form"><input name="a" value="b"></form><div style="height:300px"></div>
        """ }
        let hostile = hostilePage("http://127.0.0.1:\(trap.port)"), open = hostilePage("http://127.0.0.1:\(control.port)")

        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        func wait(_ seconds: Double = 5, until done: () -> Bool) async {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        }

        let page = ArtifactWebView.Page.make()
        let guardian = ArtifactWebView.Coordinator()
        page.navigationDelegate = guardian
        page.uiDelegate = guardian
        var height: CGFloat = 0
        page.measured = { height = $0 }
        window.contentView = page
        window.orderFront(nil)
        guardian.show(ArtifactPage.html(Artifact(kind: .html, source: hostile, complete: true)), in: page)
        await wait { height > 0 }
        check(height > 300, "the page loads and reports its height (\(Int(height)))")
        // Pippa's own script stands in for the person's click and a form sent by hand.
        _ = try? await page.callAsyncJavaScript("document.getElementById('out').click(); document.getElementById('form').submit()", arguments: [:], in: nil, contentWorld: .defaultClient)
        try? await Task.sleep(for: .seconds(1.5))
        check(trap.hits.isEmpty, "nothing in it reaches the network, not even after a click \(trap.hits)")
        check(page.title != "ran", "its scripts do not run")
        check(page.url?.absoluteString == "about:blank", "it stays on its page")
        let box = try? await page.callAsyncJavaScript("return document.querySelector('svg').getAttribute('viewBox')", arguments: [:], in: nil, contentWorld: .defaultClient) as? String
        check(box == "0 0 400 100", "a drawing without a viewBox gets one, so it scales")

        // Short content is not stretched to the view, a stray end tag hides nothing, a width in percent is no viewBox.
        func measured(_ source: String) async -> (CGFloat, WKWebView) {
            let page = ArtifactWebView.Page.make(), guardian = ArtifactWebView.Coordinator()
            page.navigationDelegate = guardian
            var height: CGFloat = 0
            page.measured = { height = $0 }
            window.contentView = page
            guardian.show(ArtifactPage.html(Artifact(kind: .html, source: source, complete: true)), in: page)
            await wait { height > 0 }
            return (height, page)
        }
        let short = await measured("<p>a</p>").0, stray = await measured("<p>a</p></div></div><div style='height:700px'>b</div>").0
        check(short > 20 && short < 120 && stray > 700, "the height follows the content (\(Int(short)), \(Int(stray)))")
        let percent = await measured("<svg width='100%' height='200'><rect width='9' height='9'/></svg>").1
        let has = try? await percent.callAsyncJavaScript("return document.querySelector('svg').hasAttribute('viewBox')", arguments: [:], in: nil, contentWorld: .defaultClient) as? Bool
        check(has == false, "a width in percent makes no viewBox")

        let ordinary = WKWebView(frame: page.frame)
        window.contentView = ordinary
        ordinary.loadHTMLString(open, baseURL: URL(string: "http://127.0.0.1:\(control.port)"))
        await wait { !control.hits.isEmpty }
        check(!control.hits.isEmpty && trap.hits.isEmpty, "a listener notices the same page in an ordinary web view")
        ordinary.stopLoading()
        window.orderOut(nil)

        let json = #"{"type":"bar","title":"Kosten","unit":"€","labels":["A","B"],"series":[{"name":"S","values":[1,2.5]}]}"#
        let drawn = ChartSpec(json: json).flatMap(ChartNumbers.picture)?.png
        let size = drawn.flatMap { NSBitmapImageRep(data: $0) }.map { ($0.pixelsWide, $0.pixelsHigh) } ?? (0, 0)
        check(size.0 == 1440 && size.1 > 400, "a chart saves as a picture")
        await work(check, trap: trap, hostile: hostile)
        if part != nil { return failures == 0 ? 0 : 1 }
        await files(check)
        await links(check)
        await guards(check)
        await written(check)
        await dark(check)
        await panel(check)
        await answers(check)
        await room(check)
        speed(check)
        await reading(check)
        await reminders(check)
        return failures == 0 ? 0 : 1
    }

    /// Counts what connects to a free port on this Mac.
    final class Trap: @unchecked Sendable {
        private let listener: NWListener
        private let lock = NSLock()
        private var seen: [String] = []
        var hits: [String] { lock.withLock { seen } }
        var port: UInt16 { listener.port?.rawValue ?? 0 }

        private init(_ listener: NWListener) { self.listener = listener }

        static func start() async -> Trap? {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            guard let listener = try? NWListener(using: parameters) else { return nil }
            let trap = Trap(listener)
            let record: @Sendable (String) -> Void = { [weak trap] line in trap?.record(line) }
            listener.newConnectionHandler = { connection in
                // Already the connection says that somebody looked at this page, whatever comes after it.
                record("connected")
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 1, maximumLength: 400) { data, _, _, _ in
                    if let data { record(String(String(decoding: data, as: UTF8.self).prefix { $0 != "\r\n" && $0 != "\r" })) }
                    connection.cancel()
                }
            }
            listener.start(queue: .global())
            for _ in 0..<100 where trap.port == 0 { try? await Task.sleep(for: .milliseconds(20)) }
            return trap.port == 0 ? nil : trap
        }

        private func record(_ line: String) { lock.withLock { seen.append(line) } }

        func stop() { listener.cancel() }
    }
}
