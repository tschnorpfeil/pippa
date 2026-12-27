import Foundation
import PippaCore

/// Consumer-friendly names and grouping for online AI services shown in Setup, Settings, Sidebar, and Composer.
/// Leaves underlying `PiProvider.id` and `FirstRunSetup.recommended` untouched for routing and tests.
enum OnlineServiceNames {
    private static let consumerIDs: [String] = ["openai", "anthropic", "google"]
    private static let legacyAliasIDs: Set<String> = ["openai-codex", "google-gemini-cli"]

    /// Familiar everyday name for a service ID (e.g. "ChatGPT" for OpenAI, "Claude" for Anthropic).
    static func displayName(for id: String, fallback: String) -> String {
        switch id.lowercased() {
        case "openai": return "ChatGPT"
        case "openai-codex": return "ChatGPT (Legacy)"
        case "anthropic": return "Claude"
        case "google": return "Google Gemini"
        case "google-gemini-cli": return "Google Gemini (Legacy)"
        default: return fallback
        }
    }

    /// Use the recipient captured for a review, even if a different model is active now.
    static func displayName(for destination: ShareDestination) -> String {
        let parts = destination.key.split(separator: "|", maxSplits: 2)
        let id = parts.count == 3 && parts[0] == "pi" ? String(parts[1]) : destination.provider
        return displayName(for: id, fallback: destination.provider)
    }

    /// Short plain-language subtitle for the consumer picker in OnlineSetupSheet: what the person needs to have. Pi signs
    /// in to ChatGPT and Claude with a paid subscription, and to Google only with an access key.
    static func subtitle(for id: String) -> String? {
        switch id.lowercased() {
        case "openai", "openai-codex": return T("Sign in with your ChatGPT subscription", table: "Settings")
        case "anthropic": return T("Sign in with your Claude subscription", table: "Settings")
        case "google": return T("Use your own access key", table: "Settings")
        default: return nil
        }
    }

    /// Short label for the active online service without exposing raw model IDs.
    static func activeLabel(for settings: InferenceSettings) -> String {
        if let pi = settings.activePiModel {
            return displayName(for: pi.providerID, fallback: pi.providerName)
        }
        if let conn = settings.connection, settings.usesOnlineAI {
            return displayName(for: conn.provider.rawValue, fallback: conn.provider.displayName)
        }
        return T("Online AI", table: "App")
    }

    /// The model that answers, by the name its service lists it under ("GPT-6.1 Terra").
    static func modelLabel(for settings: InferenceSettings) -> String {
        settings.activePiModel?.modelDisplayName ?? settings.connection?.modelID ?? activeLabel(for: settings)
    }

    /// Whether a provider belongs in the primary consumer list (ChatGPT, Claude, Google Gemini) vs "More online AIs…".
    static func isPrimaryConsumer(_ id: String) -> Bool {
        consumerIDs.contains(id.lowercased())
    }

    /// Whether a provider is a legacy alias kept only for accounts already signed in.
    static func isLegacyAlias(_ id: String) -> Bool {
        legacyAliasIDs.contains(id.lowercased())
    }

    /// Splits providers into primary consumer choices (signed-in first, then ChatGPT/Claude/Gemini) and secondary ones.
    static func partition(_ providers: [PiProvider]) -> (primary: [PiProvider], more: [PiProvider]) {
        let primary = providers.filter { $0.configured || isPrimaryConsumer($0.id) }
            .sorted { lhs, rhs in
                if lhs.configured != rhs.configured { return lhs.configured }
                let li = consumerIDs.firstIndex(of: lhs.id.lowercased()) ?? Int.max
                let ri = consumerIDs.firstIndex(of: rhs.id.lowercased()) ?? Int.max
                if li != ri { return li < ri }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        let primaryIDs = Set(primary.map(\.id))
        let more = providers.filter { !primaryIDs.contains($0.id) && !isLegacyAlias($0.id) }
        return (primary, more)
    }

    /// Whether a login method is an API-key entry (tucked behind a quiet disclosure in consumer setup).
    static func isAPIKeyMethod(_ method: PiProvider.Method) -> Bool {
        let id = method.id.lowercased()
        let name = method.name.lowercased()
        return id.contains("api") || id == "key" || name.contains("api key") || name.contains("api-schlüssel")
    }
}
