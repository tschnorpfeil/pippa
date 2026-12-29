import Foundation
import PiRPC

/// How Pippa starts Pi for an online AI (issue #193): no notes, no Mac tools, no skills, the egress guard on, its own
/// session. Nothing is started.
@MainActor func runOnlineLaunchChecks() {
    let t = URL(fileURLWithPath: "/fixture/pi", isDirectory: true)
    let memory = URL(fileURLWithPath: "/fixture/Application Support/Pippa/memory.md")
    let web = URL(fileURLWithPath: "/fixture/pippa-web/index.ts")
    let paths = PippaPiLaunch.Paths(extensionsDirectory: t, webExtension: web, sessionDirectory: t,
                                    skillsDirectory: URL(fileURLWithPath: "/fixture/skills", isDirectory: true), memoryFile: memory)
    let launcher = PippaPiLaunch.Launcher(executable: URL(fileURLWithPath: "/usr/bin/true"),
                                          environment: [PippaPiLaunch.egressVariable: "spoofed", PippaPiLaunch.memoryVariable: "/elsewhere.md"])
    func value(_ args: [String], after flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }
    let online = PippaPiLaunch.Capabilities(web: true, memory: true, online: .init(mcpTools: ["calendar_add", "mail_draft"]))
    let conversation = PippaPiLaunch.sessionID(conversation: "C0FFEE-1", scope: "online-abc")
    let configured = PippaPiLaunch.configuration(launcher: launcher, workingDirectory: t, paths: paths, sessionID: conversation,
                                                 language: "en", capabilities: online)
    let tools = value(configured.arguments, after: "--tools")?.split(separator: ",").map(String.init) ?? []

    check("Online AI: only ask, web access and the allowed writers; no read, bash, write, file tools, notes or MCP wildcard",
          tools == ["ask", "web_search", "fetch_content", "mcp__pippa__calendar_add", "mcp__pippa__mail_draft"]
          && !tools.contains { ["read", "bash", "edit", "write", "search_files", "list_folder", "move_files", "remember", "mcp__pippa__*"].contains($0) })
    check("Online AI: personal notes never load, even with the notes switch on, and no notes file reaches the extensions",
          configured.extensions == ["pippa-tools.ts", "pippa-assist.ts"].map { t.appendingPathComponent($0) } + [web]
          && configured.environment[PippaPiLaunch.memoryVariable] == nil)
    check("Online AI: the extensions' guard gets exactly the tool list; a spoofed value from elsewhere is replaced",
          configured.environment[PippaPiLaunch.egressVariable] == "online"
          && configured.environment[PippaPiLaunch.egressToolsVariable] == tools.joined(separator: ","))
    check("Online AI: no skills to open, its own session beside the conversation's",
          configured.arguments.contains("--no-skills") && !configured.arguments.contains("--skill")
          && value(configured.arguments, after: "--session-id") == "c0ffee-1_online-abc"
          && PippaPiLaunch.sessionID(conversation: "C0FFEE-1", scope: nil) == "C0FFEE-1")
    check("Online AI: native readiness expects exactly the allowed writers; the AI on this Mac all twelve",
          PippaPiLaunch.nativeTools(online) == ["mcp__pippa__calendar_add", "mcp__pippa__mail_draft"]
          && PippaPiLaunch.nativeTools(.all) == PiNativeReadiness.tools)
    let noWeb = PippaPiLaunch.Capabilities(web: false, memory: false, online: .init())
    check("Online AI with web access off and every source on “Only on this Mac”: only ask",
          PippaPiLaunch.tools(noWeb) == ["ask"] && PippaPiLaunch.extensions(paths, capabilities: noWeb) == ["pippa-tools.ts", "pippa-assist.ts"].map { t.appendingPathComponent($0) })
    for language in ["de", "en"] {
        func prompt(_ mode: PippaPiLaunch.Capabilities) -> String {
            let arguments = PippaPiLaunch.arguments(paths: paths, sessionID: nil, language: language, capabilities: mode)
            return value(arguments, after: "--system-prompt") ?? ""
        }
        let restricted = prompt(online)
        let routine = prompt(.init(online: .init(), readOnly: true))
        let full = prompt(.all)
        let access = language == "de" ? "Mac-Zugriff" : "Mac access"
        let settings = language == "de" ? "Einstellungen → KI" : "Settings → AI"
        check("Restricted questions (\(language)) explain the limit without assuming the active model lacks a grant",
              restricted.contains(access) && !restricted.contains(settings) && restricted.contains("Mail")
              && restricted.contains("+") && !restricted.contains("mail_send") && !restricted.contains("~/")
              && !prompt(noWeb).contains("mail_send") && full.contains("mail_send") && !full.contains(settings))
        check("Background routines (\(language)) describe read-only work without interactive or sending tools",
              routine.contains(language == "de" ? "nur lesen" : "read-only")
              && !routine.contains("ask") && !routine.contains("mail_send") && !routine.contains(settings))
        check("With web search turned off, the assistant does not promise it (\(language))",
              !prompt(.init(web: false)).contains(language == "de" ? "das Web" : "the web"))
    }
    let local = PippaPiLaunch.configuration(launcher: PippaPiLaunch.Launcher(executable: URL(fileURLWithPath: "/usr/bin/true"),
                                                                              environment: [PippaPiLaunch.egressVariable: "online"]),
                                            workingDirectory: t, paths: paths, sessionID: "C0FFEE-1", language: "en")
    check("Back on this Mac: everything as before, and no egress setting survives from anywhere",
          local.environment[PippaPiLaunch.egressVariable] == nil && local.environment[PippaPiLaunch.memoryVariable] == memory.path
          && value(local.arguments, after: "--tools") == PippaPiLaunch.tools.joined(separator: ",")
          && online.key != PippaPiLaunch.Capabilities.all.key && online.key != noWeb.key)

    let proxies = ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"]
    var injected = Dictionary(uniqueKeysWithValues: proxies.map { ($0, "http://proxy.example.invalid:1") })
    injected[PippaPiLaunch.loopbackOriginVariable] = "http://evil.example.invalid"
    injected["NO_PROXY"] = "example.invalid"
    // Both ways into the environment: the launcher's and the caller's.
    func ownServer(_ origin: String?) -> [[String: String]] {
        [(injected, [:]), ([:], injected)].map { launcher, extra in
            PippaPiLaunch.configuration(launcher: .init(executable: URL(fileURLWithPath: "/usr/bin/true"), environment: launcher), workingDirectory: t,
                                        paths: paths, sessionID: "C0FFEE-1", language: "en", environment: extra, loopbackOrigin: origin).environment
        }
    }
    check("Own server on this Mac: Pi gets its origin and reaches it past every proxy",
          ownServer("http://127.0.0.1:11434").allSatisfy { env in
              env["PIPPA_LOOPBACK_ORIGIN"] == "http://127.0.0.1:11434" && env["NO_PROXY"] == "127.0.0.1,localhost,::1"
                  && env["no_proxy"] == "127.0.0.1,localhost,::1" && proxies.allSatisfy { env[$0] == nil }
          })
    check("Without an own server, no origin survives from anywhere and the proxies stay as they were",
          ownServer(nil).allSatisfy { env in
              env["PIPPA_LOOPBACK_ORIGIN"] == nil && env["NO_PROXY"] == "example.invalid" && proxies.allSatisfy { env[$0] != nil }
          })
    let onlineWithOrigin = PippaPiLaunch.configuration(launcher: .init(executable: URL(fileURLWithPath: "/usr/bin/true"), environment: injected),
                                                       workingDirectory: t, paths: paths, sessionID: "C0FFEE-1", language: "en",
                                                       capabilities: online, loopbackOrigin: "http://127.0.0.1:11434").environment
    check("An online route ignores loopbackOrigin and keeps proxy settings intact",
          onlineWithOrigin["PIPPA_LOOPBACK_ORIGIN"] == nil && onlineWithOrigin["NO_PROXY"] == "example.invalid"
          && proxies.allSatisfy { onlineWithOrigin[$0] != nil })
}
