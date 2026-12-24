import Foundation

/// The page an SVG drawing or HTML from an answer is shown in. The answer may carry text from an email or a website, so
/// the page gets nothing to act with: no scripts, no network, no forms, no links out. The web view that shows it blocks
/// the same things a second time.
public enum ArtifactPage {
    public static let rootID = "pippa-artifact"

    static let policy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; "
        + "form-action 'none'; base-uri 'none'"

    /// `large`: in the panel, where a drawing takes all the room there is.
    public static func html(_ artifact: Artifact, large: Bool = false) -> String {
        document(body: "<body><div id=\"\(rootID)\">\n\(inert(artifact.source))\n</div></body>", large: large && artifact.kind == .svg)
    }

    private static func document(body: String, large: Bool = false) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <style>
        :root { color-scheme: light; --pippa-ground: #fff; --pippa-ink: \(ink); --pippa-line: #e4e4e4; }
        :root[data-pippa-ground=dark] { color-scheme: dark; --pippa-ground: \(darkGround); --pippa-ink: \(darkInk); --pippa-line: #37373d; }
        :root[data-pippa-ground=card] { --pippa-ground: \(cardGround); --pippa-line: #d9d6cf; }
        body { margin: 0; background: var(--pippa-ground); color: var(--pippa-ink); font: 14px/1.5 -apple-system, system-ui, sans-serif; }
        #\(rootID) { padding: 16px; display: flow-root; overflow-wrap: break-word; }
        svg, img { max-width: 100%; height: auto; }
        #\(rootID) > svg { display: block; margin: 0 auto; }
        table { border-collapse: collapse; } th, td { padding: 6px 10px; border-bottom: 1px solid var(--pippa-line); text-align: left; }
        x-script, x-template { display: none; }
        \(large ? largeDrawing : "")
        </style></head>\(body)</html>
        """
    }

    /// The drawing whole and centred, as large as the view is.
    private static let largeDrawing = """
    html, body { height: 100%; } #\(rootID) { box-sizing: border-box; height: 100%; display: flex; align-items: center; justify-content: center; }
    #\(rootID) > svg { width: 100%; height: 100%; margin: 0; }
    """

    /// Tags that load, embed, redirect or run something, renamed so the parser sees unknown elements. `<link>` matters
    /// most: a content security policy does not stop its DNS lookups and early connections. A `<template>` could open a tree of
    /// its own (`shadowrootmode`), where `dress` finds no link.
    static func inert(_ source: String) -> String {
        source.replacingOccurrences(of: #"<(/?)(?=(?:link|meta|base|script|template|iframe|frame|frameset|object|embed|portal)(?![a-z0-9-]))"#,
                                    with: "<$1x-", options: [.regularExpression, .caseInsensitive])
    }

    /// A drawing as a file of its own, as shut as in Pippa: opened in a browser, it runs and fetches nothing either. `nil`
    /// where that cannot be promised (`CleanMarkup.svg`): then it leaves only as a picture or a document.
    public static func file(svg artifact: Artifact) -> String? { CleanMarkup.svg(artifact.source) }

    /// The same for a page, from what the shut web view made of it (`tree`). It brings its policy along as well.
    public static func file(tree: String) -> String? { CleanMarkup.body(tree: Data(tree.utf8)).map { document(body: $0) } }

    /// Pippa's own script: the page as `[name, is SVG, attributes, children]`, a text as a string. The page's elements
    /// may be named like properties ("attributes"), so nothing is asked of them directly.
    public static let tree = """
    const own = (type, name) => { const get = Object.getOwnPropertyDescriptor(type.prototype, name).get; return (node) => get.call(node); };
    const name = own(Element, 'localName'), space = own(Element, 'namespaceURI'), attributes = own(Element, 'attributes');
    const children = own(Node, 'childNodes'), type = own(Node, 'nodeType'), data = own(CharacterData, 'data');
    const walk = (node) => [name(node), space(node) === 'http://www.w3.org/2000/svg',
        Object.fromEntries([...attributes(node)].map((a) => [a.namespaceURI === 'http://www.w3.org/1999/xlink' ? a.localName : a.name, a.value])),
        [...children(node)].map((child) => type(child) === 1 ? walk(child) : type(child) === 3 ? data(child) : null).filter((child) => child !== null)];
    return JSON.stringify(walk(document.body));
    """

    // MARK: Nothing leads out of it

    /// Pippa's own script, run apart from the page as soon as it has loaded: takes every address out of it, for pressing a
    /// link already looks its address up. A page may name its parts like what a script asks for (`<img name="querySelectorAll">`,
    /// `<input name="removeAttribute">` in a form), so nothing is asked of the page or its elements directly, and the names
    /// that could stand in the way of the scripts after this one go too. Says "shut" at its end; `isShut` does not take its word.
    public static let shut = """
    const read = (type, name) => { const get = Object.getOwnPropertyDescriptor(type.prototype, name).get; return (node) => get.call(node); };
    const name = read(Element, 'localName'), space = read(Element, 'namespaceURI'), attributes = read(Element, 'attributes');
    const { removeAttributeNode, setAttribute, closest, remove } = Element.prototype;
    const addresses = new Set('href src srcset imagesrcset action formaction ping poster background data cite longdesc usemap manifest profile codebase classid archive lowsrc dynsrc'.split(' '));
    // These are read, not followed.
    const words = /^(alt|title|placeholder|value|label|content|summary|abbr|class|id|style|aria-.*|xmlns.*)$/;
    for (const el of [...Document.prototype.querySelectorAll.call(document, '*')]) {
        const own = name(el).toLowerCase(), isDrawn = space(el) === 'http://www.w3.org/2000/svg' && own !== 'a', isPicture = /^(img|image|feimage)$/.test(own);
        if (own === 'meta') continue;
        // An animation could bring an address back.
        if (/^(set|animate)/.test(own) && [...attributes(el)].some((a) => a.localName === 'attributeName' && /href/i.test(a.value))) { remove.call(el); continue; }
        for (const attribute of [...attributes(el)]) {
            const key = attribute.localName.toLowerCase().split(':').pop(), value = attribute.value.trim();
            // A part of the same drawing, or a picture's own bytes.
            const isInside = (isDrawn && key === 'href' && value.startsWith('#')) || (isPicture && /^(href|src)$/.test(key) && /^data:image\\//i.test(value));
            if (addresses.has(key) ? !isInside : (!words.test(attribute.name) && /^([a-z][a-z0-9+.-]*:)?\\/\\//i.test(value))
                || (key === 'attributename' && /href/i.test(value)) || (key === 'name' && /^(img|form)$/.test(own)) || (key === 'id' && own === 'img' && closest.call(el, 'form'))) removeAttributeNode.call(el, attribute);
        }
        // Out of its form, a field no longer stands in for what the form itself can do.
        if (/^(button|fieldset|input|output|select|textarea)$/.test(own)) setAttribute.call(el, 'form', '');
    }
    return 'shut';
    """

    /// The second look, made another way: every element that is there now, with its attributes as `[name, value]`.
    static let look = """
    const walker = Document.prototype.createTreeWalker.call(document, document, NodeFilter.SHOW_ELEMENT), found = [];
    const { getAttributeNames, getAttribute } = Element.prototype;
    const ask = (name) => Object.getOwnPropertyDescriptor(Element.prototype, name).get;
    const local = ask('localName'), space = ask('namespaceURI'), tree = ask('shadowRoot');
    while (TreeWalker.prototype.nextNode.call(walker)) {
        const el = Object.getOwnPropertyDescriptor(TreeWalker.prototype, 'currentNode').get.call(walker);
        found.push([local.call(el), space.call(el) ?? '', tree.call(el) ? 'tree' : '', ...getAttributeNames.call(el).flatMap((key) => [key, (getAttribute.call(el, key) ?? '').trim().slice(0, 300)])]);
    }
    return JSON.stringify(found);
    """

    /// Whether what `look` saw leads nowhere: no address on any element, nothing that loads or embeds, no tree of its own.
    static func isShut(_ seen: String) -> Bool {
        guard let all = try? JSONSerialization.jsonObject(with: Data(seen.utf8)) as? [[String]], all.contains(where: { $0.first == "body" }) else { return false }
        let embeds: Set<String> = ["script", "link", "base", "template", "iframe", "frame", "frameset", "object", "embed", "applet", "portal"]
        let text: Set<String> = ["alt", "title", "placeholder", "value", "label", "content", "summary", "abbr", "class", "id", "style"]
        return all.allSatisfy { element in
            guard element.count >= 3, element.count % 2 == 1, element[2].isEmpty, !embeds.contains(element[0].lowercased()) else { return false }
            let name = element[0].lowercased(), isDrawn = element[1].hasSuffix("/2000/svg") && name != "a"
            return stride(from: 3, to: element.count, by: 2).allSatisfy { place in
                let full = element[place].lowercased(), key = full.split(separator: ":").last.map(String.init) ?? full, value = element[place + 1].lowercased()
                switch key {
                case "href", "src", "poster", "background", "data":
                    return (isDrawn && key == "href" && value.hasPrefix("#")) || (["img", "image", "feimage"].contains(name) && ["href", "src"].contains(key) && value.hasPrefix("data:image/"))
                case "action", "formaction", "ping", "srcset", "imagesrcset", "usemap", "cite", "longdesc", "manifest", "codebase", "archive": return false
                case "attributename": return !value.contains("href")
                case "http-equiv" where name == "meta": return ["content-security-policy", "x-dns-prefetch-control"].contains(value)
                default:
                    if text.contains(full) || full.hasPrefix("aria-") || full.hasPrefix("xmlns") { return true }
                    return !value.hasPrefix("//") && value.range(of: "^[a-z][a-z0-9+.-]*://", options: .regularExpression) == nil
                }
            }
        }
    }

    /// In place of a page that could not be shut: its picture, and nothing else.
    static func still(_ png: Data?, width: Double) -> String {
        document(body: "<body><div id=\"\(rootID)\" style=\"padding:0\">" + (png.map { "<img alt=\"\" width=\"\(Int(width))\" src=\"data:image/png;base64,\($0.base64EncodedString())\">" } ?? "") + "</div></body>")
    }

    // MARK: Dark windows

    static let ink = "#202735", darkInk = "#edf1f7", darkGround = "#17171a", cardGround = "#f1f0ec"

    /// Pippa's own script, run apart from the page and with nothing from it: gives the page its ground and every text
    /// without a colour an ink that reads on what lies under it. What the drawing coloured itself keeps its colour. In a
    /// dark window (`dark`), a drawing whose own colours would be lost on a dark ground stands on a quiet light one
    /// instead. Returns the ground: "light", "dark" or "card". Runs again when the window changes.
    public static let dress = """
    const root = document.documentElement, SVG = 'http://www.w3.org/2000/svg';
    const inks = { dark: 'rgb(32, 39, 53)', light: 'rgb(237, 241, 247)' };
    const pen = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
    const known = new Map();
    // Any CSS colour as [r, g, b, alpha].
    const read = (text) => {
        if (!known.has(text)) {
            pen.canvas.width = pen.canvas.height = 1;
            pen.fillStyle = text; pen.fillRect(0, 0, 1, 1);
            const c = pen.getImageData(0, 0, 1, 1).data;
            known.set(text, [c[0], c[1], c[2], c[3] / 255]);
        }
        return known.get(text);
    };
    const over = (top, under, alpha = 1) => { const a = top[3] * alpha; return [0, 1, 2].map((i) => top[i] * a + under[i] * (1 - a)).concat(1); };
    const light = (c) => { const [r, g, b] = c.map((v) => { v /= 255; return v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }); return .2126 * r + .7152 * g + .0722 * b; };
    const contrast = (a, b) => { const x = light(a), y = light(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); };
    const inkOn = (ground) => contrast(read(inks.dark), ground) >= contrast(read(inks.light), ground) ? inks.dark : inks.light;
    const isOurs = (text) => text === inks.dark || text === inks.light;
    // The colours of a gradient, averaged.
    const average = (colours) => colours.length ? [0, 1, 2, 3].map((i) => colours.reduce((sum, c) => sum + c[i], 0) / colours.length) : null;
    const gradient = (text) => average((text.match(/(rgba?|color|hsla?|oklch|oklab|lab|lch)\\([^()]*\\)|#[0-9a-f]{3,8}/gi) ?? []).map(read));
    const hasText = (el) => [...el.childNodes].some((n) => n.nodeType === 3 && n.data.trim());

    const marks = [];
    const mark = (el, property, value) => { marks.push([el, property, el.style.getPropertyValue(property)]); el.style.setProperty(property, value); };
    const wipe = () => { for (const [el, property, before] of marks.splice(0).reverse()) before ? el.style.setProperty(property, before) : el.style.removeProperty(property); };

    // White paper a page or drawing brought along. It is not one of its colours: in a dark window it is the quiet light card.
    const papers = () => {
        const room = document.getElementById('pippa-artifact').getBoundingClientRect(), found = [];
        const isPaper = (colour, box) => colour && colour[3] > .95 && Math.max(...colour.slice(0, 3)) - Math.min(...colour.slice(0, 3)) < 12 && light(colour) > .82
            && box.width >= (room.width - 32) * .9 && box.height >= (room.height - 32) * .9;
        for (const el of [document.body, ...document.querySelectorAll('body *')].slice(0, 200)) {
            if (el.namespaceURI !== SVG || el.localName === 'svg') {
                const style = getComputedStyle(el);
                if (el.id !== 'pippa-artifact' && style.backgroundImage === 'none' && isPaper(read(style.backgroundColor), el.getBoundingClientRect())) found.push([el, 'background-color']);
            } else if (el.localName === 'rect' && !el.closest('defs,clipPath,mask,pattern,symbol')) {
                // Behind everything else in its drawing, and as large.
                const svg = el.ownerSVGElement.getBoundingClientRect(), box = el.getBoundingClientRect();
                const fill = getComputedStyle(el).fill;
                if (fill !== 'none' && !fill.startsWith('url') && box.width >= svg.width * .95 && box.height >= svg.height * .95 && isPaper(read(fill), { width: 1e6, height: 1e6 })) found.push([el, 'fill']);
            }
        }
        return found;
    };

    // A picture with holes, drawn dark: a logo or a formula without a ground.
    const isInkOnly = (image) => {
        try {
            pen.canvas.width = pen.canvas.height = 24;
            pen.clearRect(0, 0, 24, 24); pen.drawImage(image, 0, 0, 24, 24);
            const data = pen.getImageData(0, 0, 24, 24).data;
            let holes = 0, dark = 0, full = 0;
            for (let i = 0; i < data.length; i += 4) {
                if (data[i + 3] < 60) holes++; else { full++; if (light([data[i], data[i + 1], data[i + 2]]) < .12) dark++; }
            }
            return holes > 60 && dark * 2 > full;
        } catch { return false; }
    };

    function drawing(svg, ground, onPage) {
        let lost = 0;
        const all = [...svg.querySelectorAll('path,rect,circle,ellipse,line,polyline,polygon,text,tspan,image,use')]
            .filter((el) => !el.closest('defs,marker,clipPath,mask,pattern,symbol') && (!/^(text|tspan)$/.test(el.localName) || hasText(el)));
        // Too much to look at one by one: the light ground it was drawn for.
        if (all.length > 800) return onPage ? 1e6 : 0;
        // What has no fill of its own shows a colour nobody else uses.
        const probe = 'rgb(1, 2, 3)', unset = !svg.hasAttribute('fill') && !svg.style.fill && getComputedStyle(svg).fill === 'rgb(0, 0, 0)';
        const before = svg.style.fill;
        if (unset) svg.style.fill = probe;
        const things = all.map((el) => {
            const style = getComputedStyle(el), box = el.getBoundingClientRect(), text = el.localName === 'text' || el.localName === 'tspan';
            const paint = (value) => {
                if (!value || value === 'none') return null;
                const reference = value.match(/url\\(["']?#([^"')]+)/);
                if (reference) return average([...(document.getElementById(reference[1])?.querySelectorAll('stop') ?? [])].map((s) => read(getComputedStyle(s).stopColor))) ?? [128, 128, 128, 1];
                return read(value);
            };
            const alpha = parseFloat(style.opacity) || 0;
            const stroke = parseFloat(style.strokeWidth) > 0 ? style.stroke : 'none';
            return { el, box, text, isImage: el.localName === 'image' || el.localName === 'use', size: parseFloat(style.fontSize),
                     x: box.left + box.width / 2, y: box.top + box.height / 2,
                     fill: paint(style.fill), fillAlpha: alpha * (parseFloat(style.fillOpacity) || 0), fillFree: style.fill === probe || isOurs(style.fill),
                     stroke: paint(stroke), strokeAlpha: alpha * (parseFloat(style.strokeOpacity) || 0), strokeFree: isOurs(stroke),
                     hidden: style.visibility === 'hidden' || style.display === 'none' || (box.width === 0 && box.height === 0) || alpha === 0 };
        }).filter((thing) => !thing.hidden);
        // Shapes and lines without a colour were drawn in one ink, so they keep one: a bar and its swatch in the key belong
        // together, whatever each of them stands on. `[element, property, the ink that reads there]`.
        const plain = [], arrows = [...svg.querySelectorAll('marker *')].filter((el) => getComputedStyle(el).fill === probe);
        let isBlack = false;
        svg.style.fill = before;
        const covers = (shape, x, y) => {
            if (x < shape.box.left || x > shape.box.right || y < shape.box.top || y > shape.box.bottom) return false;
            if (shape.isImage || shape.el.localName === 'rect' || !shape.el.isPointInFill) return true;
            try { return shape.el.isPointInFill(new DOMPoint(x, y).matrixTransform(shape.el.getScreenCTM().inverse())); } catch { return true; }
        };
        things.forEach((thing, index) => {
            // What lies under its middle: the topmost painted shape drawn before it, or the page.
            let under = ground, free = true;
            const below = [];
            for (let i = index - 1; i >= 0; i--) {
                const shape = things[i];
                if (shape.text || !(shape.isImage || (shape.fill && shape.fillAlpha > 0)) || !covers(shape, thing.x, thing.y)) continue;
                below.push(shape);
                if (shape.isImage || shape.fill[3] * shape.fillAlpha > .95) break;
            }
            for (const shape of below.reverse()) {
                if (shape.isImage) { under = [255, 255, 255, 1]; free = false; continue; }
                under = over(shape.fill, under, shape.fillAlpha);
                if (shape.fill[3] * shape.fillAlpha > .75) free = false;
            }
            thing.under = under;
            const lostOnPage = (colour, alpha, least) => free && onPage && contrast(over(colour, under, alpha), under) < least;
            if (thing.isImage) {
                if (free && onPage && thing.el.localName === 'image' && isInkOnly(thing.el)) lost++;
                if (thing.el.localName === 'use' && thing.fillFree) plain.push([thing.el, 'fill', inkOn(under)]);
                return;
            }
            if (thing.text) {
                if (!thing.fill) return;
                if (thing.fillFree) mark(thing.el, 'fill', inkOn(under));
                else if (lostOnPage(thing.fill, thing.fillAlpha, thing.size >= 18 ? 3 : 4.5)) lost++;
                return;
            }
            const line = thing.stroke && thing.strokeAlpha > 0;
            if (line && thing.strokeFree) plain.push([thing.el, 'stroke', inkOn(under)]);
            const lineShows = line && (thing.strokeFree || !lostOnPage(thing.stroke, thing.strokeAlpha, 3));
            const filled = thing.fill && thing.fillAlpha > 0 && thing.box.width > 0 && thing.box.height > 0;
            if (!filled) { if (line && !lineShows) lost++; return; }
            const holds = things.slice(index + 1).some((other) => other.x > thing.box.left && other.x < thing.box.right && other.y > thing.box.top && other.y < thing.box.bottom && covers(thing, other.x, other.y));
            if (thing.fillFree) {
                // Black because nobody said otherwise. With something on it, it has to stay black.
                if (holds) { isBlack = true; if (free && onPage && contrast([0, 0, 0], under) < 1.6) lost++; return; }
                plain.push([thing.el, 'fill', inkOn(under)]);
            } else if (!holds && !lineShows && lostOnPage(thing.fill, thing.fillAlpha, 1.6)) lost++;
        });
        // On a light ground that is the dark one they were drawn in. On a dark one, two inks are one too many.
        const wanted = new Set(plain.map(([, , ink]) => ink)), page = inkOn(ground);
        if (wanted.size > 1 || (isBlack && wanted.has(inks.light))) { if (onPage && page === inks.light) lost++; }
        const one = wanted.size === 1 ? [...wanted][0] : page === inks.dark ? page : null;
        for (const [el, property, ink] of plain) mark(el, property, one ?? ink);
        for (const el of arrows) mark(el, 'fill', one ?? page);
        return lost;
    }

    function paint(name) {
        root.dataset.pippaGround = name;
        const page = { dark: [23, 23, 26, 1], card: [241, 240, 236, 1], light: [255, 255, 255, 1] }[name];
        const line = read(getComputedStyle(root).getPropertyValue('--pippa-line').trim()).join();
        // Whether the page painted a ground of its own over Pippa's.
        const probe = document.createElement('div');
        probe.style.cssText = 'display:none;background:var(--pippa-ground)';
        root.append(probe);
        const bare = getComputedStyle(document.body);
        const isOurGround = bare.backgroundColor === getComputedStyle(probe).backgroundColor && bare.backgroundImage === 'none';
        probe.remove();
        let lost = 0;
        // `under`: the colour behind the element; `onPage`: it is still Pippa's ground, not one the page painted.
        const visit = (el, under, onPage) => {
            const style = getComputedStyle(el);
            if (style.display === 'none' || style.visibility === 'hidden') return;
            const own = read(style.backgroundColor), image = style.backgroundImage;
            let ground = under, free = onPage;
            if (el === document.body && isOurGround) ground = page;
            else if (image && image !== 'none') {
                // Behind a photo the page is as it was meant to be.
                const colour = image.includes('gradient(') ? gradient(image) : null;
                ground = colour ? over(colour, over(own, under)) : [255, 255, 255, 1]; free = false;
            } else if (own[3] > 0) { ground = over(own, under); if (own[3] > .75) free = false; }
            if (isOurs(style.color)) {
                const ink = inkOn(ground);
                if (style.color !== ink) mark(el, 'color', ink);
            } else if (free && hasText(el) && contrast(over(read(style.color), ground), ground) < (parseFloat(style.fontSize) >= 18 ? 3 : 4.5)) lost++;
            if (free && !own[3] && ['Top', 'Right', 'Bottom', 'Left'].some((side) => {
                if (!(parseFloat(style['border' + side + 'Width']) > 0) || /^(none|hidden)$/.test(style['border' + side + 'Style'])) return false;
                const colour = read(style['border' + side + 'Color']);
                return colour[3] > .3 && colour.join() !== line && contrast(over(colour, ground), ground) < 1.5;
            })) lost++;
            if (el.localName === 'img' && free && isInkOnly(el)) lost++;
            if (el.namespaceURI === SVG) lost += drawing(el, ground, free);
            else for (const child of el.children) visit(child, ground, free);
        };
        visit(document.body, page, true);
        return lost;
    }

    // A part of the page may have this name.
    if (typeof globalThis.pippaUndress === 'function') globalThis.pippaUndress();
    globalThis.pippaUndress = wipe;
    let name = dark ? 'dark' : 'light';
    // Without a ground of its own the page has Pippa's: that one is no paper.
    root.dataset.pippaGround = name;
    const paper = dark ? papers() : [];
    if (paper.length) {
        name = 'card';
        for (const [el, property] of paper) mark(el, property, 'var(--pippa-ground)');
    }
    const lost = paint(name);
    if (dark && !paper.length && lost > 0) {
        wipe();
        // Drawn for a dark page without saying so: dark is still the better ground.
        if (paint('card') <= lost) name = 'card'; else { wipe(); paint(name); }
    }
    return name;
    """
}
