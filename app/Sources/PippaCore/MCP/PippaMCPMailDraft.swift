import Foundation

extension PippaMCPWriteTools {
    // MARK: mail_draft

    static let draftReplyError = "reply_to cannot be an unsent draft from Drafts. Open or edit the draft in Mail, or reply to an inbox or sent email."

    func mailDraft(_ input: Input) async -> PippaMCPToolResult {
        guard var body = input.text("body") else { return Self.invalid("body is required.") }
        // In the proof of concept, a 12B model wrote line breaks doubly escaped ("\\n" instead of a break): without a real break
        // this is translated back, otherwise "\n" would appear literally in the mail.
        if !body.contains("\n"), body.contains("\\n") { body = body.replacingOccurrences(of: "\\n", with: "\n") }
        guard body.count <= Self.mailBodyLimit else { return Self.invalid("body is too long.") }
        let draft: MailDraft
        if let replyTo = input.text("reply_to") {
            let label = L("reply", table: "MCP")
            func notDone(_ reason: String) -> PippaMCPWriteReceipt { PippaMCPWriteReceipt(action: "mailDraft", outcome: "failed", name: label, reason: reason) }
            let source: MailReplySource
            var locator: MailLocator?
            var mailbox: MailBoxKind?
            var explicitReplyTo: String?
            // front_read gives the model the selected email's messageID: as reply_to it names that email and only that one.
            let isPath = replyTo.hasPrefix("/") || replyTo.hasPrefix("~") || replyTo.hasPrefix("file://")
            let wantedID = isPath ? nil : MailReplySource.canonicalMessageID(replyTo)
            if wantedID != nil || replyTo.lowercased() == "selected" {
                if case .blocked(let status, let tell) = await ensure(.mail) { return Self.blocked(status, tell, receipt: notDone(status)) }
                do {
                    guard let mail = try await host.integrations.selectedMail() else {
                        return Self.blocked("nothing_selected", L("No mail is selected in Mail. Select one and ask again.", table: "MCP"), receipt: notDone("nothingSelected"))
                    }
                    if mail.isUnsentDraft { return Self.invalid(Self.draftReplyError) }
                    guard let found = mail.replySource else {
                        return Self.blocked("no_message_id", L("Pippa can’t reply to this mail in its thread. Copy the text and reply in Mail yourself.", table: "MCP"),
                                            receipt: notDone("noMessageID"))
                    }
                    if let wantedID, found.messageID != wantedID {
                        return Self.invalid("reply_to is not the email selected in Mail. Use its mail_ref from mail_search or its eml_path; selected means the email selected now.")
                    }
                    let strictSelected = mail.locator.flatMap {
                        MailLocator(account: $0.account, path: $0.path, mailID: $0.mailID, accountID: $0.accountID, strict: true)
                    }
                    source = found; locator = strictSelected ?? mail.locator; mailbox = mail.mailboxKind; explicitReplyTo = mail.explicitReplyTo
                } catch {
                    return failure(error, .mail, receipt: notDone("failed"))
                }
            } else if MailPageStore.isToken(replyTo, prefix: "m") {
                // A mail_ref from this answer's mail_search: exactly that message, checked like mail_read checks it.
                switch await replySource(ref: replyTo) {
                case .found(let found, let at, let kind, let explicit):
                    source = found; locator = at; mailbox = kind; explicitReplyTo = explicit
                case .notDone(let result): return result
                }
            } else {
                var path = replyTo
                if path.hasPrefix("file://"), let url = URL(string: path) { path = url.path }
                path = (path as NSString).expandingTildeInPath
                guard path.hasPrefix("/") else { return Self.invalid("reply_to must be a mail_ref from mail_search, the exact absolute path of the email file (eml_path), or selected.") }
                let url = URL(fileURLWithPath: path)
                let filedOrigin = MailFiling.origin(for: url)
                if filedOrigin?.mailbox == .drafts { return Self.invalid(Self.draftReplyError) }
                guard let inspected = MailReplySource.inspect(from: url) else {
                    return Self.invalid("reply_to is not an email file Pippa can reply to (.eml with Message-ID). Use the exact path from the message, or selected.")
                }
                if inspected.isDraft { return Self.invalid(Self.draftReplyError) }
                if filedOrigin?.requiresStrictLocator == true, filedOrigin?.locator?.strict != true {
                    return Self.blocked("not_found", L("Pippa couldn’t find the original mail in Mail, so no reply was created.", table: "MCP"),
                                        receipt: notDone("not_found"))
                }
                if case .blocked(let status, let tell) = await ensure(.mail, openMail: true) { return Self.blocked(status, tell, receipt: notDone(status)) }
                source = inspected.source
                locator = filedOrigin?.locator
                mailbox = filedOrigin?.mailbox
                explicitReplyTo = inspected.explicitReplyTo
            }
            if mailbox == .sent {
                let explicit = explicitReplyTo.map(MailAddress.parse)
                if let explicit, let address = explicit.address {
                    draft = MailDraft(messageID: source.messageID, to: address, toName: explicit.name, subject: source.subject, body: body,
                                      isReply: true, locator: locator, keepMailRecipients: false)
                } else {
                    draft = MailDraft(messageID: source.messageID, to: nil, toName: nil, subject: source.subject, body: body,
                                      isReply: true, locator: locator, keepMailRecipients: true)
                }
            } else {
                let address = source.replyTo.map(MailAddress.parse)
                draft = MailDraft(messageID: source.messageID, to: address?.address, toName: address?.name, subject: source.subject, body: body,
                                  isReply: true, locator: locator, keepMailRecipients: false)
            }
        } else {
            guard let subject = input.text("subject") else {
                return Self.invalid("A new email needs subject (and to). To reply, give reply_to: the exact path of the shown email file, or selected.")
            }
            // "Name <address>" counts too, by its address alone. Two addresses are not one with a long name.
            let named = input.text("to"), to = named.flatMap { $0.count { $0 == "@" } == 1 ? MailAddress.parse($0).address : nil }
            guard named == nil || to != nil else { return Self.invalid("to must be one email address.") }
            if case .blocked(let status, let tell) = await ensure(.mail, openMail: true) {
                return Self.blocked(status, tell, receipt: PippaMCPWriteReceipt(action: "mailDraft", outcome: "failed", name: Self.quoted(subject), reason: status))
            }
            draft = MailDraft(messageID: nil, to: to, toName: nil, subject: Self.singleLine(subject, max: 200), body: body, isReply: false, exactSubject: true)
        }
        return await insert(draft)
    }

    private enum RefSource { case found(MailReplySource, MailLocator?, MailBoxKind?, String?), notDone(PippaMCPToolResult) }

    /// The original a `mail_ref` names, only in the answer that searched and only when the whole locator still matches
    /// (account id, mailbox path, Mail id, Message-ID, date). An unknown, old or changed reference writes nothing.
    private func replySource(ref token: String) async -> RefSource {
        let label = L("reply", table: "MCP")
        func notDone(_ status: String) -> RefSource {
            .notDone(Self.blocked(status, L("Pippa couldn’t find the original mail in Mail, so no reply was created.", table: "MCP"),
                                  receipt: PippaMCPWriteReceipt(action: "mailDraft", outcome: "failed", name: label, reason: status)))
        }
        // The answer this request belongs to owns the search's references; any other answer finds none.
        let (active, generation) = host.turns.capture()
        guard active == nil || active?.writes === scope, let reader = host.mailAccounts,
              let ref = host.mailPages.ref(token, turn: generation) else { return notDone("stale_ref") }
        if ref.mailbox == .drafts { return .notDone(Self.invalid(Self.draftReplyError)) }
        if case .blocked(let status, let tell) = await ensure(.mail, openMail: true) {
            return .notDone(Self.blocked(status, tell, receipt: PippaMCPWriteReceipt(action: "mailDraft", outcome: "failed", name: label, reason: status)))
        }
        guard host.turns.isLive(active, generation: generation) else {
            return .notDone(Self.stopped(receipt: PippaMCPWriteReceipt(action: "mailDraft", outcome: "cancelled", name: label, reason: "stopped")))
        }
        do {
            guard let found = try await PippaMCPTools.resolve(ref, reader: reader), let source = found.message.replySource else { return notDone("not_found") }
            if found.message.isUnsentDraft { return .notDone(Self.invalid(Self.draftReplyError)) }
            guard host.turns.isLive(active, generation: generation) else {
                return .notDone(Self.stopped(receipt: PippaMCPWriteReceipt(action: "mailDraft", outcome: "cancelled", name: label, reason: "stopped")))
            }
            guard let strictLocator = MailLocator(account: ref.account.name, path: ref.path, mailID: ref.mailID, accountID: ref.account.id, strict: true) else {
                return notDone("not_found")
            }
            return .found(source, strictLocator, ref.mailbox ?? found.message.mailboxKind, found.message.explicitReplyTo)
        } catch {
            return .notDone(failure(error, .mail, receipt: PippaMCPWriteReceipt(action: "mailDraft", outcome: "failed", name: label, reason: "failed")))
        }
    }

    private func insert(_ draft: MailDraft) async -> PippaMCPToolResult {
        let name = Self.quoted(draft.replySubject)
        func receipt(_ outcome: String, _ reason: String) -> PippaMCPWriteReceipt {
            PippaMCPWriteReceipt(action: "mailDraft", outcome: outcome, name: name, reason: reason)
        }
        let result: MailInsertResult
        var outgoingID: Int?, mailProcess: Int32?
        let lease = PippaMCPWriteLease.current
        let row: PippaMCPRunRow?
        do {
            try lease?.check()
            var fields = ["subject": draft.replySubject]
            fields["inReplyTo"] = draft.messageID
            row = try await PippaMCPRunRow.dispatch(host, lease: lease, tool: "mail_draft", object: RunObject(kind: "mail.draft", fields: fields),
                                                    label: name, after: ["mailbox": "Drafts"])
        } catch {
            if error is CancellationError { return Self.stopped(receipt: receipt("cancelled", "stopped")) }
            return Self.blocked("unavailable", L("Mail didn’t create the reply. Nothing is in Mail; try again in a moment.", table: "MCP"),
                                receipt: receipt("failed", "journalUnavailable"))
        }
        do {
            try lease?.check()
            if let sender = host.mailSender {
                let inserted = try await sender.insertDraft(draft)
                result = inserted.result; outgoingID = inserted.outgoingID; mailProcess = inserted.mailProcess
            } else {
                result = try await host.integrations.insertReply(draft)
            }
        } catch {
            await row?.abandon(dispatched: lease?.hasDispatched == true || error as? MailReplyFailure == .unconfirmed)
            return insertFailure(error, receipt: receipt)
        }
        // Mail itself confirms the text of a saved reply; an opened window or a new mail cannot be read back.
        await row?.complete(verified: result == .reply ? true : nil)
        // Only a draft whose fields Mail confirmed gets an id `mail_send` accepts, and only for this conversation.
        // Without the Mail process that has the window, its id could later name another draft: no id then.
        let draftID: String? = if result != .replyNeedsPaste, let outgoingID, let mailProcess, let owner = scope.draftOwner {
            host.mailDrafts.register(outgoingID: outgoingID, process: mailProcess, owner: owner, created: host.mailSendSettle.now())
        } else { nil }
        let done = inserted(draft, result: result, draftID: draftID)
        return row != nil && result == .reply ? Self.verified(done, matched: true, integration: .mail) : done
    }

    private func insertFailure(_ error: Error, receipt: (String, String) -> PippaMCPWriteReceipt) -> PippaMCPToolResult {
        switch error {
        case MailReplyFailure.unconfirmed:
            // A reply window may be open, its content is unknown: neither "created" nor "not created".
            return PippaMCPToolResult(text: PippaMCPTools.json([
                "done": false, "state": "unclear", "sent": false,
                "tell": L("Pippa isn’t sure whether a reply opened in Mail. Please look in Mail before trying again. Nothing was sent.", table: "MCP"),
                "next": "Repeat the sentence in tell. Do not try again in this answer.",
            ]), isError: false, receipt: receipt("unclear", "unconfirmed"))
        case let failure as MailReplyFailure:
            let (status, tell): (String, String) = switch failure {
            case .missingOriginal: ("not_found", L("Pippa couldn’t find the original mail in Mail, so no reply was created.", table: "MCP"))
            case .ambiguousOriginal: ("ambiguous", L("Mail has several mails with the same identity, so Pippa created no reply.", table: "MCP"))
            case .searchIncomplete: ("search_incomplete", L("Mail didn’t answer in time while Pippa looked for the original mail. Nothing was created; try again in a moment.", table: "MCP"))
            default: ("not_created", L("Mail didn’t create the reply. Nothing is in Mail; try again in a moment.", table: "MCP"))
            }
            return Self.blocked(status, tell, receipt: receipt("failed", status))
        default:
            return self.failure(error, .mail, receipt: receipt("failed", "failed"))
        }
    }

    private func inserted(_ draft: MailDraft, result: MailInsertResult, draftID: String?) -> PippaMCPToolResult {
        let name = Self.quoted(draft.replySubject)
        func receipt(_ outcome: String, _ reason: String) -> PippaMCPWriteReceipt {
            PippaMCPWriteReceipt(action: "mailDraft", outcome: outcome, name: name, reason: reason)
        }
        let (state, reason, next): (String, String, String) = switch result {
        case .reply: ("draft_saved", "reply",
                      "The reply is saved as an unsent draft in Mail, in the thread. Say that in one sentence; the card shows the text, do not repeat it. Never say it was sent.")
        case .replyNeedsPaste: ("opened_text_unconfirmed", "opened",
                                "The reply is open in Mail, but Mail did not confirm the text in it. Say so: the card under the answer has the text to copy and paste, do not repeat it. Nothing was sent.")
        case .newMessage: ("new_mail_open", "newMessage",
                           "A new unsent email is open in Mail. Say that in one sentence; the card shows the text, do not repeat it. Never say it was sent.")
        }
        var data: [String: Any] = ["subject": draft.replySubject]
        if let to = draft.to { data["to"] = to }
        if let draftID { data["id"] = draftID }
        let sendable = draftID == nil ? "" : " Only if the person asks to send it: mail_send with draft.id."
        return PippaMCPToolResult(text: PippaMCPTools.json(["done": true, "state": state, "sent": false, "draft": data, "next": next + sendable]),
                                  isError: false, receipt: receipt("done", reason),
                                  card: .mailDraft(MailDraftCard(draft: draft, result: result, draftID: draftID)))
    }

    public static func quoted(_ subject: String) -> String { L("“%@”", table: "MCP", singleLine(subject, max: 80)) }
}
