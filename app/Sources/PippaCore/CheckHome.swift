import Foundation

/// A home folder of its own for every check and picture run, so that none of them reads or changes the person's Pippa:
/// conversations, journal, learned questions, settings, caches and logs all follow the home folder.
public enum CheckHome {
    private static let marker = "PIPPA_CHECK_HOME"

    /// `--check…`, `--snapshot…` and `--bench…` are runs of this kind, and the check program.
    public static func isNeeded(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains { argument in ["--check", "--snapshot", "--bench"].contains { argument.hasPrefix($0) } }
            || (arguments.first ?? "").split(separator: "/").last?.hasPrefix("PippaChecks") == true
    }

    /// The home folder of such a run, or the one a trial copy was given (`PIPPA_PI_HOME`, scripts/make-trial.sh).
    static var folder: URL? {
        let environment = ProcessInfo.processInfo.environment
        return (environment[marker] ?? environment["PIPPA_PI_HOME"]).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// In such a run: what lies in the person's own home folder. An AI in it may work out where they are, and no tool may follow it there.
    /// A trial copy may read what the person gives it, but not the data of the Pippa they use.
    static func personsFolders(_ environment: [String: String]) -> [URL] {
        guard environment[marker] != nil || environment["PIPPA_PI_HOME"] != nil,
              let entry = getpwuid(getuid()), let path = entry.pointee.pw_dir else { return [] }
        let home = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        guard environment[marker] != nil else { return [".pi", "Library/Application Support/Pippa"].map { home.appendingPathComponent($0) } }
        // Everything there except the folder this program runs from: it brings skills and tools of its own.
        let program = Bundle.main.bundleURL.resolvingSymlinksInPath().pathComponents, up = home.pathComponents
        let own = program.starts(with: up) ? program.dropFirst(up.count).first : nil
        let there = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return Set(there + ["Desktop", "Documents", "Downloads", "Library", ".pi", ".ssh"]).subtracting([own].compactMap { $0 }).sorted()
            .map { home.appendingPathComponent($0) }
    }

    /// This process is such a run, whether or not `enter` was reached.
    public static let isActive = ProcessInfo.processInfo.environment[marker] != nil || isNeeded(CommandLine.arguments)

    /// Asked before Pippa's folder is used at all: a check or picture run that did not `enter` ends here instead of opening
    /// the person's folder.
    static let isSafe: Void = {
        guard isNeeded(CommandLine.arguments) else { return }
        func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        guard let home = ProcessInfo.processInfo.environment[marker], real(NSHomeDirectory()) == real(home) else {
            fail("CheckHome.enter() has to come first")
        }
    }()

    /// The first statement of a program: starts it once more (same process) with an empty home folder. Foundation reads
    /// the home folder once, so it can't be changed later. The run ends rather than use the person's folder.
    public static func enter() {
        if let home = ProcessInfo.processInfo.environment[marker] {
            // A folder made below, named after this process: gone when the run ends.
            if home.hasSuffix("/pippa-check-home-\(getpid())") {
                atexit { try? FileManager.default.removeItem(atPath: ProcessInfo.processInfo.environment["PIPPA_CHECK_HOME"] ?? "") }
            }
            return
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-check-home-\(getpid())", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: home.appendingPathComponent("Library"), withIntermediateDirectories: true)) != nil,
              let program = Bundle.main.executablePath else { fail("no folder for this run") }
        setenv(marker, home.path, 1)
        setenv("CFFIXED_USER_HOME", home.path, 1)
        var arguments = CommandLine.arguments.map { strdup($0) } + [nil]
        execv(program, &arguments)
        fail(String(cString: strerror(errno)))
    }

    /// Settings for one check, in the run's own home folder. By its bare name a suite would lie in the person's Preferences,
    /// which macOS keeps apart from the home folder Foundation sees; so would a path in any `Library/Preferences`. Empty at
    /// the start.
    public static func defaults(_ name: String) -> UserDefaults? {
        guard ProcessInfo.processInfo.environment[marker] != nil else { return nil }
        let file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("settings-\(name)").path
        let defaults = UserDefaults(suiteName: file)
        defaults?.removePersistentDomain(forName: file)
        return defaults
    }

    private static func fail(_ why: String) -> Never {
        FileHandle.standardError.write(Data("This run needs a home folder of its own: \(why)\n".utf8))
        exit(2)
    }
}
