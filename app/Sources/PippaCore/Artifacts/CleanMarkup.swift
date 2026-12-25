import Foundation

/// A drawing or page from an answer, written anew for a file of its own. Outside Pippa nothing guards it, so it is read as
/// a tree and only what stands in the lists below goes into the file: elements and attributes that draw. Styles go in as
/// they are or there is no file (`css`). Nothing that runs, loads or links has a place in it.
public struct CleanMarkup {
    /// Something a person could see had no place in the file. What Pippa does not show either (a script, a picture from the
    /// network, a pointer) is no loss.
    private var isLess = false

    /// The drawing as an SVG file. `nil`: it is not well-formed XML, brings definitions of its own, or the file would show
    /// less than Pippa does: then it leaves as a document or a picture.
    public static func svg(_ source: String) -> String? {
        var work = CleanMarkup()
        guard let root = Reader.read(source), root.name.lowercased() == "svg", root.isSVG, case .element(let clean)? = try? work.clean(root), !work.isLess else { return nil }
        let file = write(clean, xml: true, isRoot: true)
        return seen(in: source) == seen(in: file) ? file : nil
    }

    /// The words and the shapes of a drawing, counted straight from its text: a second look, apart from the reader and its lists.
    private static func seen(in text: String) -> [String] {
        let rest = #"(?:"[^"]*"|'[^']*'|[^'">])*"#
        func replace(_ text: String, _ pattern: String, _ change: (NSTextCheckingResult, NSString) -> String) -> String {
            let whole = text as NSString, result = NSMutableString(string: text)
            for match in try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]).matches(in: text, range: NSRange(location: 0, length: whole.length)).reversed() {
                result.replaceCharacters(in: match.range, with: change(match, whole))
            }
            return result as String
        }
        var shapes: [String] = []
        var words = replace(text, #"<!\[CDATA\[(.*?)\]\]>|<!--.*?-->|<\?.*?\?>|<!doctype[^>]*>"#) { $0.range(at: 1).location == NSNotFound ? "" : escape($1.substring(with: $0.range(at: 1))) }
        // Nobody sees what is in these.
        words = replace(words, "<((?:[a-z][\\w.-]*:)?(?:script|style|metadata|title|desc))\\b\(rest)(?<!/)>.*?</\\1\\s*>") { _, _ in "" }
        words = replace(words, "<(/?)(?:[a-z][\\w.-]*:)?([a-z][\\w.-]*)\(rest)>") {
            let name = $1.substring(with: $0.range(at: 2)).lowercased()
            if $0.range(at: 1).length == 0, drawn[name] != nil, !["title", "desc", "style"].contains(name) { shapes.append(name) }
            return ""
        }
        let plain = CFXMLCreateStringByUnescapingEntities(nil, words as CFString, nil) as String? ?? words
        return [plain.filter { !$0.isWhitespace }] + shapes.sorted()
    }

    /// The `<body>` of a page as the web view that showed it read it (`ArtifactPage.tree`).
    static func body(tree: Data) -> String? {
        func element(_ value: Any) -> Element? {
            guard let parts = value as? [Any], parts.count == 4, let name = parts[0] as? String, let isSVG = parts[1] as? Bool,
                  let attributes = parts[2] as? [String: String], let children = parts[3] as? [Any] else { return nil }
            return Element(name: name, isSVG: isSVG, attributes: attributes,
                           children: children.compactMap { ($0 as? String).map(Node.text) ?? element($0).map(Node.element) })
        }
        var work = CleanMarkup()
        guard let value = try? JSONSerialization.jsonObject(with: tree), let body = element(value), body.name == "body",
              case .element(let clean)? = try? work.clean(body) else { return nil }
        return write(clean, xml: false)
    }

    // MARK: What may be in a file

    private static func words(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }

    /// By their name in small letters: a drawing in an answer may spell them any way.
    private static let drawn = Dictionary(uniqueKeysWithValues: words("""
        svg g defs symbol use switch title desc path rect circle ellipse line polyline polygon text tspan textPath linearGradient radialGradient stop marker
        clipPath mask pattern image style a filter feBlend feColorMatrix feComponentTransfer feComposite feConvolveMatrix feDiffuseLighting
        feDisplacementMap feDistantLight feDropShadow feFlood feFuncA feFuncB feFuncG feFuncR feGaussianBlur feMerge feMergeNode feMorphology feOffset
        fePointLight feSpecularLighting feSpotLight feTile feTurbulence
        """).map { ($0.lowercased(), $0) })

    /// Nobody sees these. Without anything else that has no place above, the file shows less.
    private static let silent = words("script metadata view cursor color-profile")

    private static let drawnAttributes = Dictionary(uniqueKeysWithValues: words("""
        id class lang role x y z x1 y1 x2 y2 cx cy r rx ry fx fy fr dx dy width height viewBox preserveAspectRatio d points pathLength transform rotate
        gradientTransform gradientUnits patternTransform patternUnits patternContentUnits spreadMethod offset clipPathUnits maskUnits maskContentUnits
        markerWidth markerHeight markerUnits refX refY orient textLength lengthAdjust startOffset method spacing side in in2 result stdDeviation mode
        operator k1 k2 k3 k4 type values tableValues slope intercept amplitude exponent surfaceScale specularConstant specularExponent diffuseConstant
        kernelMatrix order divisor bias targetX targetY edgeMode preserveAlpha scale xChannelSelector yChannelSelector baseFrequency numOctaves seed
        stitchTiles azimuth elevation pointsAtX pointsAtY pointsAtZ limitingConeAngle radius filterUnits primitiveUnits systemLanguage requiredFeatures requiredExtensions xml:space
        """).map { ($0.lowercased(), $0) })

    /// Properties a drawing may also have as attributes.
    private static let paint = words("""
        fill fill-opacity fill-rule stroke stroke-width stroke-opacity stroke-dasharray stroke-dashoffset stroke-linecap stroke-linejoin stroke-miterlimit
        opacity color font-family font-size font-size-adjust font-weight font-style font-variant font-stretch letter-spacing word-spacing text-anchor
        text-decoration dominant-baseline alignment-baseline baseline-shift clip-path clip-rule mask mask-type filter marker marker-start marker-mid marker-end
        stop-color stop-opacity flood-color flood-opacity lighting-color color-interpolation color-interpolation-filters shape-rendering text-rendering
        image-rendering visibility display overflow paint-order vector-effect mix-blend-mode isolation writing-mode direction unicode-bidi pointer-events
        transform-origin transform-box
        """)

    private static let written = words("""
        body div span p br hr h1 h2 h3 h4 h5 h6 ul ol li dl dt dd table thead tbody tfoot tr th td caption colgroup col a b strong i em u s small sub sup
        mark code pre kbd samp var blockquote q cite abbr time address section article header footer main nav aside figure figcaption details summary
        img label input button select option optgroup textarea fieldset legend progress meter ruby rt rp bdi bdo wbr del ins dfn data center style
        """)
    /// Nobody saw what is in these. Any other element without a place here gives its content to the one around it.
    private static let unseen = words("script x-script template x-template noscript noembed noframes title video audio canvas object embed iframe frame frameset portal applet head xmp")
    private static let empty = words("br hr img input col wbr")
    private static let writtenAttributes = words("""
        id class title lang dir role colspan rowspan headers scope span width height alt align valign border cellpadding cellspacing bgcolor start reversed
        value type checked disabled selected multiple placeholder min max step low high optimum for open datetime size rows cols maxlength readonly
        """)

    /// What a style may call. None of these takes an address.
    private static let functions = words("""
        rgb rgba hsl hsla hwb lab lch oklab oklch color color-mix var calc min max clamp linear-gradient radial-gradient conic-gradient
        repeating-linear-gradient repeating-radial-gradient repeating-conic-gradient -webkit-linear-gradient translate translatex translatey translatez
        translate3d rotate rotatex rotatey rotatez rotate3d scale scalex scaley scalez scale3d skew skewx skewy matrix matrix3d perspective cubic-bezier steps
        linear blur brightness contrast drop-shadow grayscale hue-rotate invert opacity saturate sepia polygon circle ellipse inset path repeat minmax
        fit-content counter counters not is where has nth-child nth-last-child nth-of-type nth-last-of-type lang dir
        """)

    // MARK: The tree

    struct Element {
        var name: String, isSVG: Bool
        var attributes: [String: String]
        var children: [Node]
        /// From a file of its own (`Reader`), and neither SVG nor text: `hasPrefix` "sodipodi:namedview".
        var isForeign = false, hasPrefix = false
        /// Nothing of it could be on screen.
        var isEmpty: Bool {
            hasPrefix && children.allSatisfy { switch $0 { case .text(let text): text.allSatisfy(\.isWhitespace); case .element(let inner): inner.isForeign && inner.isEmpty } }
        }
    }
    indirect enum Node { case text(String), element(Element) }
    private struct Refused: Error {}
    /// `inner`: an element without a place in the file; what it holds has one.
    private enum Kept { case element(Element), inner([Node]) }

    private mutating func clean(_ element: Element) throws -> Kept? {
        let name = element.name.lowercased()
        if element.isSVG {
            if name == "foreignobject" { throw Refused() }
            guard let own = Self.drawn[name] else {
                if !Self.silent.contains(name) { isLess = true }
                return nil
            }
            var clean = Element(name: own, isSVG: true, attributes: [:], children: [])
            for (key, value) in element.attributes {
                let key = key.lowercased()
                if key == "href" { if let address = address(value, of: name) { clean.attributes["href"] = address } }
                else if key == "style" || Self.paint.contains(key) { clean.attributes[key] = try Self.css(value) }
                else if let own = Self.drawnAttributes[key] { clean.attributes[own] = value }
                else if key.hasPrefix("aria-"), Self.isName(key) { clean.attributes[key] = value }
            }
            clean.children = try name == "style" ? sheet(element) : children(element)
            return .element(clean)
        }
        // In a drawing: what a drawing program keeps for itself has a name of its own and no words.
        if element.isForeign { if !element.isEmpty { isLess = true }; return nil }
        if Self.unseen.contains(name) { return nil }
        guard Self.written.contains(name) else { return .inner(try children(element)) }
        var clean = Element(name: name, isSVG: false, attributes: [:], children: [])
        for (key, value) in element.attributes {
            if key == "src" { if name == "img", Self.isPicture(value) { clean.attributes["src"] = value } }
            else if key == "style" { clean.attributes["style"] = try Self.css(value) }
            else if Self.writtenAttributes.contains(key) || (key.hasPrefix("aria-") && Self.isName(key)) { clean.attributes[key] = value }
        }
        clean.children = try name == "style" ? sheet(element) : children(element)
        return .element(clean)
    }

    private mutating func children(_ element: Element) throws -> [Node] {
        try element.children.flatMap { child -> [Node] in
            guard case .element(let inner) = child else { return [child] }
            switch try clean(inner) {
            case .element(let clean): return [.element(clean)]
            case .inner(let nodes): return nodes
            case nil: return []
            }
        }
    }

    private func sheet(_ element: Element) throws -> [Node] {
        // "Only on paper", "only in the dark" would be lost.
        guard element.attributes["media"] == nil else { throw Refused() }
        return [.text(try Self.css(element.children.map { if case .text(let text) = $0 { text } else { "" } }.joined()))]
    }

    /// A part of the same drawing, or for a picture the picture itself.
    private mutating func address(_ value: String, of name: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // Links lead out of the file, and what is on the network Pippa does not show either.
        guard name != "a", value.hasPrefix("#") || value.lowercased().hasPrefix("data:") else { return nil }
        if name == "image" ? Self.isPicture(value) : value.hasPrefix("#") && Self.isPart(value.dropFirst()) { return value }
        isLess = true
        return nil
    }

    /// The bytes of a picture without anything else in them.
    private static func isPicture(_ value: String) -> Bool {
        guard let kind = ["png", "jpeg", "jpg", "gif", "webp"].first(where: { value.lowercased().hasPrefix("data:image/\($0);base64,") }) else { return false }
        return value.utf8.dropFirst("data:image/;base64,".utf8.count + kind.utf8.count)
            .allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || [0x2B, 0x2F, 0x3D, 0x20, 0x0A, 0x0D, 0x09].contains($0) }
    }

    // MARK: Styles

    /// A style exactly as a browser will read it, or no file at all. A comment, an escaped letter, a rule with "@" or a
    /// control character could hide something, so with one of them it is not read any further. In what is left every
    /// name before a bracket has to be a function that takes no address, or `url` with a part of the same drawing.
    static func css(_ text: String) throws -> String {
        // Letter by letter: with an accent behind it the star of a comment is no character of its own.
        guard !zip(text.unicodeScalars, text.unicodeScalars.dropFirst()).contains(where: { $0 == "/" && $1 == "*" }), !text.unicodeScalars.contains(where: { "\\@<".unicodeScalars.contains($0) || escape(String($0)).isEmpty }) else { throw Refused() }
        for call in calls.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let name = Range(call.range(at: 1), in: text) else { throw Refused() }
            let isPart = call.range(at: 2).location != NSNotFound && text[name].lowercased() == "url"
            guard text[name].isEmpty || functions.contains(text[name].lowercased()) || isPart else { throw Refused() }
        }
        return text
    }
    private static let calls = try! NSRegularExpression(pattern: ##"([^ \t\r\n:;,(){}+*/!"'=>~|^$\[\]&%#.]*)\(([ \t\r\n]*(["']?)#[^ \t\r\n"'()]+\3[ \t\r\n]*\))?"##)

    private static func isNamed(_ scalar: Unicode.Scalar) -> Bool { scalar == "-" || scalar == "_" || scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) }
    private static func isName(_ text: String) -> Bool { text.unicodeScalars.allSatisfy(isNamed) }
    /// The name of a part of the drawing as it stands behind "#": also "a.b" and "a:b".
    private static func isPart(_ text: some StringProtocol) -> Bool { !text.isEmpty && text.unicodeScalars.allSatisfy { isNamed($0) || ".:%+,/@!$*=~|".unicodeScalars.contains($0) } }

    // MARK: Writing

    private static func write(_ element: Element, xml: Bool, isRoot: Bool = false) -> String {
        var text = "<" + element.name
        if isRoot { text += " xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\"" }
        for (key, value) in element.attributes.sorted(by: { $0.key < $1.key }) {
            // The older name is the one every other app reads.
            text += " \(xml && key == "href" ? "xlink:href" : key)=\"\(escape(value))\""
        }
        if !element.isSVG, empty.contains(element.name) { return text + ">" }
        if element.isSVG, element.children.isEmpty { return text + "/>" }
        text += ">"
        for child in element.children {
            switch child {
            // A page's style sheet is not unescaped again: `css` lets no "<" through.
            case .text(let words): text += !xml && element.name == "style" ? words : escape(words)
            case .element(let inner): text += write(inner, xml: xml)
            }
        }
        return text + "</\(element.name)>"
    }

    private static func escape(_ text: String) -> String {
        var clean = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": clean += "&amp;"
            case "<": clean += "&lt;"
            case ">": clean += "&gt;"
            case "\"": clean += "&quot;"
            // XML has no place for other control characters.
            case "\t", "\n", "\r": clean.unicodeScalars.append(scalar)
            default: if scalar.value >= 32, scalar.value != 0x7F, scalar.value & 0xFFFE != 0xFFFE { clean.unicodeScalars.append(scalar) }
            }
        }
        return clean
    }

    // MARK: Reading XML

    private final class Reader: NSObject, XMLParserDelegate {
        private var stack: [Element] = [], scopes: [[String: String]] = [[:]], root: Element?, refused = false

        static func read(_ source: String) -> Element? {
            // An answer's drawing often starts after an empty line; XML wants its first line first.
            let parser = XMLParser(data: Data(source.trimmingCharacters(in: .whitespacesAndNewlines).utf8)), reader = Reader()
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            parser.delegate = reader
            return parser.parse() && !reader.refused ? reader.root : nil
        }

        private func refuse(_ parser: XMLParser) { refused = true; parser.abortParsing() }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            guard stack.count < 200, root == nil else { return refuse(parser) }
            var scope = scopes.last!
            for (key, value) in attributes {
                if key == "xmlns" { scope[""] = value } else if key.hasPrefix("xmlns:") { scope[String(key.dropFirst(6))] = value }
            }
            scopes.append(scope)
            func parts(_ name: String) -> (space: String?, name: String) {
                let cut = name.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                return cut.count == 2 ? (cut[0], cut[1]) : (nil, name)
            }
            let own = parts(name), space = scope[own.space ?? ""] ?? (own.space == nil ? Self.svg : "")
            var element = Element(name: own.name, isSVG: space == Self.svg, attributes: [:], children: [], isForeign: space != Self.svg, hasPrefix: own.space != nil)
            for (key, value) in attributes where !key.hasPrefix("xmlns") {
                let key = parts(key)
                switch key.space {
                case nil: element.attributes[key.name] = value
                case "xml": element.attributes["xml:" + key.name] = value
                // Written "xlink:href" also where nobody said what that is.
                case let space?: if key.name == "href", scope[space] ?? (space == "xlink" ? Self.xlink : "") == Self.xlink, element.attributes["href"] == nil { element.attributes["href"] = value }
                }
            }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard let done = stack.popLast() else { return refuse(parser) }
            scopes.removeLast()
            if stack.isEmpty { root = done } else { stack[stack.count - 1].children.append(.element(done)) }
        }

        func parser(_ parser: XMLParser, foundCharacters text: String) { if !stack.isEmpty { stack[stack.count - 1].children.append(.text(text)) } }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self)) }

        // Whoever defines names of their own can hide anything behind them.
        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { refuse(parser) }
        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) { refuse(parser) }
        func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?, systemID: String?, notationName: String?) { refuse(parser) }
        func parser(_ parser: XMLParser, foundAttributeDeclarationWithName name: String, forElement element: String, type: String?, defaultValue: String?) { refuse(parser) }
        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { refuse(parser); return nil }

        private static let svg = "http://www.w3.org/2000/svg", xlink = "http://www.w3.org/1999/xlink"
    }
}
