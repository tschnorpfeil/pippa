import Foundation
import PippaCore

#if DEBUG || PIPPA_PROBES
/// `Pippa --mail-triage-probe (--list | --score) <file>`: the measurement of `MailTriage` on real mail, numbers only on
/// stdout (see `MailTriageProbe`). Runs before any app setup: no window or Pi.
enum MailTriageProbeCommand {
    static func run(_ arguments: [String]) async -> Int32 {
        let result = await MailTriageProbe.execute(arguments, mail: { SystemIntegrations().mailTriageProbe })
        if !result.stdout.isEmpty { print(result.stdout) }
        if !result.stderr.isEmpty { FileHandle.standardError.write(Data((result.stderr + "\n").utf8)) }
        return result.exitCode
    }
}
#endif
