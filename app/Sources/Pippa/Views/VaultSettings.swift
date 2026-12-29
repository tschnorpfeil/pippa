import PippaCore
import SwiftUI

/// Settings → Vault: the private details Pippa may fill in, by name. A value shows only after Touch ID or the password.
struct VaultSettings: View {
    @ObservedObject var page: VaultPage
    @ObservedObject private var passwords = SavedPasswords.shared

    var body: some View {
        SettingsScroll(tab: .vault) {
            if let problem = page.problem { SettingsStatus(symbol: "exclamationmark.circle.fill", color: Theme.bad, text: problem) }
            if let entries = page.entries { if entries.isEmpty { empty } else { list(entries) } }
            if !passwords.entries.isEmpty { pdfPasswords }
        }
        .onAppear { page.load(); if !CheckHome.isActive { passwords.refresh() } }
        .onDisappear { page.lock() }
        // A closed settings window keeps its pages, so SwiftUI's own signals don't come.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if note.object as? NSWindow === SettingsWindow.shared.window { page.lock() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in page.lock() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in page.lock() }
        .sheet(item: Binding(get: { page.sheet }, set: { page.sheet = $0 })) { sheet in VaultEntrySheet(page: page, sheet: sheet) }
        .confirmationDialog(page.deleting.map { T("Delete “%@”?", table: "Vault", $0.label) } ?? "",
                            isPresented: Binding(get: { page.deleting != nil }, set: { if !$0 { page.deleting = nil } }), presenting: page.deleting) { entry in
            Button(T("Delete", table: "Vault"), role: .destructive) { page.delete(entry) }
            Button(T("Cancel", table: "Vault"), role: .cancel) {}
        } message: { _ in
            Text(T("Pippa can’t fill it in anymore, and where it’s shown the AI may read it from then on. You can’t undo this.", table: "Vault"))
        }
    }

    private var empty: some View {
        let title = T("Fill in forms without typing", table: "Vault")
        return VStack(alignment: .leading, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    Text(title).font(Typo.headline).foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    InfoButton(title: title, text: Self.limits)
                }
                Text(T("Save your IBAN or address once, then say “Fill in my IBAN on this page”.", table: "Vault"))
                    .font(Typo.callout).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: Space.m) {
                point("key", T("Kept in your Mac’s Keychain", table: "Vault"))
                point("hand.raised", T("Pippa asks before filling anything in", table: "Vault"))
                point("touchid", T("Your Mac asks for Touch ID or your password", table: "Vault"))
            }
            add
        }
        .padding(Space.xxl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: Space.m) {
            Image(systemName: symbol).font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink3).frame(width: 18).accessibilityHidden(true)
            Text(text).font(Typo.footnote).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What the AI and a website still get to see.
    private static var limits: String {
        T("Your Mac also asks for Touch ID or your password. The website then gets the entry as if you had typed it. In her browser, Pippa hides only the complete long numbers saved here. The AI can read birthdays, short numbers and last digits there, as well as names, home and email addresses. It also reads numbers in letters, mails and files you give Pippa.", table: "Vault")
    }

    private var add: some View { Button(T("Add an Entry…", table: "Vault")) { page.sheet = .add(.iban) }.pippa(.primary) }

    @ViewBuilder private func list(_ entries: [VaultEntry]) -> some View {
        SettingsSection(title: T("Your private details", table: "Vault"),
                        footer: T("Kept in your Mac’s Keychain. Pippa asks before filling anything in. In her browser she hides long numbers from the AI, but not names and addresses.", table: "Vault"),
                        info: Self.limits) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { SettingsDivider() }
                VaultRow(entry: entry, value: page.shown[entry.id], page: page)
            }
        }
        add.frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var pdfPasswords: some View {
        SettingsSection(title: T("Saved PDF passwords", table: "Settings"),
                        footer: passwords.problem ?? T("In your macOS Keychain. Pippa tries them on locked PDFs; the AI never sees them.", table: "Settings")) {
            ForEach(Array(passwords.entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { SettingsDivider() }
                HStack(spacing: Space.l) {
                    SettingsIcon(symbol: "lock.doc")
                    Text(entry.fileName).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: Space.m)
                    Button(T("Remove…", table: "Vault")) { passwords.removing = entry }.pippa(.quiet).fixedSize()
                        .accessibilityLabel(T("Remove the password for %@", table: "Settings", entry.fileName))
                }
                .settingsBlock()
            }
        }
        .confirmationDialog(passwords.removing.map { T("Remove the password for “%@”?", table: "Vault", $0.fileName) } ?? "",
                            isPresented: Binding(get: { passwords.removing != nil }, set: { if !$0 { passwords.removing = nil } }), presenting: passwords.removing) { entry in
            Button(T("Remove", table: "Vault"), role: .destructive) { passwords.remove(entry.id) }
            Button(T("Cancel", table: "Vault"), role: .cancel) {}
        } message: { _ in
            Text(T("The next time Pippa needs this PDF, she asks you for its password.", table: "Vault"))
        }
    }
}

private struct VaultRow: View {
    var entry: VaultEntry
    /// Set while it is shown.
    var value: String?
    var page: VaultPage

    var body: some View {
        HStack(alignment: .top, spacing: Space.l) {
            SettingsIcon(symbol: entry.kind.symbol)
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(entry.label).font(Typo.callout).foregroundStyle(Theme.ink)
                // The kind, unless the label says it already.
                if entry.label != entry.kind.title, entry.kind != .other { Text(entry.kind.title).font(Typo.footnote).foregroundStyle(Theme.ink2) }
                if let value {
                    Text(value).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink).monospacedDigit().textSelection(.enabled).padding(.top, Space.xs)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            // A name alone stands level with its icon and buttons.
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            HStack(spacing: Space.l) {
                Button(value == nil ? T("Show", table: "Vault") : T("Hide", table: "Vault")) { Task { await page.toggle(entry) } }.pippa(.quiet)
                    .accessibilityLabel(value == nil ? T("Show %@", table: "Vault", entry.label) : T("Hide %@", table: "Vault", entry.label))
                Menu {
                    Button(T("Edit…", table: "Vault")) { Task { await page.edit(entry) } }
                    Divider()
                    Button(T("Delete…", table: "Vault"), role: .destructive) { page.deleting = entry }
                } label: { Image(systemName: "ellipsis").frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(Theme.ink2)
                    .accessibilityLabel(T("More for %@", table: "Vault", entry.label))
            }
            .fixedSize()
            .frame(minHeight: 28)
        }
        .settingsBlock()
    }
}

/// A new entry, or a change to one. What is wrong stands under the field it is about.
struct VaultEntrySheet: View {
    var page: VaultPage
    var sheet: VaultPage.Sheet
    private let kindState: State<VaultKind>
    private let labelState: State<String>
    private let valueState: State<String>
    private let problemState: State<VaultProblem?>
    @FocusState private var focus: Field?
    private enum Field { case label, value }

    init(page: VaultPage, sheet: VaultPage.Sheet, value: String = "", problem: VaultProblem? = nil) {
        self.page = page
        self.sheet = sheet
        problemState = State(initialValue: problem)
        switch sheet {
        case .add(let kind):
            kindState = State(initialValue: kind)
            labelState = State(initialValue: page.suggestedLabel(kind))
            valueState = State(initialValue: value)
        case .edit(let entry, let kept):
            kindState = State(initialValue: entry.kind)
            labelState = State(initialValue: entry.label)
            valueState = State(initialValue: kept)
        }
    }

    private var isNew: Bool { if case .add = sheet { true } else { false } }
    private var kind: VaultKind { kindState.wrappedValue }
    private var canSave: Bool { ![labelState, valueState].contains { $0.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            Text(isNew ? T("New entry", table: "Vault") : T("Edit entry", table: "Vault")).font(Typo.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Space.s) {
                caption(T("What is it?", table: "Vault"))
                Picker(T("What is it?", table: "Vault"), selection: kindState.projectedValue) {
                    ForEach(VaultKind.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            field(T("Your entry", table: "Vault"), text: valueState, prompt: prompt, field: .value, long: kind == .address || kind == .other, note: nil)
            field(T("Label", table: "Vault"), text: labelState, prompt: "", field: .label, long: false,
                  note: T("The AI sees this label. Keep private details out.", table: "Vault"))
            HStack(spacing: Space.m) {
                Spacer(minLength: 0)
                Button(T("Cancel", table: "Vault")) { page.sheet = nil }.keyboardShortcut(.cancelAction).pippa(.secondary)
                Button(T("Save", table: "Vault"), action: save).keyboardShortcut(.defaultAction).pippa(.primary).disabled(!canSave)
            }
        }
        .font(Typo.callout).foregroundStyle(Theme.ink)
        .padding(Space.x3)
        .frame(width: 440)
        .background(Color(nsColor: Theme.chatTint))
        .onAppear { focus = .value }
        // A label the person didn't change follows the kind.
        .onChange(of: kind) { old, new in
            problemState.wrappedValue = nil
            if isNew, labelState.wrappedValue == page.suggestedLabel(old) { labelState.wrappedValue = page.suggestedLabel(new) }
        }
    }

    private var prompt: String {
        switch kind {
        case .iban: "DE00 0000 0000 0000 0000 00"
        case .card: "0000 0000 0000 0000"
        case .address: T("Street and number, postcode, town", table: "Vault")
        case .email: "name@example.org"
        default: ""
        }
    }

    private func caption(_ text: String) -> some View { Text(text).font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink2) }

    @ViewBuilder private func field(_ title: String, text: State<String>, prompt: String, field: Field, long: Bool, note: String?) -> some View {
        let wrong = problemState.wrappedValue.flatMap { $0.isAboutLabel == (field == .label) ? $0.errorDescription : nil }
        VStack(alignment: .leading, spacing: Space.s) {
            caption(title)
            TextField(title, text: text.projectedValue, prompt: Text(prompt).foregroundStyle(Theme.ink3), axis: long ? .vertical : .horizontal)
                .labelsHidden()
                .textFieldStyle(.plain).font(Typo.body).lineLimit(long ? 2...5 : 1...1)
                // Nothing typed here goes to spelling, completion or Writing Tools.
                .autocorrectionDisabled().writingToolsBehavior(.disabled)
                .focused($focus, equals: field)
                .onChange(of: text.wrappedValue) { _, _ in if wrong != nil { problemState.wrappedValue = nil } }
                .padding(.horizontal, Space.ml).padding(.vertical, Space.m)
                .background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .strokeBorder(wrong != nil ? Theme.bad : focus == field ? Theme.accent.opacity(0.55) : Theme.hairlineLifted, lineWidth: 1)
                }
            if let wrong { SettingsStatus(symbol: "exclamationmark.circle.fill", color: Theme.bad, text: wrong) } else if let note { SettingsNote(note) }
        }
    }

    private func save() {
        guard canSave else { return }
        problemState.wrappedValue = page.save(sheet, label: labelState.wrappedValue, kind: kind, value: valueState.wrappedValue)
        if let problem = problemState.wrappedValue { focus = problem.isAboutLabel ? .label : .value }
    }
}

/// Under an answer in which `remember` refused a number: the place where it belongs.
struct VaultOfferCard: View {
    var kind: VaultKind
    var open: () -> Void
    var dismiss: () -> Void

    var body: some View {
        HStack(spacing: Space.ml) {
            SettingsIcon(symbol: kind.symbol)
            VStack(alignment: .leading, spacing: 1) {
                Text(T("Numbers like this belong in the Vault", table: "Vault")).font(Typo.callout.weight(.semibold)).fontDesign(.rounded).foregroundStyle(Theme.ink)
                Text(T("From there Pippa can fill it in without showing it to the AI.", table: "Vault")).font(Typo.footnote).foregroundStyle(Theme.ink2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: Space.m)
            ActionPill(title: T("Open Vault", table: "Vault"), primary: true, action: open)
            GhostButton(title: T("Hide", table: "Vault"), symbol: "xmark", compact: true, action: dismiss)
        }
        .padding(.leading, Space.card).padding(.trailing, Space.m).padding(.vertical, Space.ml)
        .frame(maxWidth: Layout.cardMax, alignment: .leading)
        .raised(Radius.card)
        .accessibilityElement(children: .contain)
    }
}

private extension VaultKind {
    var symbol: String {
        switch self {
        case .name: "person"
        case .address: "house"
        case .birthday: "calendar"
        case .phone: "phone"
        case .email: "envelope"
        case .iban: "building.columns"
        case .card: "creditcard"
        case .insuranceNumber: "cross.case"
        case .customerNumber: "number"
        case .idNumber: "person.text.rectangle"
        case .other: "lock"
        }
    }
}

private extension VaultProblem {
    var isAboutLabel: Bool { [.emptyLabel, .labelTooLong, .labelCharacters, .labelTaken, .labelHoldsNumber].contains(self) }
}
