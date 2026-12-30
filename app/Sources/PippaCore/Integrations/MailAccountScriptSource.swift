import Foundation

extension MailAccountScript {
    /// `MailScript.messageInfo` is reused for reading one message, so the same fields come back as from `mail_read`.
    static let source = MailScript.source + moveSource + """

    on accountInboxes()
        set out to {}
        tell application id "com.apple.mail"
            try
                with timeout of 20 seconds
                    repeat with box in (mailboxes of inbox)
                        set acctID to ""
                        set acctName to ""
                        try
                            set acct to account of box
                            set acctID to (id of acct) as text
                            set acctName to (name of acct) as text
                        on error number errNum
                            my rethrowAccess(errNum)
                        end try
                        set end of out to {acctID, acctName}
                    end repeat
                end timeout
            on error number errNum
                return my problem(errNum)
            end try
        end tell
        return {"ok", out}
    end accountInboxes

    on rethrowAccess(errNum)
        if errNum is -1712 or errNum is -1743 or errNum is -1744 then error number errNum
    end rethrowAccess

    on inboxOf(acctID)
        return my boxOf(acctID, "inbox")
    end inboxOf

    -- The account's child of Mail's top-level In, Sent or Drafts mailbox; a list names any mailbox by its whole path.
    on boxOf(acctID, boxKind)
        if class of boxKind is list then
            set box to my boxAt(acctID, boxKind)
            if box is missing value then error "gone" number -1728
            return box
        end if
        tell application id "com.apple.mail"
            if boxKind is "sent" then
                set boxes to mailboxes of sent mailbox
            else if boxKind is "drafts" then
                set boxes to mailboxes of drafts mailbox
            else
                set boxes to mailboxes of inbox
            end if
            repeat with box in boxes
                set boxID to ""
                try
                    set boxID to (id of (account of box)) as text
                on error number errNum
                    my rethrowAccess(errNum)
                end try
                if boxID is acctID then return contents of box
            end repeat
        end tell
        error "gone" number -1728
    end boxOf

    on datedBySent(boxKind)
        return (boxKind is "sent" or boxKind is "drafts")
    end datedBySent

    -- When a message is dated: sent (else received) for Sent and Drafts, received everywhere else.
    on dateOf(m, boxKind)
        tell application id "com.apple.mail"
            set d to missing value
            if my datedBySent(boxKind) then
                try
                    set d to date sent of m
                on error number errNum
                    my rethrowAccess(errNum)
                end try
            end if
            if d is missing value then
                try
                    set d to date received of m
                on error number errNum
                    my rethrowAccess(errNum)
                end try
            end if
            return d
        end tell
    end dateOf

    -- Where Mail says a message is: its account's id and the whole mailbox path, top first.
    on identityOf(m)
        tell application id "com.apple.mail"
            set box to mailbox of m
            set acctID to (id of (account of box)) as text
            set boxPath to {(name of box) as text}
            set cur to box
            repeat 31 times
                try
                    set parentBox to container of cur
                    if parentBox is missing value then return {acctID, boxPath}
                    set parentClass to class of parentBox
                    if parentClass is in {account, imap account, iCloud account, pop account} then
                        if (id of parentBox as text) is acctID then return {acctID, boxPath}
                        error "wrong mailbox account" number -1728
                    end if
                    if parentClass is not mailbox and parentClass is not «class mbxc» then error "unknown mailbox root" number -1728
                    set beginning of boxPath to (name of parentBox) as text
                    set cur to parentBox
                on error number errNum
                    my rethrowAccess(errNum)
                    error "unknown mailbox root" number -1728
                end try
            end repeat
            error "mailbox path too deep" number -1728
        end tell
    end identityOf

    on identityOrNone(m)
        try
            return my identityOf(m)
        on error number errNum
            my rethrowAccess(errNum)
            return {"", {}}
        end try
    end identityOrNone

    -- Every match is read in bulk (one Apple Event per property), never message by message: a large mailbox stays
    -- within the timeout. Sent and Drafts pair `date sent` by Mail id and fall back to `date received` per message.
    on accountCandidates(acctID, q, readMode, boxKind)
        tell application id "com.apple.mail"
            try
                with timeout of 20 seconds
                    set box to my boxOf(acctID, boxKind)
                    set theIDs to my matchIDs(box, q, readMode) as list
                    set theDates to my matchDates(box, q, readMode, false) as list
                    if (count of theIDs) is not (count of theDates) then
                        set theIDs to my matchIDs(box, q, readMode) as list
                        set theDates to my matchDates(box, q, readMode, false) as list
                    end if
                    if my datedBySent(boxKind) then
                        set sentIDs to {}
                        set sentDates to {}
                        set bulkOK to false
                        try
                            set sentIDs to my matchIDs(box, q, readMode) as list
                            set sentDates to my matchDates(box, q, readMode, true) as list
                            if (count of sentIDs) is not (count of sentDates) then
                                set sentIDs to my matchIDs(box, q, readMode) as list
                                set sentDates to my matchDates(box, q, readMode, true) as list
                            end if
                            if (count of sentIDs) is (count of sentDates) then set bulkOK to true
                        on error number errNum
                            my rethrowAccess(errNum)
                        end try
                        if not bulkOK then
                            set sentIDs to {}
                            set sentDates to {}
                            if (count of theIDs) ≤ 200 then
                                repeat with i from 1 to count of theIDs
                                    set wanted to item i of theIDs
                                    set found to (messages of box whose id is wanted)
                                    if (count of found) is 1 then
                                        set d to missing value
                                        try
                                            set d to date sent of (item 1 of found)
                                        on error number errNum
                                            my rethrowAccess(errNum)
                                        end try
                                        set end of sentIDs to wanted
                                        set end of sentDates to d
                                    end if
                                end repeat
                            end if
                        end if
                        return {"ok", {theIDs, theDates, sentIDs, sentDates}}
                    end if
                end timeout
            on error number errNum
                return my problem(errNum)
            end try
            return {"ok", {theIDs, theDates}}
        end tell
    end accountCandidates

    on matchIDs(box, q, readMode)
        tell application id "com.apple.mail"
            if q is "" then
                if readMode is "unread" then return id of (messages of box whose read status is false)
                if readMode is "read" then return id of (messages of box whose read status is true)
                return id of (messages of box)
            end if
            if readMode is "unread" then return id of (messages of box whose (subject contains q or sender contains q) and read status is false)
            if readMode is "read" then return id of (messages of box whose (subject contains q or sender contains q) and read status is true)
            return id of (messages of box whose subject contains q or sender contains q)
        end tell
    end matchIDs

    -- Where the account's mailboxes lie, asked in bulk: four Apple Events in all, where one question per mailbox takes
    -- seconds. `mailboxes of` an account lists nested ones too. {paths, whether every nested one is listed}; a mailbox
    -- more than two levels deep has an empty path and is asked on its own. {} when Mail's lists do not fit together.
    on boxLayout(acct)
        tell application id "com.apple.mail"
            try
                set theNames to (name of mailboxes of acct) as list
                set theParents to (name of container of mailboxes of acct) as list
                set theGrandparents to (name of container of container of mailboxes of acct) as list
                set theKids to (mailboxes of mailboxes of acct) as list
            on error number errNum
                my rethrowAccess(errNum)
                return {}
            end try
        end tell
        set n to count of theNames
        if (count of theParents) is not n or (count of theGrandparents) is not n or (count of theKids) is not n then return {}
        set thePaths to {}
        set nestedCount to 0
        set kidCount to 0
        repeat with i from 1 to n
            set kidCount to kidCount + (count of (item i of theKids))
            if (item i of theParents) is missing value then
                set end of thePaths to {(item i of theNames) as text}
            else
                set nestedCount to nestedCount + 1
                if (item i of theGrandparents) is missing value then
                    set end of thePaths to {(item i of theParents) as text, (item i of theNames) as text}
                else
                    set end of thePaths to {}
                end if
            end if
        end repeat
        return {thePaths, kidCount ≤ nestedCount}
    end boxLayout

    -- Every folder of the account in one pass: count, then one search; dates and Message-IDs only where something matched,
    -- so a folder without a match costs two Apple Events. Each bounded by perEvent seconds. A folder of more than
    -- `largest` mails is not searched, and after a timeout or `bound` seconds no further folder is: Mail still works on
    -- the one that timed out. Returns {{{path, role, ids, dates, Message-IDs}, …}, {{path, reason, count}, …}, unnamed}.
    on searchFolders(acctID, q, readMode, largest, perEvent, bound)
        set started to coarseClock's mark()
        set hits to {}
        set skipped to {}
        set seen to {}
        set unnamed to 0
        set stopped to false
        tell application id "com.apple.mail"
            try
                with timeout of 30 seconds
                    set acct to my accountOf(acctID)
                    set queue to (mailboxes of acct) as list
                    set layout to my boxLayout(acct)
                    set roles to my rolePaths(acctID)
                end timeout
                set known to 0
                set withKids to true
                if (count of layout) is 2 and (count of (item 1 of layout)) is (count of queue) then
                    set known to count of queue
                    set withKids to not (item 2 of layout)
                end if
                set i to 1
                repeat while i ≤ (count of queue)
                    if i > 500 then
                        set unnamed to unnamed + ((count of queue) - 500)
                        exit repeat
                    end if
                    set box to item i of queue
                    set i to i + 1
                    if not stopped and coarseClock's secondsSince(started) ≥ bound then set stopped to true
                    set boxPath to {}
                    if i - 1 ≤ known then set boxPath to item (i - 1) of (item 1 of layout)
                    if (count of boxPath) is 0 and stopped then
                        set unnamed to unnamed + 1
                    else if (count of boxPath) is 0 then
                        try
                            set boxPath to my boxPathWithin(box, acctID, 5)
                        on error number errNum
                            if errNum is not -1712 then my rethrowAccess(errNum)
                            set unnamed to unnamed + 1
                        end try
                    end if
                    if (count of boxPath) > 0 and not my pathListed(seen, boxPath) then
                        set end of seen to boxPath
                        set n to -1
                        set reason to ""
                        if stopped then
                            set reason to "slow"
                        else
                            try
                                with timeout of perEvent seconds
                                    set n to count of messages of box
                                    if n > largest then
                                        set reason to "too_large"
                                    else if n > 0 then
                                        set theIDs to my matchIDs(box, q, readMode) as list
                                        if (count of theIDs) > 0 then
                                            set theDates to my matchDates(box, q, readMode, false) as list
                                            set theMessageIDs to my matchMessageIDs(box, q, readMode) as list
                                            if (count of theIDs) is (count of theDates) and (count of theIDs) is (count of theMessageIDs) then
                                                set end of hits to {boxPath, my roleOfPath(roles, boxPath), theIDs, theDates, theMessageIDs}
                                            else
                                                set reason to "failed"
                                            end if
                                        end if
                                    end if
                                end timeout
                            on error number errNum
                                if errNum is -1712 then
                                    set reason to "slow"
                                    set stopped to true
                                else
                                    my rethrowAccess(errNum)
                                    set reason to "failed"
                                end if
                            end try
                        end if
                        if reason is not "" then set end of skipped to {boxPath, reason, n}
                        if withKids and stopped then
                            set unnamed to unnamed + 1
                        else if withKids then
                            try
                                with timeout of 5 seconds
                                    set kids to (mailboxes of box) as list
                                end timeout
                                repeat with kid in kids
                                    set end of queue to contents of kid
                                end repeat
                            on error number errNum
                                if errNum is not -1712 then my rethrowAccess(errNum)
                                set unnamed to unnamed + 1
                            end try
                        end if
                    end if
                end repeat
            on error number errNum
                return my problem(errNum)
            end try
        end tell
        return {"ok", {hits, skipped, unnamed}}
    end searchFolders

    -- Properties of every mail in a folder, each in one Apple Event (`MailHeaderCache`). Never `whose` or a range here: in
    -- 64,000 mails each takes Mail up to a minute, the whole column a few seconds.
    on folderColumns(acctID, boxPath, columns)
        set out to {}
        tell application id "com.apple.mail"
            try
                with timeout of 60 seconds
                    set box to my boxOf(acctID, boxPath)
                    repeat with wanted in columns
                        set column to wanted as text
                        if column is "id" then
                            set found to id of messages of box
                        else if column is "sender" then
                            set found to sender of messages of box
                        else if column is "subject" then
                            set found to subject of messages of box
                        else if column is "date" then
                            set found to date received of messages of box
                        else
                            set found to read status of messages of box
                        end if
                        set end of out to found as list
                    end repeat
                end timeout
            on error number errNum
                return my problem(errNum)
            end try
        end tell
        return {"ok", out}
    end folderColumns

    -- The Message-ID of each of these mails, "" for one that is gone.
    on folderMessageIDs(acctID, boxPath, theIDs)
        set out to {}
        tell application id "com.apple.mail"
            try
                with timeout of 30 seconds
                    set box to my boxOf(acctID, boxPath)
                    repeat with wanted in theIDs
                        set theMessageID to ""
                        try
                            set theMessageID to message id of («class mssg» id (contents of wanted) of box)
                        on error number errNum
                            my rethrowAccess(errNum)
                        end try
                        set end of out to theMessageID
                    end repeat
                end timeout
            on error number errNum
                return my problem(errNum)
            end try
        end tell
        return {"ok", out}
    end folderMessageIDs

    -- The message with this Mail id. In a folder named by its path directly by id: `whose` takes seconds per mail in a
    -- large folder. Mail then ignores the folder, so callers compare where the message says it is (identityOf).
    on withID(box, boxKind, wanted)
        tell application id "com.apple.mail"
            if class of boxKind is not list then return (messages of box whose id is wanted)
            try
                set m to «class mssg» id wanted of box
                if (id of m) is wanted then return {m}
            on error number errNum
                my rethrowAccess(errNum)
            end try
            return {}
        end tell
    end withID

    on matchMessageIDs(box, q, readMode)
        tell application id "com.apple.mail"
            if readMode is "unread" then return message id of (messages of box whose (subject contains q or sender contains q) and read status is false)
            if readMode is "read" then return message id of (messages of box whose (subject contains q or sender contains q) and read status is true)
            return message id of (messages of box whose subject contains q or sender contains q)
        end tell
    end matchMessageIDs

    on matchDates(box, q, readMode, bySent)
        tell application id "com.apple.mail"
            if bySent then
                if q is "" then
                    if readMode is "unread" then return date sent of (messages of box whose read status is false)
                    if readMode is "read" then return date sent of (messages of box whose read status is true)
                    return date sent of (messages of box)
                end if
                if readMode is "unread" then return date sent of (messages of box whose (subject contains q or sender contains q) and read status is false)
                if readMode is "read" then return date sent of (messages of box whose (subject contains q or sender contains q) and read status is true)
                return date sent of (messages of box whose subject contains q or sender contains q)
            end if
            if q is "" then
                if readMode is "unread" then return date received of (messages of box whose read status is false)
                if readMode is "read" then return date received of (messages of box whose read status is true)
                return date received of (messages of box)
            end if
            if readMode is "unread" then return date received of (messages of box whose (subject contains q or sender contains q) and read status is false)
            if readMode is "read" then return date received of (messages of box whose (subject contains q or sender contains q) and read status is true)
            return date received of (messages of box whose subject contains q or sender contains q)
        end tell
    end matchDates

    -- The inbox since `secondsBack`, one Apple Event per property, and subject and date of Sent since then.
    -- Sent that cannot be read is reported, never taken as "nothing sent".
    on accountWaiting(acctID, secondsBack)
        tell application id "com.apple.mail"
            try
                with timeout of 30 seconds
                    set cutoff to (current date) - secondsBack
                    set box to my boxOf(acctID, "inbox")
                    repeat 2 times
                        set theIDs to (id of (messages of box whose date received > cutoff)) as list
                        set theSubjects to (subject of (messages of box whose date received > cutoff)) as list
                        set theSenders to (sender of (messages of box whose date received > cutoff)) as list
                        set theDates to (date received of (messages of box whose date received > cutoff)) as list
                        set theReplied to (was replied to of (messages of box whose date received > cutoff)) as list
                        set n to count of theIDs
                        if (count of theSubjects) is n and (count of theSenders) is n and (count of theDates) is n and (count of theReplied) is n then exit repeat
                    end repeat
                end timeout
                set sentSubjects to {}
                set sentDates to {}
                set sentRead to false
                try
                    with timeout of 20 seconds
                        set box to my boxOf(acctID, "sent")
                        repeat 2 times
                            set sentSubjects to (subject of (messages of box whose date sent > cutoff)) as list
                            set sentDates to (date sent of (messages of box whose date sent > cutoff)) as list
                            if (count of sentSubjects) is (count of sentDates) then
                                set sentRead to true
                                exit repeat
                            end if
                        end repeat
                    end timeout
                end try
                if not sentRead then
                    set sentSubjects to {}
                    set sentDates to {}
                end if
            on error number errNum
                return my problem(errNum)
            end try
            return {"ok", {{theIDs, theSubjects, theSenders, theDates, theReplied}, {sentSubjects, sentDates}, sentRead}}
        end tell
    end accountWaiting

    -- For checking new mail in the background: at most 5 seconds of waiting per call, summed over its Apple Events, and
    -- a Mail that was quit is never started again. `place` is the inbox's position in accountInboxes; the account is
    -- compared, because looking for it takes one Apple Event per account.
    on arrivedIDs(acctID, place, secondsBack)
        if application id "com.apple.mail" is not running then return {"closed"}
        set cutoff to (current date) - secondsBack
        tell application id "com.apple.mail"
            try
                with timeout of 1 second
                    set boxAccount to (id of account of mailbox place of inbox) as text
                end timeout
                if boxAccount is not acctID then return {"failed"}
                with timeout of 4 seconds
                    set theIDs to (id of (messages of mailbox place of inbox whose date received > cutoff)) as list
                end timeout
            on error number errNum
                return my problem(errNum)
            end try
        end tell
        return {"ok", theIDs}
    end arrivedIDs

    -- One of those mails: {Message-ID, size, replied, whether the source was read, source}, {} when it is no longer in
    -- that inbox. By id Mail finds a mail in any folder (withID), so where it lies is compared. No source above `largest` bytes.
    on arrivedMail(acctID, place, mailID, largest)
        if application id "com.apple.mail" is not running then return {"closed"}
        set theSource to ""
        tell application id "com.apple.mail"
            try
                with timeout of 0.5 seconds
                    set boxName to (name of mailbox place of inbox) as text
                    set mailBoxName to (name of mailbox of «class mssg» id mailID of mailbox place of inbox) as text
                    set mailAccount to (id of account of mailbox of «class mssg» id mailID of mailbox place of inbox) as text
                    if mailAccount is not acctID or mailBoxName is not boxName then return {"ok", {}}
                    set theMessageID to (message id of «class mssg» id mailID of mailbox place of inbox) as text
                    set theSize to message size of «class mssg» id mailID of mailbox place of inbox
                    set wasReplied to (was replied to of «class mssg» id mailID of mailbox place of inbox) as boolean
                end timeout
                set isRead to theSize ≤ largest
                if isRead then
                    with timeout of 2 seconds
                        set theSource to (source of «class mssg» id mailID of mailbox place of inbox) as text
                    end timeout
                end if
            on error number errNum
                if errNum is -1728 then return {"ok", {}}
                return my problem(errNum)
            end try
        end tell
        return {"ok", {theMessageID, theSize, wasReplied, isRead, theSource}}
    end arrivedMail

    -- headerOnly: subject, sender, date, mailbox, Message-ID, read status and where it is; no content and no other flags.
    on accountRows(acctID, wantedIDs, boxKind, headerOnly)
        set out to {}
        tell application id "com.apple.mail"
            try
                with timeout of 20 seconds
                    set box to my boxOf(acctID, boxKind)
                    repeat with i from 1 to count of wantedIDs
                        set wanted to item i of wantedIDs
                        set found to my withID(box, boxKind, wanted)
                        if (count of found) is not 1 then
                            set end of out to {}
                        else
                            set m to item 1 of found
                            set theSubject to ""
                            set theSender to ""
                            set theDate to missing value
                            set boxName to ""
                            set c to ""
                            set mid to ""
                            set isUnread to false
                            set wasReplied to false
                            set wasForwarded to false
                            set isFlagged to false
                            try
                                set theSubject to (subject of m) as text
                            on error number errNum
                                my rethrowAccess(errNum)
                            end try
                            try
                                set theSender to (sender of m) as text
                            on error number errNum
                                my rethrowAccess(errNum)
                            end try
                            set theDate to my dateOf(m, boxKind)
                            try
                                set boxName to (name of mailbox of m) as text
                            on error number errNum
                                my rethrowAccess(errNum)
                            end try
                            if not headerOnly then
                                try
                                    set c to (content of m) as text
                                    if (length of c) > 400 then set c to text 1 thru 400 of c
                                on error number errNum
                                    my rethrowAccess(errNum)
                                end try
                            end if
                            try
                                set mid to (message id of m) as text
                            on error number errNum
                                my rethrowAccess(errNum)
                            end try
                            try
                                set isUnread to not (read status of m)
                            on error number errNum
                                my rethrowAccess(errNum)
                            end try
                            if not headerOnly then
                                try
                                    set wasReplied to (was replied to of m) as boolean
                                on error number errNum
                                    my rethrowAccess(errNum)
                                end try
                                try
                                    set wasForwarded to (was forwarded of m) as boolean
                                on error number errNum
                                    my rethrowAccess(errNum)
                                end try
                                try
                                    set isFlagged to (flagged status of m) as boolean
                                on error number errNum
                                    my rethrowAccess(errNum)
                                end try
                            end if
                            set ident to my identityOrNone(m)
                            set end of out to {wanted, theSubject, theSender, theDate, boxName, c, mid, isUnread, item 1 of ident, item 2 of ident, wasReplied, wasForwarded, isFlagged}
                        end if
                    end repeat
                end timeout
            on error number errNum
                return my problem(errNum)
            end try
        end tell
        return {"ok", out}
    end accountRows

    on accountMessage(acctID, mailID, theID, expectedPath, boxKind)
        tell application id "com.apple.mail"
            try
                with timeout of 20 seconds
                    set box to my boxOf(acctID, boxKind)
                    set found to my withID(box, boxKind, mailID)
                    if (count of found) is not 1 then return {"ok", {}}
                    set m to item 1 of found
                    if theID is "" then return {"ok", {}}
                    set exactIdentity to false
                    try
                        set candidateID to (message id of m) as text
                        considering case, diacriticals, hyphens, punctuation and white space
                            if candidateID is theID or candidateID is ("<" & theID & ">") then set exactIdentity to true
                        end considering
                    on error number errNum
                        my rethrowAccess(errNum)
                    end try
                    if not exactIdentity then return {"ok", {}}
                    set ident to my identityOf(m)
                    considering case, diacriticals, hyphens, punctuation and white space
                        if (id of m) is not mailID then return {"ok", {}}
                        if item 1 of ident is not acctID or item 2 of ident is not expectedPath then return {"ok", {}}
                    end considering
                    set info to my messageInfo(m)
                    -- The same date the search showed, so the reference still matches.
                    set item 3 of info to my dateOf(m, boxKind)
                    return {"ok", {info, ident}}
                end timeout
            on error number errNum
                if errNum is -1728 then return {"ok", {}}
                return my problem(errNum)
            end try
        end tell
    end accountMessage

    -- Bulk candidate ids and dates in this account's Sent and Drafts, plus ids whose subject contains `core`.
    -- No message headers are read here, so a large Sent mailbox stays fast and changed-subject replies are not dropped.
    on accountThreadCandidates(acctID, core)
        set out to {}
        tell application id "com.apple.mail"
            try
                with timeout of 6 seconds
                    repeat with boxKind in {"sent", "drafts"}
                        set entry to {{{}, {}}, {}}
                        try
                            set box to my boxOf(acctID, boxKind as text)
                            set recvIDs to (id of (messages of box)) as list
                            set recvDates to (date received of (messages of box)) as list
                            if (count of recvIDs) is not (count of recvDates) then
                                set recvIDs to (id of (messages of box)) as list
                                set recvDates to (date received of (messages of box)) as list
                            end if
                            set sentIDs to {}
                            set sentDates to {}
                            try
                                set sentIDs to (id of (messages of box)) as list
                                set sentDates to (date sent of (messages of box)) as list
                                if (count of sentIDs) is not (count of sentDates) then
                                    set sentIDs to (id of (messages of box)) as list
                                    set sentDates to (date sent of (messages of box)) as list
                                end if
                                if (count of sentIDs) is not (count of sentDates) then
                                    set sentIDs to {}
                                    set sentDates to {}
                                end if
                            on error number errNum
                                my rethrowAccess(errNum)
                                set sentIDs to {}
                                set sentDates to {}
                            end try
                            set coreIDs to {}
                            if core is not "" then
                                try
                                    set coreIDs to (id of (messages of box whose subject contains core)) as list
                                on error number errNum
                                    my rethrowAccess(errNum)
                                end try
                            end if
                            set entry to {{recvIDs, recvDates, sentIDs, sentDates}, coreIDs}
                        on error number errNum
                            my rethrowAccess(errNum)
                            if errNum is not -1728 then error number errNum
                        end try
                        set end of out to entry
                    end repeat
                end timeout
            on error number errNum
                return my problem(errNum)
            end try
        end tell
        return {"ok", out}
    end accountThreadCandidates

    -- Reads headers, own Message-ID and completeness flags for the chosen Sent and Drafts ids (at most 40 per mailbox).
    on accountThreadHeaders(acctID, sentWanted, draftsWanted)
        set out to {}
        set pairs to {{"sent", sentWanted}, {"drafts", draftsWanted}}
        tell application id "com.apple.mail"
            try
                with timeout of 8 seconds
                    repeat with pair in pairs
                        set boxKind to item 1 of pair
                        set wantedIDs to item 2 of pair
                        set found to {}
                        if (count of wantedIDs) > 0 then
                            try
                                set box to my boxOf(acctID, boxKind)
                                repeat with i from 1 to count of wantedIDs
                                    set wanted to item i of wantedIDs
                                    set hits to (messages of box whose id is wanted)
                                    if (count of hits) is not 1 then
                                        set end of found to {}
                                    else
                                        set m to item 1 of hits
                                        set hdrs to ""
                                        set hdrsComplete to false
                                        try
                                            set rawHdrs to (all headers of m) as text
                                            if (length of rawHdrs) > 65536 then
                                                set hdrs to text 1 thru 65536 of rawHdrs
                                            else
                                                set hdrs to rawHdrs
                                                set hdrsComplete to true
                                            end if
                                        on error number errNum
                                            my rethrowAccess(errNum)
                                        end try
                                        set ownID to ""
                                        set ownComplete to false
                                        try
                                            set rawOwn to message id of m
                                            if rawOwn is missing value then
                                                set ownComplete to true
                                            else
                                                set ownID to rawOwn as text
                                                set ownComplete to true
                                            end if
                                        on error number errNum
                                            my rethrowAccess(errNum)
                                        end try
                                        set end of found to {hdrs, ownID, hdrsComplete, ownComplete}
                                    end if
                                end repeat
                            on error number errNum
                                my rethrowAccess(errNum)
                                if errNum is -1728 then
                                    set found to {}
                                    repeat (count of wantedIDs) times
                                        set end of found to {}
                                    end repeat
                                else
                                    error number errNum
                                end if
                            end try
                        end if
                        set end of out to found
                    end repeat
                end timeout
            on error number errNum
                return my problem(errNum)
            end try
        end tell
        return {"ok", out}
    end accountThreadHeaders

    on problem(errNum)
        if errNum is -1712 then return {"timeout"}
        if errNum is -1743 or errNum is -1744 then return {"denied"}
        return {"failed"}
    end problem
    """
}
