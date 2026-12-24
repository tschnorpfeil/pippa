import Foundation

/// A conversation as the search sees it.
public struct SearchableConversation: Sendable {
    public var id: String
    public var title: String
    public var updated: Date
    /// The text of each message, in order, with the names of its files.
    public var messages: [String]
    public init(id: String, title: String, updated: Date, messages: [String]) {
        self.id = id; self.title = title; self.updated = updated; self.messages = messages
    }
}

/// One conversation that has every searched word, in its title or in its messages.
public struct ConversationHit: Sendable, Equatable {
    public var id: String
    /// The message with the most of the words, the latest of several; `nil` when only the title has them.
    public var message: Int?
    public var score: Double
}

/// Finds conversations by title and text while the person types: an index of words, built and asked away from the main
/// thread. In memory only; nothing about it is written anywhere.
///
/// Every word of the query must be found, as a whole word, the beginning or (from three letters) the inside of one, or
/// with a typo when there is little else (`WordMatch`).
public actor ConversationSearch {
    private var words = Vocabulary()
    /// Word → the texts it is in, ascending. A text is a title or one message.
    private var places: [[UInt32]] = []
    /// Text → its conversation's number, and which message it is (-1: the title).
    private var owner: [Int32] = [], message: [Int32] = []
    private struct Entry { var id: String; var updated: Date; var alive = true; var texts = 0 }
    private var entries: [Entry] = []
    private var number: [String: Int] = [:]
    private var deadTexts = 0

    public init() {}

    public var count: Int { number.count }

    /// Adds conversations or replaces them. A large library comes in several calls, so a search can go in between.
    public func update(_ conversations: [SearchableConversation]) {
        for conversation in conversations {
            retire(conversation.id)
            let own = entries.count
            entries.append(Entry(id: conversation.id, updated: conversation.updated, texts: conversation.messages.count + 1))
            number[conversation.id] = own
            add(conversation.title, message: -1, to: own)
            for (index, text) in conversation.messages.enumerated() { add(text, message: index, to: own) }
        }
        if deadTexts > 2_000, deadTexts * 3 > owner.count { compact() }
    }

    public func remove(_ ids: [String]) { for id in ids { retire(id); number[id] = nil } }

    /// Only the time changed (the conversation was opened again or pinned): nothing to read anew.
    public func touch(_ id: String, updated: Date) { if let own = number[id] { entries[own].updated = updated } }

    /// The best `limit` conversations, best first, and how many there are.
    public func hits(for query: SearchQuery, limit: Int) -> (hits: [ConversationHit], total: Int) {
        guard !query.isEmpty, !entries.isEmpty else { return ([], 0) }
        let wanted = query.words.count
        var scores = [Float](repeating: 0, count: entries.count * wanted)
        var masks = [UInt8](repeating: 0, count: owner.count)
        for (index, word) in query.words.enumerated() {
            let bit = UInt8(1) << UInt8(index)
            var found = mark(words.matches(word), word: index, of: wanted, bit: bit, &scores, &masks)
            let typos = WordMatch.allowedTypos(word)
            if found < 5, typos > 0 { found += mark(words.misspelt(word, limit: typos), word: index, of: wanted, bit: bit, &scores, &masks) }
            if found == 0 { return ([], 0) }
        }
        var hits: [Int: ConversationHit] = [:]
        for own in entries.indices where entries[own].alive {
            var sum: Float = 0, all = true
            for index in 0..<wanted {
                let score = scores[own * wanted + index]
                if score == 0 { all = false; break }
                sum += score
            }
            guard all else { continue }
            // A misspelt match of today never comes before the word itself from last year.
            let quality = Double(sum) / Double(wanted)
            hits[own] = ConversationHit(id: entries[own].id, message: nil,
                                        score: quality + min(1, quality) * SearchQuery.recency(entries[own].updated, now: query.now))
        }
        let total = hits.count
        // By number for equal scores, so the same words always give the same list.
        let best = hits.sorted { ($0.value.score, $0.key) > ($1.value.score, $1.key) }.prefix(limit)
        var chosen = Dictionary(uniqueKeysWithValues: best.map { ($0.key, (message: Int32(-1), words: 0)) })
        for text in owner.indices where masks[text] != 0 && message[text] >= 0 {
            let own = Int(owner[text]), here = masks[text].nonzeroBitCount
            if let old = chosen[own], here >= old.words { chosen[own] = (message[text], here) }
        }
        return (best.map { own, hit in
            var hit = hit
            if let found = chosen[own], found.message >= 0 {
                hit.message = Int(found.message)
                if found.words == wanted, wanted > 1 { hit.score += 0.3 }
            }
            return hit
        }.sorted { $0.score > $1.score }, total)
    }

    /// Counts the conversations a word reaches.
    private func mark(_ matches: [(word: Int, quality: Float)], word: Int, of wanted: Int, bit: UInt8,
                      _ scores: inout [Float], _ masks: inout [UInt8]) -> Int {
        var reached = 0
        scores.withUnsafeMutableBufferPointer { scores in
            masks.withUnsafeMutableBufferPointer { masks in
                owner.withUnsafeBufferPointer { owner in
                    message.withUnsafeBufferPointer { message in
                        for match in matches {
                            for text in places[match.word] {
                                let text = Int(text), own = Int(owner[text])
                                guard own >= 0 else { continue }
                                let value = message[text] < 0 ? match.quality * SearchQuery.titleWeight : match.quality
                                let cell = own * wanted + word
                                if scores[cell] == 0 { reached += 1 }
                                if value > scores[cell] { scores[cell] = value }
                                masks[text] |= bit
                            }
                        }
                    }
                }
            }
        }
        return reached
    }

    private func add(_ text: String, message number: Int, to own: Int) {
        let id = UInt32(owner.count)
        owner.append(Int32(own)); message.append(Int32(number))
        SearchText.forEachWord(in: text) { word, _ in
            let index = words.index(of: word)
            if index == places.count { places.append([id]) } else if places[index].last != id { places[index].append(id) }
        }
    }

    private func retire(_ id: String) {
        guard let own = number[id] else { return }
        entries[own].alive = false
        deadTexts += entries[own].texts
        // Its texts are side by side: found from the end, where a conversation that just changed is.
        var text = owner.count - 1
        while text >= 0, owner[text] != Int32(own) { text -= 1 }
        while text >= 0, owner[text] == Int32(own) { owner[text] = -1; text -= 1 }
    }

    /// Drops what replaced and deleted conversations left behind.
    private func compact() {
        var kept = [UInt32](repeating: .max, count: owner.count), numbers = [Int32](repeating: -1, count: entries.count)
        var newEntries: [Entry] = []
        for own in entries.indices where entries[own].alive { numbers[own] = Int32(newEntries.count); newEntries.append(entries[own]) }
        var newOwner: [Int32] = [], newMessage: [Int32] = []
        for text in owner.indices where owner[text] >= 0 {
            kept[text] = UInt32(newOwner.count)
            newOwner.append(numbers[Int(owner[text])]); newMessage.append(message[text])
        }
        for word in places.indices { places[word] = places[word].compactMap { kept[Int($0)] == .max ? nil : kept[Int($0)] } }
        owner = newOwner; message = newMessage; entries = newEntries; deadTexts = 0
        number = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($0.element.id, $0.offset) })
    }
}

/// Every different word once, in one block of memory with a zero between them, so all of them are looked through at once.
private struct Vocabulary {
    private var bytes: [UInt8] = [0]
    private var starts: [UInt32] = []
    /// Which letters a word has, one bit each: rules out most words before any typo is counted.
    private var letters: [UInt32] = []
    private var table = [Int32](repeating: -1, count: 1 << 12)

    private func size(_ word: Int) -> Int { Int((word + 1 < starts.count ? starts[word + 1] : UInt32(bytes.count)) - starts[word]) - 1 }

    private static func hash(_ word: UnsafeBufferPointer<UInt8>) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in word { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        return Int(truncatingIfNeeded: hash ^ (hash >> 32))
    }

    private static func letters(_ word: UnsafeBufferPointer<UInt8>) -> UInt32 {
        word.reduce(0) { $0 | (1 << UInt32($1 >= 0x61 && $1 <= 0x7A ? $1 - 0x61 : 26 + $1 % 6)) }
    }

    /// The number of `word`, a new one when it was not there.
    mutating func index(of word: UnsafeBufferPointer<UInt8>) -> Int {
        let mask = table.count - 1
        var slot = Self.hash(word) & mask
        while table[slot] >= 0 {
            let known = Int(table[slot])
            if size(known) == word.count, bytes.withUnsafeBufferPointer({ memcmp($0.baseAddress! + Int(starts[known]), word.baseAddress!, word.count) }) == 0 { return known }
            slot = (slot + 1) & mask
        }
        let new = starts.count
        table[slot] = Int32(new)
        starts.append(UInt32(bytes.count))
        letters.append(Self.letters(word))
        bytes.append(contentsOf: word)
        bytes.append(0)
        if starts.count * 2 > table.count { grow() }
        return new
    }

    private mutating func grow() {
        table = [Int32](repeating: -1, count: table.count * 2)
        let mask = table.count - 1
        for word in starts.indices {
            var slot = bytes.withUnsafeBufferPointer { Self.hash(UnsafeBufferPointer(rebasing: $0[Int(starts[word])..<Int(starts[word]) + size(word)])) } & mask
            while table[slot] >= 0 { slot = (slot + 1) & mask }
            table[slot] = Int32(word)
        }
    }

    /// Words that are, begin with or (from three letters) contain what was typed.
    func matches(_ query: [UInt8]) -> [(word: Int, quality: Float)] {
        var found: [(word: Int, quality: Float)] = []
        bytes.withUnsafeBufferPointer { bytes in
            starts.withUnsafeBufferPointer { starts in
                guard let base = bytes.baseAddress else { return }
                var from = 0, word = 0
                while from < bytes.count, let hit = memmem(base + from, bytes.count - from, query, query.count) {
                    let place = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                    from = place + 1
                    // The words stand in order, so the next hit is in this word or one after it.
                    if word + 1 < starts.count, Int(starts[word + 1]) <= place {
                        var low = word + 1, high = starts.count - 1
                        while low < high { let middle = (low + high + 1) / 2; if Int(starts[middle]) <= place { low = middle } else { high = middle - 1 } }
                        word = low
                    }
                    let start = Int(starts[word]), length = size(word)
                    if place == start {
                        // One letter alone means little: only the letter itself, not everything that begins with it.
                        if query.count > 1 || length == 1 { found.append((word, length == query.count ? WordMatch.exact : WordMatch.start)) }
                        from = start + length
                    } else if query.count >= 3 {
                        found.append((word, WordMatch.inside))
                        from = start + length
                    }
                }
            }
        }
        return found
    }

    /// Words that begin like what was typed, with up to `limit` typos, without the ones `matches` has.
    func misspelt(_ query: [UInt8], limit: Int) -> [(word: Int, quality: Float)] {
        let wanted = query.withUnsafeBufferPointer(Self.letters)
        var found: [(word: Int, quality: Float)] = []
        bytes.withUnsafeBufferPointer { bytes in
            for word in starts.indices where (wanted & ~letters[word]).nonzeroBitCount <= limit {
                let length = size(word)
                guard length >= query.count - limit else { continue }
                let start = Int(starts[word])
                guard let typos = WordMatch.distance(query, UnsafeBufferPointer(rebasing: bytes[start..<start + length]), limit: limit), typos > 0 else { continue }
                found.append((word, typos == 1 ? WordMatch.typo : WordMatch.twoTypos))
            }
        }
        return found
    }
}
