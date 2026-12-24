import SwiftUI

extension View {
    /// The question before websites' data is deleted, the same from the panel's menu and from Settings. Only Delete deletes.
    func asksToDelete(_ question: Binding<BrowserDataQuestion?>, in browser: WKBrowserSession, then done: @escaping (Bool) -> Void = { _ in }) -> some View {
        confirmationDialog(question.wrappedValue?.title ?? "", isPresented: Binding(get: { question.wrappedValue != nil }, set: { if !$0 { question.wrappedValue = nil } }),
                           presenting: question.wrappedValue) { asked in
            if asked != .failed {
                Button(T("Delete", table: "Views"), role: .destructive) {
                    Task {
                        let isGone = await browser.delete(asked)
                        if !isGone { question.wrappedValue = .failed }
                        done(isGone)
                    }
                }
                Button(T("Cancel", table: "Browser"), role: .cancel) {}
            } else {
                Button(T("OK", table: "App"), role: .cancel) {}
            }
        } message: { Text($0.message) }
    }
}

/// Settings → Permissions: what all websites stored in Pippa's browser.
struct BrowserDataSettings: View {
    var browser = WKBrowserSession.shared
    private let questionState = State<BrowserDataQuestion?>(initialValue: nil)
    private let isDeletedState = State(initialValue: false)

    var body: some View {
        SettingsSection(title: T("Pippa’s Browser", table: "Composer")) {
            SettingsRow(title: T("Cookies and sign-ins of all websites", table: "Browser"),
                        detail: isDeletedState.wrappedValue ? T("Deleted. Websites you open from now on can store new ones.", table: "Browser")
                            : T("They stay on this Mac, so you’re still signed in next time.", table: "Browser")) {
                Button(T("Delete…", table: "Vault"), role: .destructive) { questionState.wrappedValue = .all }
                    .pippa(.secondary)
                    .accessibilityLabel(T("Delete Cookies and Sign-Ins…", table: "Browser"))
            }
        }
        .asksToDelete(questionState.projectedValue, in: browser) { isDeletedState.wrappedValue = $0 }
    }
}
