import AppKit
import Combine
import PippaCore
import SwiftUI

/// One answer on its way to the screen. While it comes in, `AnswerReveal` says thirty times a second how much of it is
/// shown; words go straight into the text they belong to. When the answer ends, is stopped or nobody can see the
/// window, everything is there at once.
@MainActor
final class AnswerFlow {
    struct Part: Identifiable {
        enum Content {
            case text(AnswerTextModel)
            case code(AnswerTextModel)
            case block(RenderedBlock)
        }

        /// The number of its first block.
        var id: Int
        var content: Content
        /// Starts with a heading, which keeps more room above it.
        var heading = false

        var isText: Bool { if case .text = content { true } else { false } }

        /// The same view shows both.
        func looksLike(_ other: Part) -> Bool {
            switch (content, other.content) {
            case (.text(let a), .text(let b)), (.code(let a), .code(let b)): a === b && heading == other.heading
            case (.block(let a), .block(let b)): a == b
            default: false
            }
        }
    }

    private(set) var parts: [Part] = []
    /// Words were added or parts changed; the view lays itself out again.
    var changed: (() -> Void)?
    private var reveal = AnswerReveal()
    private var render = MarkdownRender()
    private var restarts = 0
    /// Closed blocks that are in `parts` for good, and how many parts they fill. The last of those may still grow.
    private var taken = 0, takenParts = 0
    private var last: MarkdownBlock?
    private var live = false
    /// More is coming, also where no clock runs (a text without `words`).
    private var isGrowing = false
    private var words: LiveWords?
    private var grew: AnyCancellable?
    private var timer: Timer?
    private var lastChange = 0.0
    private var hiddenUpdate = 0.0
    private var occlusion: AnyCancellable?
    /// The window it is in. Without one nobody reads it.
    weak var window: NSWindow? { didSet { if window !== oldValue { watchWindow() } } }
    /// Checks keep their windows off screen, where macOS calls them hidden.
    static var showsEverywhere = false

    /// Brings `parts` up to `text`. While `live`, the words come from `words` and this only starts the clock.
    func show(_ text: String, highlights: [String], style: MarkdownStyle, live: Bool, words: LiveWords?) {
        render.style = style
        isGrowing = live
        if live, let words {
            let starts = !self.live
            self.live = true
            self.words = words
            if grew == nil { grew = words.grew.sink { [weak self] in MainActor.assumeIsolated { self?.wake() } } }
            // Opened in the middle of an answer: what is there already does not arrive again.
            if starts, !text.isEmpty, reveal.finish(text, ended: false) { rebuild(born: nil) }
            wake()
        } else {
            let ends = self.live
            self.live = false
            stop()
            grew = nil
            self.words = nil
            if reveal.finish(text, ended: !live) || ends || parts.isEmpty { rebuild(born: nil) }
            for part in parts { if case .text(let model) = part.content { model.mark(highlights) } }
            AnswerStreamBench.shown?(reveal.accounted)
        }
    }

    // MARK: The clock

    private func wake() {
        lastChange = ProcessInfo.processInfo.systemUptime
        guard timer == nil, live else { return }
        let timer = Timer(timeInterval: AnswerPace.step, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.tick() }
        }
        // Also while a menu is open or the text is being selected.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }

    private var isSeen: Bool { Self.showsEverywhere || window?.occlusionState.contains(.visible) == true }

    private func tick() {
        guard live, let text = words?.read() else { return stop() }
        let now = ProcessInfo.processInfo.systemUptime
        var grows = false
        if isSeen {
            grows = reveal.update(text, at: now)
            if grows { rebuild(born: Theme.reduceMotion ? nil : now) }
        } else if now - hiddenUpdate > 0.5 {
            hiddenUpdate = now
            grows = reveal.finish(text, ended: false)
            if grows { rebuild(born: nil) }
        }
        if grows { changed?() }
        var fading = false
        for part in parts.suffix(2) {
            switch part.content {
            case .text(let model), .code(let model): fading = model.fadeIn(at: now) || fading
            case .block: break
            }
        }
        AnswerStreamBench.shown?(reveal.accounted)
        // Nothing new for a while (she thinks or reads on): the clock stops until words come in again.
        if grows || fading { lastChange = now } else if now - lastChange > 1 { stop() }
    }

    private func watchWindow() {
        occlusion = window.map { window in
            NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.windowShows() } }
        }
    }

    /// Back in sight: what came in meanwhile is there, it does not type itself out.
    private func windowShows() {
        guard live, isSeen, let text = words?.read(), reveal.finish(text, ended: false) else { return }
        rebuild(born: nil)
        changed?()
        wake()
    }

    // MARK: Parts

    /// Takes in newly closed blocks for good and puts the open ones after them.
    private func rebuild(born: Double?) {
        if reveal.restarts != restarts {
            // Another text, usually with one tick or one corrected draft: what is the same in it keeps its view.
            restarts = reveal.restarts
            taken = 0; takenParts = 0; last = nil
            for part in parts { if case .text(let model) = part.content { model.restart() } }
        }
        let closed = reveal.closed, open = reveal.open
        if !isGrowing { render.readNumbers(in: closed + open) }
        var next = Array(parts.prefix(takenParts)), previous = last
        var run: (model: AnswerTextModel, closed: NSMutableAttributedString, open: NSMutableAttributedString)?
        func finishRun() {
            if let run { run.model.set(closed: run.closed, open: run.open, born: born) }
            run = nil
        }
        // A text that ended with a closed block goes on in the same view.
        if case .text(let model)? = next.last?.content { run = (model, NSMutableAttributedString(), NSMutableAttributedString()) }
        for index in taken..<(closed.count + open.count) {
            let isClosed = index < closed.count, block = isClosed ? closed[index] : open[index - closed.count]
            if AnswerTextStyle.isText(block) {
                if run == nil {
                    previous = nil
                    let model: AnswerTextModel = if case .text(let model)? = parts.last(where: { $0.id == index })?.content { model } else { AnswerTextModel(id: index) }
                    var part = Part(id: index, content: .text(model))
                    if case .heading = block { part.heading = true }
                    next.append(part)
                    run = (model, NSMutableAttributedString(), NSMutableAttributedString())
                }
                if let text = AnswerTextStyle.text(block, after: previous) { (isClosed ? run?.closed : run?.open)?.append(text) }
            } else {
                finishRun()
                if case .code(let text) = block {
                    let model: AnswerTextModel = if case .code(let model)? = parts.last(where: { $0.id == index })?.content { model } else { AnswerTextModel(id: index, wraps: false) }
                    model.set(closed: NSAttributedString(), open: AnswerTextStyle.code(text), born: born)
                    next.append(Part(id: index, content: .code(model)))
                } else {
                    next.append(Part(id: index, content: .block(render.block(block, id: index, live: isGrowing && !isClosed))))
                }
            }
            previous = block
            if isClosed { taken = index + 1; takenParts = next.count; last = block }
        }
        finishRun()
        // Now it is known how the answer writes its numbers.
        if !isGrowing {
            for (place, part) in next.enumerated() where part.id < closed.count {
                if case .block(let known) = part.content, case .table = known.content { next[place].content = .block(render.block(closed[part.id], id: part.id, live: false)) }
            }
        }
        parts = next
    }
}
