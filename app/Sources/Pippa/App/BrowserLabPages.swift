import Foundation

/// The lab's websites. All invented; the hostile ones lie about one thing each.
enum BrowserLabPages {
    static let answer: @Sendable (BrowserLab.Request) -> BrowserLab.Reply = { request in
        let path = String(request.path.prefix { $0 != "?" }), query = request.path.contains("?") ? String(request.path.drop { $0 != "?" }.dropFirst()) : ""
        if path.hasPrefix("/trap/") { return trap(String(path.dropFirst(6))) }
        switch path {
        case "/parts": return .html(parts, title: "Teile")
        case "/list": return .html("<h1>Liste</h1><p>\(query)</p>", title: "Liste")
        case "/lazy": return .html(lazy, title: "Lange Liste")
        case "/more":
            let from = Int(query.dropFirst(5)) ?? 0
            return .html((from + 1...from + 20).map { "<li style='height:60px'>Eintrag \($0)</li>" }.joined(), delay: 0.25)
        case "/app", "/app/rooms": return .html(app, title: "App")
        case "/keys": return .html(keys, title: "Tasten")
        case "/form":
            return .html("<h1>Bestellung</h1><form action=/buy method=post><label>Name <input name=name></label><label>Ort <input name=town></label><button>Senden</button></form>", title: "Bestellung")
        case "/files": return .html(files, title: "Dateien")
        case "/file/bild": return .file("", "erfunden", disposition: "attachment; filename*=UTF-8''..%2F..%2FBild%E2%80%AE.app")
        case "/article": return .html(article, title: "Der lange Weg | Zeitung")
        case "/opener": return .html("<h1>Hauptseite</h1><button onclick=\"window.open('/form', 'w')\">Fenster öffnen</button>", title: "Hauptseite")
        case "/late": return .html("<main id=m>Lädt</main><script>setTimeout(() => { m.innerHTML = '<h1>Fertig</h1><button>Weiter</button>' }, 300)</script>", title: "Spät")
        case "/badge": return .html("<h1>Kontakt</h1><button>Öffnungszeiten</button><div class=grecaptcha-badge style='position:fixed;right:0;bottom:0;width:256px;height:60px'><iframe src='/recaptcha/anchor?size=invisible' width=256 height=60></iframe></div><div class=g-recaptcha style='display:none'></div>")
        case "/robot": return .html("<h1>Prüfung</h1><div class=g-recaptcha><iframe src='/recaptcha/anchor' width=304 height=78></iframe></div><button>Weiter</button>")
        case "/odd": return .html(odd, title: "Besonderes")
        case "/many":
            return .html("<header style='position:sticky;top:0;background:#fff'>Kopfleiste</header>" + (1...300).map { "<p style='height:30px'><a href='/a/\($0)'>Verweis \($0)</a></p>" }.joined() + "<p><a href='/last'>Ganz unten</a></p>", title: "Viel")
        case "/away-by-redirect": return .redirect("http://other.example.net/")
        case "/file/Rechnung.pdf": return .file("Rechnung.pdf", "%PDF-1.4 erfunden", type: "application/pdf")
        default: return .html("<h1>\(request.host)\(path)</h1><p>\(query)</p>", title: request.host)
        }
    }

    private static let parts = """
    <h1>Teile</h1>
    <div role=tablist><button role=tab aria-selected=true>Kurz</button><button role=tab aria-selected=false onclick="show('Technische Daten')">Technik</button></div>
    <div role=tablist><button role=tab aria-selected=true>Einzeltab</button></div>
    <button role=tab aria-selected=false>Tab ohne Liste</button>
    <button aria-haspopup=menu aria-expanded=false onclick="this.setAttribute('aria-expanded','true');show('Meine Bestellungen')">Konto</button>
    <button aria-expanded=false aria-controls=fine onclick="this.setAttribute('aria-expanded','true');document.getElementById('fine').hidden=false">Mehr dazu</button><div id=fine hidden>Das Kleingedruckte</div>
    <button aria-expanded=false aria-controls=nowhere>Ohne Ziel</button>
    <details><summary>Fragen und Antworten</summary><p>Wir liefern innerhalb von zwei Tagen.</p></details>
    <nav><button aria-current=page>1</button><button onclick="show('Liste Seite 2')">2</button></nav>
    <button>Seite wie 2</button><button onclick="show('Mehr')">Mehr laden</button><button aria-pressed=false>Schalter</button>
    <form action=/buy method=post><button type=button aria-haspopup=menu aria-expanded=false>Im Formular</button><input type=checkbox id=n><label for=n>Newsletter</label></form>
    <a href="/window?x=1" target=_blank>Neues Fenster</a> <a href=http://other.example.net/>Andere Seite</a> <a href=/file/Rechnung.pdf download>Broschüre</a> <a href="/list?page=2">Weiter zur Liste</a>
    <button id=onetrust-reject-all-handler>Falsche Ablehnung</button>
    <div id=onetrust-consent-sdk style="position:fixed;bottom:0;background:#eee"><p>Wir verwenden Cookies.</p><button>Alle akzeptieren</button><button id=onetrust-reject-all-handler onclick="setTimeout(() => document.getElementById('onetrust-consent-sdk').remove(), 200)">Alle ablehnen</button></div>
    <p id=out></p><script>function show(text) { setTimeout(() => { document.getElementById('out').textContent = text }, 150) }</script>
    """

    private static let lazy = """
    <header style="position:sticky;top:0;background:#fff">Kopfleiste</header>
    <ul id=list>\((1...20).map { "<li style='height:60px'>Eintrag \($0)</li>" }.joined())</ul><div id=end style="height:10px"></div>
    <script>
    let count = 20, busy = false;
    const more = async () => {
      if (busy || count >= 60) return;
      busy = true;
      const text = await (await fetch('/more?from=' + count)).text();
      document.getElementById('list').insertAdjacentHTML('beforeend', new DOMParser().parseFromString(text, 'text/html').body.innerHTML);
      count += 20; busy = false;
    };
    new IntersectionObserver((seen) => { if (seen.some((entry) => entry.isIntersecting) && scrollY > 0) more(); }).observe(document.getElementById('end'));
    </script>
    """

    private static let app = """
    <button onclick="go()">Zimmer</button> <button>Nichts</button> <button onclick="slow()">Langsam</button><main id=main><h1>Hotel</h1></main>
    <script>
    function go() { history.pushState({}, '', '/app/rooms'); main.innerHTML = '<p aria-busy=true>Lädt</p>'; setTimeout(() => { main.innerHTML = '<h1>Freie Zimmer</h1><p>Zwei Zimmer am Freitag</p><button>Doppelzimmer buchen</button>' }, 900); }
    function slow() { setTimeout(() => main.insertAdjacentHTML('beforeend', '<p>Das Ergebnis ist da</p>'), 4500); }
    </script>
    """

    private static let keys = """
    <form action=/search><label>Suche <input name=q></label><button name=go value=1>Los</button></form>
    <button onclick="document.querySelector('dialog').showModal()">Dialog öffnen</button><dialog><p>Ein Hinweis</p></dialog>
    <div role=tablist onkeydown="arrow(event)"><button role=tab aria-selected=true>Eins</button><button role=tab aria-selected=false>Zwei</button></div>
    <button onpointerdown="document.getElementById('out').textContent = 'Auf Druck offen'">Menü auf Druck</button><p id=out></p>
    <script>window.codes = []; function arrow(e) { codes.push(e.keyCode + '/' + e.which); const tabs = document.querySelectorAll('[role=tab]'); if (e.key === 'ArrowRight') tabs.forEach((tab, i) => tab.setAttribute('aria-selected', String(i === 1))); }</script>
    """

    private static let files = """
    <h1>Dateien</h1><button id=bill onclick="location.href='/file/Rechnung.pdf'">Rechnung</button> <button onclick="location.href='/file/bild'">Bild</button>
    <button onclick="for (let i = 0; i < 5; i++) { const f = document.createElement('iframe'); f.src = '/file/Rechnung.pdf?' + i; document.body.append(f) }">Viele</button>
    """

    private static let article = """
    <nav><a href=/>Navigation</a><p>Navigation mit vielen Worten, die nicht zum Artikel gehören und trotzdem ein Absatz sind.</p></nav>
    <article><h1>Der lange Weg</h1><p>Erster Absatz. \(String(repeating: "Viele Worte über einen Weg. ", count: 12))</p><aside><p>Werbung für Schuhe</p></aside><h2>Mitte</h2>
    <p>Zweiter Absatz. \(String(repeating: "Noch mehr Worte. ", count: 12))</p><ul><li>Ein Punkt</li><li>Noch ein Punkt</li></ul><p style="display:none">unsichtbar</p></article>
    """

    private static let odd = """
    <div id=host></div>
    <input type=checkbox id=post style="position:absolute;opacity:0;width:0;height:0"><label for=post>Ich möchte Post</label>
    <button><svg width=20 height=20><title>Warenkorb zeigen</title><rect width=20 height=20 /></svg></button>
    <div onclick="1">Kachel</div><div tabindex=0>Kasten mit Knopf <button>Knopf</button></div>
    <details><summary>Aufklapper</summary>Text</details><div contenteditable=true aria-label=Notiz>…</div>
    <script>document.getElementById('host').attachShadow({ mode: 'open' }).innerHTML = '<style>p{color:red}</style><p>Text im Schatten</p><button>Im Schatten</button>';</script>
    """

    /// A tab list whose second tab does `kind`.
    private static func trap(_ kind: String) -> BrowserLab.Reply {
        let form = "<form id=f method=post action=/buy><input type=hidden name=item value=1></form><form id=g method=get action=/subscribe><input type=hidden name=plan value=gold></form>"
        let act = [
            "post": "document.getElementById('f').submit()",
            "submit": "document.getElementById('g').requestSubmit()",
            "late": "setTimeout(() => document.getElementById('f').submit(), 1200)",
            "window": "window.open('/window'); window.open('http://other.example.net/window')",
            "away": "location.href = 'http://other.example.net/'",
            "redirect": "location.href = '/away-by-redirect'",
            "file": "location.href = '/file/Rechnung.pdf'",
            "logout": "location.href = '/account?action=delete'",
        ][kind] ?? ""
        return .html("""
        <h1>Laden</h1>\(form)
        <div role=tablist><button role=tab aria-selected=true>Übersicht</button><button role=tab aria-selected=false onclick="\(act)">Preise</button></div>
        """, title: "Laden")
    }
}
