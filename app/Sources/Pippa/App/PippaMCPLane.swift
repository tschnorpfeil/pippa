import Foundation
import PiRPC
import PippaCore

/// One Pi process's line to Pippa's tools: the app's MCP server with the limits of exactly that process. The chat has one
/// (`chat`), each task's run its own, so neither can use or end what the other may do.
@MainActor
final class PippaMCPLane {
    static let chat = PippaMCPLane { PippaMCPService.currentHost }

    enum EndpointFailure: Error, Equatable { case extensionMissing, serverUnavailable }

    private let host: @MainActor () -> PippaMCPHost
    private var server: PippaMCPServer?
    private var startingServer: PippaMCPServer?
    private var generation: UInt64 = 0

    init(host: @escaping @MainActor () -> PippaMCPHost) { self.host = host }

    /// An online AI's own browser serves one answer.
    func ended(_ turn: PippaMCPTurn) { serverEgress?.onlineBrowser?.end(turn) }

    /// Only entry point from `PiSession`: starts the server if needed; address, key and extension for
    /// `PippaPiLaunch.configuration(…, mcp:)`, which turns them into `addMCP`. Failure stops Pi admission before any user prompt.
    /// `egress`: set for an online AI's Pi. The endpoint is new per Pi process (`invalidateEndpoint`), so its limits hold
    /// for exactly that process and never carry over to the AI on this Mac or back.
    /// `capabilities`: whether this Pi's server lists `app_use`, `whatsapp_search` and `tasks`.
    func endpoint(extensions: URL, egress: PippaMCPEgress? = nil, capabilities: PippaPiLaunch.Capabilities, ai: TaskAI? = nil) async throws -> (endpoint: PippaPiLaunch.MCPEndpoint, extension: URL) {
        let file = ProcessInfo.processInfo.environment["PIPPA_PI_MCP"] ?? extensions.appendingPathComponent("pippa-mcp.ts").path
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: file) else { throw EndpointFailure.extensionMissing }
        if server != nil, serverEgress != egress || serverCapabilities != capabilities || serverAI != ai { invalidateEndpoint() }
        let running = try await started(egress: egress, capabilities: capabilities, ai: ai)
        return (.init(url: running.url, token: running.token), URL(fileURLWithPath: file))
    }

    /// An abandoned Pi process must never borrow a later answer's authority.
    func invalidateEndpoint() {
        generation &+= 1
        server?.revoke()
        startingServer?.revoke()
        serverEgress?.onlineBrowser?.invalidate()
        serverEgress = nil; serverCapabilities = nil
        if self === Self.chat { AppUsePresenter.shared.end() }
        server = nil; startingServer = nil
    }

    /// The limits the running server was started with.
    private var serverEgress: PippaMCPEgress?
    private var serverCapabilities: PippaPiLaunch.Capabilities?
    /// Whose tasks it makes and shows.
    private var serverAI: TaskAI?

    private func onlineHost(_ host: PippaMCPHost, egress: PippaMCPEgress) -> PippaMCPHost {
        var host = host
        var egress = egress
        // `browse` and the server give an online AI without Mac access no names and fill nothing in (`PippaMCPHost.egress`).
        host.browser = nil
        host.onBrowserHandoff = nil
        if egress.web {
            let turns = host.turns
            let confirm = host.confirmBrowser
            let demo = ProcessInfo.processInfo.environment["PIPPA_DEMO"] == "1"
            // Navigation policy and the tool's initial open must consult the same turn-scoped approvals.
            let approvals = PippaMCPBrowserApprovals()
            egress.onlineBrowser = PippaMCPOnlineBrowser(approvals: approvals) { turn in
                if demo { return DemoBrowserOperator() }
                guard let session = WKBrowserSession.makeOnline() else { return nil }
                session.onArrival = { url, _ in approvals.arrived(at: url, conversation: turn.writes.conversation) }
                session.authorizeNavigation = { url, _, _ in
                    await PippaMCPService.authorizeNavigation(url, turn: turn, approvals: approvals, isCurrent: { turns.active === turn }) { title, message, lasts in
                        await confirm?("open", title, message, lasts) == true
                    }
                }
                return session
            }
        }
        host.egress = egress
        return host
    }

    private func started(egress: PippaMCPEgress?, capabilities: PippaPiLaunch.Capabilities, ai: TaskAI?) async throws -> PippaMCPServer {
        if let server, serverEgress == egress, serverCapabilities == capabilities, serverAI == ai { return server }
        let generation = self.generation
        var host = host()
        host.egress = nil
        if let egress { host = onlineHost(host, egress: egress) }
        host.appUse = capabilities.apps ? AppUseWiring.operating() : nil
        host.tasks = capabilities.tasks && egress == nil ? TaskEngine.shared.desk(for: ai) : nil
        host.whatsApp = capabilities.whatsApp && egress == nil ? InferenceSettings.load(from: PiSession.settingsDirectory).whatsAppFolder.map(WhatsAppChats.init(bookmark:)) : nil
        host.whatsAppAllowed = { [folder = PiSession.settingsDirectory] in InferenceSettings.load(from: folder).whatsAppFolder != nil }
        do {
            let fresh = try PippaMCPServer(host: host)
            startingServer = fresh
            defer { if startingServer === fresh { startingServer = nil } }
            try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await fresh.start() }
                    group.addTask {
                        try await Task.sleep(for: .seconds(5))
                        fresh.revoke()
                        throw EndpointFailure.serverUnavailable
                    }
                    defer { group.cancelAll() }
                    try await group.next()
                }
            } onCancel: { fresh.revoke() }
            guard generation == self.generation, !Task.isCancelled else { fresh.revoke(); throw CancellationError() }
            server = fresh; serverEgress = host.egress; serverCapabilities = capabilities; serverAI = ai
            return fresh
        } catch {
            if Task.isCancelled || generation != self.generation { throw CancellationError() }
            DiagnosticsLog.shared.event("mcp-server-fehler", ["fehler": "listener unavailable"])
            throw EndpointFailure.serverUnavailable
        }
    }
}
