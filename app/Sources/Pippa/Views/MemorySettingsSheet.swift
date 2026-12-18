import AppKit
import PippaCore
import SwiftUI

/// Calm sheet for viewing and forgetting personal details Pippa saved across chats.
struct MemorySettingsSheet: View {
    @ObservedObject private var chat = ChatModel.shared
    @ObservedObject private var settings = SettingsModel.shared
    var close: () -> Void
    var onChange: (() -> Void)?

    private let factsState = State<[String]>(initialValue: [])
    private var facts: [String] {
        get { factsState.wrappedValue }
        nonmutating set { factsState.wrappedValue = newValue }
    }
    private let confirmClearState = State(initialValue: false)
    private var confirmClear: Bool {
        get { confirmClearState.wrappedValue }
        nonmutating set { confirmClearState.wrappedValue = newValue }
    }
    private let errorState = State<String?>(initialValue: nil)
    private var errorMessage: String? {
        get { errorState.wrappedValue }
        nonmutating set { errorState.wrappedValue = newValue }
    }
    private let sharedWithOnlineState = State(initialValue: false)

    private var memoryURL: URL {
        PiConversationDefault.memoryFile(support: Pippa.supportDirectory)
    }

    private var busy: Bool {
        settings.isActiveWork || chat.isAnswering
    }

    private var subtitle: String {
        let current = settings.inferenceSettings
        if current.usesOnlineAI, current.capabilities.local.memory, sharedWithOnlineState.wrappedValue {
            return T("Details Pippa saved across your chats. Shared with %@ while Mac access is on.",
                     table: "Settings", OnlineServiceNames.activeLabel(for: current))
        }
        return T("Details Pippa saved across your chats. Everything stays on this Mac.", table: "Settings")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(T("What Pippa remembers", table: "Settings"))
                    .font(Typo.headline)
                    .foregroundStyle(Theme.ink)
                SettingsNote(subtitle)
            }

            if facts.isEmpty {
                emptyState
            } else {
                factsList
            }

            if busy {
                SettingsNote(T("Wait for Pippa to finish answering before changing saved details.", table: "Settings"))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.need)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: Space.xl) {
                if !facts.isEmpty {
                    Button(T("Forget everything…", table: "Settings")) {
                        confirmClear = true
                    }
                    .pippa(.quiet)
                    .disabled(busy)
                }
                Spacer()
                Button(T("Done", table: "Views")) { close() }
                    .keyboardShortcut(.cancelAction)
                    .pippa(.primary)
            }
        }
        .font(Typo.callout)
        .foregroundStyle(Theme.ink)
        .padding(Space.x3)
        .frame(width: 480)
        .background(Color(nsColor: Theme.chatTint))
        .onAppear { reload() }
        .onChange(of: chat.isAnswering) { _, isAnswering in
            if !isAnswering {
                reload()
                onChange?()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reload()
        }
        .task(id: settings.inferenceSettings) { await resolveMacAccess() }
        .confirmationDialog(T("Forget everything Pippa remembers?", table: "Settings"),
                            isPresented: confirmClearState.projectedValue) {
            Button(T("Forget Everything", table: "Settings"), role: .destructive) { clearAll() }
            Button(T("Cancel", table: "Settings"), role: .cancel) {}
        } message: {
            Text(facts.count == 1
                 ? T("Pippa will forget this saved detail. You can always tell her again in chat.", table: "Settings")
                 : T("Pippa will forget all %lld saved details. You can always tell her again in chat.", table: "Settings", facts.count))
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Image(systemName: "sparkles")
                .font(Typo.body)
                .foregroundStyle(Theme.ink3)
                .accessibilityHidden(true)
            Text(T("Pippa hasn’t saved any details about you yet. You can tell her things in chat, like “Remember I prefer short answers”.", table: "Settings"))
                .font(Typo.callout)
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        }
    }

    private var factsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                    if index > 0 { SettingsDivider() }
                    HStack(alignment: .top, spacing: Space.l) {
                        Text(fact)
                            .font(Typo.callout)
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            remove(fact)
                        } label: {
                            Image(systemName: "xmark")
                                .font(Typo.caption.weight(.semibold))
                                .foregroundStyle(busy ? Theme.ink3 : Theme.ink2)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .help(T("Forget this detail", table: "Settings"))
                        .accessibilityLabel(T("Forget %@", table: "Settings", fact))
                    }
                    .padding(.vertical, Space.ml)
                }
            }
            .padding(.horizontal, Space.xl)
            .padding(.vertical, Space.xs)
        }
        .frame(maxHeight: 280)
        .background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        }
    }

    private func reload() {
        facts = PersonalMemoryStore.load(from: memoryURL)
    }

    private func resolveMacAccess() async {
        let current = settings.inferenceSettings
        guard current.usesOnlineAI, current.macAccess != nil else {
            sharedWithOnlineState.wrappedValue = false
            return
        }
        let active = await Task.detached { ShareDestination.active(current) }.value
        guard !Task.isCancelled, settings.inferenceSettings == current else { return }
        sharedWithOnlineState.wrappedValue = current.allowsMacAccess(active)
    }

    private func remove(_ fact: String) {
        guard !busy else { return }
        do {
            facts = try PersonalMemoryStore.remove(fact: fact, in: memoryURL)
            errorMessage = nil
            PiSession.shared.settingsChanged()
            onChange?()
        } catch {
            errorMessage = T("Couldn’t update saved details. Please try again.", table: "Settings")
        }
    }

    private func clearAll() {
        guard !busy else { return }
        do {
            try PersonalMemoryStore.clear(at: memoryURL)
            facts = []
            errorMessage = nil
            PiSession.shared.settingsChanged()
            onChange?()
        } catch {
            errorMessage = T("Couldn’t update saved details. Please try again.", table: "Settings")
        }
    }
}
