import AppKit
import PippaCore

// Pi, the oMLX server and Node are children on pipes: if one dies just before a write, the write fails instead of
// SIGPIPE ending Pippa.
signal(SIGPIPE, SIG_IGN)
// Checks and pictures never touch the person's own Pippa folder.
if CheckHome.isNeeded(CommandLine.arguments) { CheckHome.enter() }
// `Pippa --memory-probe --from … --to …`: first of all, so that nothing of the app starts for this developer diagnostic.
if CommandLine.arguments.dropFirst().contains("--memory-probe") {
    let arguments = Array(CommandLine.arguments.dropFirst())
    Task { exit(await MemoryProbeCommand.run(arguments)) }
    dispatchMain()
}
// `Pippa --mail-move-probe [--account …]`: the same, for the mail-move spike on two test folders. Only in debug builds
// and builds with `PIPPA_PROBES=1` (scripts/build-app.sh): it makes folders and copies and moves mail.
#if DEBUG || PIPPA_PROBES
if CommandLine.arguments.dropFirst().contains("--mail-move-probe") {
    let arguments = Array(CommandLine.arguments.dropFirst())
    Task { exit(await MailMoveProbeCommand.run(arguments)) }
    dispatchMain()
}
// `Pippa --mail-send-probe [--account … (--read-only | --send)]`: the same, for one test mail to the account's own address.
if CommandLine.arguments.dropFirst().contains("--mail-send-probe") {
    let arguments = Array(CommandLine.arguments.dropFirst())
    Task { exit(await MailSendProbeCommand.run(arguments)) }
    dispatchMain()
}
// `Pippa --mail-sort-probe [--account …]`: the same, read-only, for the sender-history rule of docs/mail-sort.md.
if CommandLine.arguments.dropFirst().contains("--mail-sort-probe") {
    let arguments = Array(CommandLine.arguments.dropFirst())
    Task { exit(await MailSortProbeCommand.run(arguments)) }
    dispatchMain()
}
// `Pippa --mail-triage-probe (--list | --score) <file>`: the same, read-only, for the judgement of new mail (`MailTriage`).
if CommandLine.arguments.dropFirst().contains("--mail-triage-probe") {
    let arguments = Array(CommandLine.arguments.dropFirst())
    Task { exit(await MailTriageProbeCommand.run(arguments)) }
    dispatchMain()
}
#endif
let app = NSApplication.shared
// `Pippa --check-tasks`: the task engine without a window, played by scripts/check-tasks.mjs.
#if DEBUG
if CommandLine.arguments.dropFirst().contains("--check-tasks") {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in await TaskRunCheck.run() }
    app.run()
}
#endif
if CommandLine.arguments.dropFirst().contains("--verify-runtime") {
    do { try BundleVerification.run(); exit(0) }
    catch { FileHandle.standardError.write(Data("Bundle verification failed: \(error)\n".utf8)); exit(1) }
}
// Development and acceptance runs: `Pippa --ask "question"` asks through the same Pi path as the window and prints
// what happens (steps, answer, cards) instead of showing it.
if let index = CommandLine.arguments.firstIndex(of: "--ask"), CommandLine.arguments.count > index + 1 {
    let question = CommandLine.arguments[index + 1]
    Task { @MainActor in exit(await HeadlessAsk.run(question)) }
    app.run()
}
// `Pippa --setup`: runs the first-run setup without the window and agrees to the download, printing each state.
if CommandLine.arguments.dropFirst().contains("--setup") {
    Task { @MainActor in exit(await HeadlessAsk.setup()) }
    app.run()
}
if let index = CommandLine.arguments.firstIndex(of: "--make-pdf") {
    let files = CommandLine.arguments.dropFirst(index + 1).map { URL(fileURLWithPath: $0) }
    Task { @MainActor in
        let result = await PippaMCPService.makePDF(files)
        print(result.failed ? "FAILED: \(result.text)" : "\(result.text)\n\(result.card.map { String(describing: $0) } ?? "")")
        exit(result.failed ? 1 : 0)
    }
    app.run()
}
if let index = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > index + 1 {
    let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
    Task { @MainActor in exit(await Snapshots.run(into: folder)) }
    app.run()
}
// `Pippa --snapshot-island <folder>`: Pippa Island in every state, at a notch and under the menu bar, as PNGs.
if let index = CommandLine.arguments.firstIndex(of: "--snapshot-island"), CommandLine.arguments.count > index + 1 {
    let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
    Task { @MainActor in exit(await IslandSnapshots.run(into: folder)) }
    app.run()
}
// `Pippa --snapshot-press <folder>`: the app pictures for the README and the website.
if let index = CommandLine.arguments.firstIndex(of: "--snapshot-press"), CommandLine.arguments.count > index + 1 {
    let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
    Task { @MainActor in exit(await PressSnapshots.run(into: folder)) }
    app.run()
}
// `Pippa --check-approvals`: the in-app question flow (Approvals), the conversation store, the side panel, the keyboard,
// the browser, the start page and For You, without a window on screen. While working on them: `PIPPA_KEYBOARD_CHECKS=1` runs only the
// keyboard, `PIPPA_APP_USE_CHECKS=1` only using other apps, `PIPPA_SETTINGS_CHECKS=1` only the settings pages,
// `PIPPA_TODAY_CHECKS=1` only the start page and For You, `PIPPA_ACCESSIBILITY_CHECKS=1` only what VoiceOver finds.
if CommandLine.arguments.dropFirst().contains("--check-approvals") {
    // Line by line, so that a run that is cut off shows where it was.
    setvbuf(stdout, nil, _IOLBF, 0)
    Task { @MainActor in
        if ProcessInfo.processInfo.environment["PIPPA_KEYBOARD_CHECKS"] == "1" { exit(await KeyboardChecks.run()) }
        if ProcessInfo.processInfo.environment["PIPPA_APP_USE_CHECKS"] == "1" { exit(await AppUseUIChecks.run()) }
        if ProcessInfo.processInfo.environment["PIPPA_SETTINGS_CHECKS"] == "1" { exit(await SettingsPageChecks.run()) }
        if ProcessInfo.processInfo.environment["PIPPA_TODAY_CHECKS"] != nil { exit(await TodayPageChecks.run()) }
        if ProcessInfo.processInfo.environment["PIPPA_ACCESSIBILITY_CHECKS"] == "1" { exit(await AccessibilityChecks.run()) }
        let approvals = await ApprovalsChecks.run()
        let admission = await SharingRouteChecks.admission()
        let artifacts = await ArtifactChecks.run()
        let store = ConversationStoreChecks.run(), routes = SharingRouteChecks.run(), retry = AnswerRetryChecks.run()
        let panel = await SidePanelChecks.run(), keyboard = await KeyboardChecks.run(), answers = await AnswerChecks.run(), island = await IslandFlowChecks.run()
        let browser = await BrowserChecks.run(), apps = await AppUseUIChecks.run(), pages = await SettingsPageChecks.run()
        // Last: it leaves For You in its picture mode.
        let today = await TodayPageChecks.run()
        let accessibility = await AccessibilityChecks.run()
        exit(max(approvals, store, routes, admission, retry, artifacts, panel, keyboard, answers, island, browser, today, apps, pages, accessibility))
    }
    app.run()
}
// `Pippa --check-browser`: only the browser on its invented pages, part of `--check-approvals`.
if CommandLine.arguments.dropFirst().contains("--check-browser") {
    Task { @MainActor in exit(await BrowserChecks.run()) }
    app.run()
}
// `Pippa --check-answers [turns|asking|window]`: only the checks of the running answer, its next steps and its actions, or a part.
if let index = CommandLine.arguments.firstIndex(of: "--check-answers") {
    let part = CommandLine.arguments.dropFirst(index + 1).first
    Task { @MainActor in exit(await AnswerChecks.run(only: part)) }
    app.run()
}
// `Pippa --bench-answer`: how evenly and how cheaply an answer streams in, measured in the chat window off screen.
if CommandLine.arguments.dropFirst().contains("--bench-answer") {
    Task { @MainActor in exit(await AnswerStreamBench.run()) }
    app.run()
}
// `Pippa --check-artifacts [files|guards|dark|work|panel|answers|speed|reading|list|questions|reminders]`: the artifact part of `--check-approvals`
// alone, or one piece of it.
if let index = CommandLine.arguments.firstIndex(of: "--check-artifacts") {
    let part = CommandLine.arguments.dropFirst(index + 1).first
    Task { @MainActor in exit(await ArtifactChecks.run(only: part)) }
    app.run()
}
// `Pippa --check-island [folder]`: how the island moves and how it closes, on the real island with made-up content; the
// folder gets the film.
if let index = CommandLine.arguments.firstIndex(of: "--check-island") {
    let folder = CommandLine.arguments.count > index + 1 ? URL(fileURLWithPath: CommandLine.arguments[index + 1]) : nil
    Task { @MainActor in exit(await IslandMotionChecks.run(into: folder)) }
    app.run()
}
// `Pippa --check-selection <app> <other app>`: selected text, Replace and Undo through macOS itself, from the real island,
// in the two invented apps that scripts/check-selection.sh builds. Needs an unlocked screen.
if let index = CommandLine.arguments.firstIndex(of: "--check-selection") {
    let apps = CommandLine.arguments.dropFirst(index + 1).prefix(2).map { URL(fileURLWithPath: $0) }
    Task { @MainActor in exit(await SelectionRealChecks.run(apps)) }
    app.run()
}
// Isolated acceptance run: the harness clones the app under a different bundle ID to keep real preferences intact.
if CommandLine.arguments.dropFirst().contains("--check-window-lifecycle") {
    app.setActivationPolicy(.regular)
    Task { @MainActor in exit(await WindowLifecycleChecks.run()) }
    app.run()
}
// Isolated acceptance run for dropping files on the open island (scripts/check-island-drop.sh).
if CommandLine.arguments.dropFirst().contains("--check-island-drop") {
    app.setActivationPolicy(.regular)
    setvbuf(stdout, nil, _IOLBF, 0)
    Task { @MainActor in exit(await IslandDropCheck.run()) }
    app.run()
}
// A flag this build does not know (a typo, a newer check) must never start Pippa itself, with the person's own data.
if let unknown = CommandLine.arguments.dropFirst().first(where: { $0.hasPrefix("--") }) {
    FileHandle.standardError.write(Data("Unknown option: \(unknown)\n".utf8))
    exit(2)
}
// First launch from the disk image or Downloads: offer once to move to Applications.
if AppMover.runIfNeeded() { exit(0) }
let delegate = AppDelegate()
app.delegate = delegate
// Pippa is a regular Mac app. The menu bar shortcut and Pippa Island supplement its Dock icon and windows.
app.setActivationPolicy(.regular)
app.run()
