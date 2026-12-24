import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// The Vault's pictures: the settings page empty, with one and with many entries, its sheets, the cards before filling in and
/// the offer. Invented people, sites and numbers, in a Vault that exists only in memory.
extension SnapshotArea {
    static let vault = SnapshotArea("vault") {
        let german = Bundle.module.preferredLocalizations.first == "de"
        let samples: [(label: String, kind: VaultKind, value: String)] = [
            ("IBAN", .iban, "DE89370400440532013000"),
            (german ? "Adresse" : "Address", .address, "Lindenstraße 12\n50674 Köln"),
            (german ? "Kundennummer Stadtwerke" : "Utility customer number", .customerNumber, "SW-4711-20931"),
            (german ? "Krankenversicherung" : "Health insurance", .insuranceNumber, "A123456789"),
            (german ? "Telefonnummer" : "Phone number", .phone, "+49 221 5550142"),
            ("Name", .name, "Annika Beispielmann"),
            (german ? "Kreditkarte der Hausverwaltung GmbH" : "Property management credit card", .card, "4111 1111 1111 1111"),
            (german ? "Steuernummer der Eltern" : "Parents’ tax number", .idNumber, "217/5950/0021"),
            (german ? "Geburtstag" : "Birthday", .birthday, "07.02.1980"),
        ]
        func vault(_ count: Int) -> Vault {
            let vault = Vault(store: MemoryVaultStore(), unlock: NothingToUnlock())
            for item in samples.prefix(count) { _ = try? vault.save(label: item.label, kind: item.kind, value: item.value) }
            return vault
        }
        @MainActor func page(_ count: Int) -> VaultPage { let page = VaultPage(vault: vault(count)); page.load(); return page }
        @MainActor func settings(_ name: String, _ page: VaultPage, passwords: [String] = [], shows: Bool = false) -> SnapshotScene {
            SnapshotScene("vault-" + name, size: NSSize(width: SettingsWindow.width, height: 400), chrome: false, fits: true, prepare: {
                SavedPasswords.shared.showForSnapshot(passwords.map { .init(id: UUID(), fileName: $0) })
            }) {
                SettingsView(tab: .vault, settings: .shared, setup: .shared, vault: page).task {
                    if shows, page.shown.isEmpty, let iban = page.entries?.first(where: { $0.kind == .iban }) { await page.toggle(iban) }
                }
            }
        }
        @MainActor func sheet(_ name: String, _ view: VaultEntrySheet) -> SnapshotScene {
            SnapshotScene("vault-" + name, size: NSSize(width: 440, height: 400), chrome: false, fits: true) { view }
        }
        /// The real card: `browse` asks on an invented page.
        @MainActor func card(_ name: String, width: CGFloat = 900, host site: String = "service.stadtwerke.example", _ fields: [(String, String)], submits: Bool = false) -> SnapshotScene {
            .chat("vault-" + name, width: width) {
                ChatModel.shared.showSample([Conversation(id: "vault", title: "Stadtwerke", updated: Date(), messages: [
                    ChatMessage(role: .user, text: german ? "Füll meine Daten auf dieser Seite aus." : "Fill in my details on this page."), ChatMessage(role: .assistant, text: ""),
                ])], current: "vault", answering: true)
                let approvals = Approvals.shared
                for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
                approvals.present("snapshot")
                let demo = DemoIntegrations(granted: true)
                var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo, now: Date()))
                host.vault = vault(samples.count)
                host.browser = DemoBrowserOperator { url, id in
                    BrowserSnapshot(snapshotId: id, url: url.absoluteString, title: "", text: "", refs: fields.enumerated().map {
                        BrowserElementRef(ref: "@e\($0.offset + 1)", role: "textbox", name: $0.element.0, type: "text")
                    } + [BrowserElementRef(ref: "@e9", role: "button", name: german ? "Weiter" : "Continue", type: "submit", submitsForm: true)])
                }
                host.resolveHostIsPrivate = { _ in false }
                host.confirmBrowser = { step, title, message, _ in
                    step != "vault" ? true : await PippaMCPService.confirmBrowser(title: title, message: message, asksForAccess: true, options: [T("Don’t Fill In", table: "Vault"), T("Fill In", table: "Vault")])
                }
                let browser = PippaMCPBrowserTool(host: host, turn: UUID())
                Task {
                    _ = await browser.call(["action": "open", "url": "https://\(site)/form"])
                    var form: [String: Any] = ["action": "form", "fields": fields.enumerated().map { ["ref": "@e\($0.offset + 1)", "text": $0.element.1] }]
                    if submits { form["submit"] = "@e9" }
                    _ = await browser.call(form)
                    approvals.dismiss("snapshot")
                }
            }
        }
        let one = page(1), iban = ("IBAN", "{{vault:IBAN}}"), address = (german ? "Anschrift" : "Postal address", "{{vault:\(samples[1].label)}}")
        let long = "www.stadtwerke.example." + [63, 40].map { String(repeating: "a", count: $0) }.joined(separator: ".") + ".strange.example"
        return [
            settings("page-empty", page(0)), settings("page-one", one),
            settings("page-many", page(samples.count), passwords: ["Gehaltsabrechnung-Oktober.pdf", "Kontoauszug-November.pdf"], shows: true),
            sheet("sheet-new", VaultEntrySheet(page: one, sheet: .add(.card))),
            sheet("sheet-typo", VaultEntrySheet(page: one, sheet: .add(.iban), value: "DE89 3704 0044 0532 0130 01", problem: .wrongIBAN)),
            sheet("sheet-second", VaultEntrySheet(page: one, sheet: .add(.idNumber), value: "L01X00T47 31.12.2030", problem: .moreThanTheNumber)),
            card("card-iban", [iban]),
            card("card-narrow", width: 640, [iban]),
            card("card-form", [iban, address, (german ? "Betrag" : "Amount", "84,20 €")], submits: true),
            card("card-open", [address]),
            card("card-long", host: long, [iban]),
            .chat("vault-offer", height: 560) {
                var refused = ChatMessage(role: .assistant, text: german ? "Deine IBAN merke ich mir nicht in meinen Notizen. Dafür gibt es den Tresor."
                                          : "I don’t keep your IBAN in my notes. The Vault is the place for it.")
                refused.vaultOffer = VaultKind.iban.rawValue
                refused.duration = 4
                ChatModel.shared.showSample([Conversation(id: "offer", title: "IBAN", updated: Date(), messages: [
                    ChatMessage(role: .user, text: german ? "Merk dir meine IBAN." : "Remember my IBAN."), refused,
                ])], current: "offer", answering: false)
            },
        ]
    }
}
