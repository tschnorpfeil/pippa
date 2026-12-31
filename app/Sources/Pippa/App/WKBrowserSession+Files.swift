import AppKit
import PippaCore
import WebKit

/// A file a page wants to give: asked about, on its way, or saved. The name is already cleaned (`BrowserDownloads.fileName`).
struct BrowserFileOffer: Equatable, Identifiable {
    enum Phase: Equatable { case asking, loading, saved(URL), failed }
    let id: UUID
    var name: String
    var bytes: Int64?
    /// Who sends it, not which page links to it.
    var site: String
    var phase: Phase
    var started: Date?

    var isProgram: Bool { BrowserDownloads.isProgram(name) }
    var isOnItsWay: Bool { phase == .asking || phase == .loading }
    var size: String? { bytes.flatMap { $0 > 0 ? ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) : nil } }
}

struct BrowserFileJob {
    /// The tab itself: its conversation may get another name meanwhile.
    let tab: WKBrowserSession.Tab
    let offer: UUID
    /// A step of hers brought it: she asked in the chat, and the answer gets it.
    let isPippas: Bool
    /// The page that brought it.
    let page: URL?
    var staged: URL?
    var source: URL?
}

/// Files from pages. Every one is asked about by its name before a byte is kept, loads into a folder of its own, and only
/// then moves to Downloads with macOS's quarantine mark. Pippa never opens one. A page gets one question at a time, and
/// none after a no. The online session never takes a file.
extension WKBrowserSession: WKDownloadDelegate {
    static let fileTimeout: TimeInterval = 60

    /// What WebKit cannot show, and what the server says is to be saved, also in a frame: many pages start a file that way.
    static func isFile(_ response: WKNavigationResponse) -> Bool {
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        return !response.canShowMIMEType || disposition.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment")
    }

    /// Her step waits for the person's answer as long as it takes, and for the file itself a minute.
    func waitsForFile(_ tab: Tab) -> Bool {
        guard tab.modelActions > 0, let file = tab.file else { return false }
        return file.phase == .asking || file.phase == .loading && file.started.map { Date().timeIntervalSince($0) < Self.fileTimeout } == true
    }

    /// What her step brought, for its result: saved files, each once, and one that is still on its way.
    func filesOfStep(_ tab: Tab) -> [BrowserFile] {
        defer { tab.stepFiles = [] }
        return tab.stepFiles + (tab.file?.phase == .loading ? [BrowserFile(name: tab.file?.name ?? "", path: nil, bytes: 0)] : [])
    }

    func savedFiles(conversation: String?) async -> [BrowserFile] {
        guard let tab = tabs[key(for: conversation)] else { return [] }
        defer { tab.stepFiles = [] }
        return tab.stepFiles
    }

    /// Whether this page may ask about a file now.
    func takesFile(_ tab: Tab) -> Bool {
        // A task's page brings none, also while the task waits: a question nobody sees would hold its next step for good.
        if isTask(tab) {
            if tab.modelActions > 0 || tab.isWorking && tab.hand != .persons { tab.leftFile = true }
            return false
        }
        return !isOnline && !tab.refusesFiles && tab.file?.isOnItsWay != true
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { take(download, from: webView) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { take(download, from: webView) }

    /// The job's tab, unless it was closed.
    private func open(_ job: BrowserFileJob) -> Tab? { tabs[job.tab.key] === job.tab ? job.tab : nil }

    private func take(_ download: WKDownload, from view: WKWebView) {
        guard let tab = tab(of: view), takesFile(tab) else { return download.cancel { _ in } }
        let viewID = ObjectIdentifier(view)
        tab.awaitingViews.remove(viewID)
        tab.activeNavigations[viewID] = nil
        let offer = BrowserFileOffer(id: UUID(), name: "", bytes: nil, site: "", phase: .asking)
        tab.file = offer
        tab.fileDownload = download
        downloads[ObjectIdentifier(download)] = BrowserFileJob(tab: tab, offer: offer.id, isPippas: tab.isWorking && tab.hand != .persons || tab.modelActions > 0,
                                                                    page: tab.sites[viewID])
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let id = ObjectIdentifier(download)
        guard let job = downloads[id], let tab = open(job), var offer = tab.file, offer.id == job.offer else { return nil }
        // A file the page made itself has no sender but the page.
        let sender = response.url ?? download.originalRequest?.url
        let source = sender.flatMap(PippaMCPBrowserTool.normalizedHost) == nil ? job.page : sender
        offer.site = source.map(Self.site) ?? ""
        offer.name = BrowserDownloads.fileName(suggestedFilename, fallback: offer.site)
        offer.bytes = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        guard (try? BrowserDownloads.authorized(filesFolder, protectedPaths())) != nil else { finish(id, in: tab, .failed); return nil }
        tab.file = offer
        publish()
        let isWanted: Bool
        if job.isPippas {
            isWanted = await askToSave?(offer, filesFolderName) ?? false
        } else {
            if tab.key == displayedKey { isOpen = true; Self.announce(T("The website wants to save “%@”", table: "Browser", offer.name)) }
            isWanted = await withCheckedContinuation { tab.fileAnswer = $0 }
        }
        guard downloads[id] != nil, open(job) != nil, tab.file?.id == job.offer else { return nil }
        guard isWanted else {
            tab.refusesFiles = true
            tab.file = nil; tab.fileDownload = nil
            downloads[id] = nil
            publish()
            return nil
        }
        // Loaded beside the person's files, never among them: half a file never shows up there.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PippaDownloads", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { finish(id, in: tab, .failed); return nil }
        let staged = folder.appendingPathComponent("file")
        downloads[id]?.staged = staged
        downloads[id]?.source = source
        tab.file?.phase = .loading
        tab.file?.started = Date()
        publish()
        return staged
    }

    var filesFolderName: String { FileManager.default.displayName(atPath: filesFolder.path) }

    /// Another address on the way to the file passes the same checks as a page.
    func download(_ download: WKDownload, decidedPolicyForHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> WKDownload.RedirectPolicy {
        guard let job = downloads[ObjectIdentifier(download)], let tab = open(job), let url = request.url,
              await allowNavigation(url, in: tab, mainFrame: true, isPopup: false, confirmHost: job.isPippas) else {
            // First the whole download, then the answer: refusing only the redirect ends WebKit's network process (macOS
            // 27.2), and with it every page that loads at that moment.
            finish(ObjectIdentifier(download), in: downloads[ObjectIdentifier(download)].flatMap(open), .failed)
            await withCheckedContinuation { done in download.cancel { _ in done.resume() } }
            return .cancel
        }
        return .allow
    }

    func download(_ download: WKDownload, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? (.performDefaultHandling, nil) : (.cancelAuthenticationChallenge, nil)
    }

    func downloadDidFinish(_ download: WKDownload) {
        let id = ObjectIdentifier(download)
        guard let job = downloads[id], let staged = job.staged else { return }
        guard let tab = open(job), let offer = tab.file, offer.id == job.offer,
              let saved = try? BrowserDownloads.keep(staged, as: offer.name, in: filesFolder, from: job.source, protected: protectedPaths()) else {
            return finish(id, in: open(job), .failed)
        }
        let bytes = (try? saved.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? offer.bytes ?? 0
        // One that took longer than her step is the person's: they said yes to it, and it waits for them in the panel.
        let isPippas = job.isPippas && tab.modelActions > 0
        if isPippas { tab.stepFiles.append(BrowserFile(name: saved.lastPathComponent, path: saved.path, bytes: bytes)) }
        tab.file?.name = saved.lastPathComponent
        tab.file?.bytes = bytes
        finish(id, in: tab, .saved(saved))
        if isPippas { tab.file = nil; publish() } else { onPersonsFile?(saved, tab.key) }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        let id = ObjectIdentifier(download)
        finish(id, in: downloads[id].flatMap(open), .failed)
    }

    private func finish(_ id: ObjectIdentifier, in tab: Tab?, _ phase: BrowserFileOffer.Phase) {
        guard let job = downloads.removeValue(forKey: id) else { return }
        if let staged = job.staged { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        guard let tab, tab.file?.id == job.offer else { return }
        tab.fileDownload = nil
        // It failed while the question was still open.
        tab.fileAnswer?.resume(returning: false)
        tab.fileAnswer = nil
        tab.file?.phase = phase
        publish()
    }

    // MARK: The person's answer, in the panel

    func answerFile(_ isWanted: Bool) {
        guard let tab = tabs[displayedKey], let answer = tab.fileAnswer else { return }
        tab.fileAnswer = nil
        answer.resume(returning: isWanted)
    }

    /// Closes the line about a file; one that is still loading stops.
    func dismissFile() { if let tab = tabs[displayedKey] { dropFile(in: tab); publish() } }

    func dropFile(in tab: Tab) {
        if let download = tab.fileDownload {
            let id = ObjectIdentifier(download)
            if let staged = downloads.removeValue(forKey: id)?.staged { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
            download.cancel { _ in }
        }
        tab.fileDownload = nil
        tab.file = nil
        tab.fileAnswer?.resume(returning: false)
        tab.fileAnswer = nil
    }
}
