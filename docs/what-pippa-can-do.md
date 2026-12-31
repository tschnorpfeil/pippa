# What Pippa can do

Drop files on Pippa, bring her up with ⌥ Space, or just ask her something. She hands back the result: a file, an
answer with the passage it comes from, a draft, an event, a reminder or a sorted inbox. What she can undo, she
does without asking, and one **Undo** under her answer takes it all back. The [README](../README.md) has the short
version.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/window-dark.png">
    <img src="images/window-light.png" width="720" alt="Pippa's window with made-up emails. Asked which emails still need an answer, she lists three with the days they have waited. Below, a draft and a calendar entry she made, with 2 changes saved and an Undo button.">
  </picture>
</p>

One job needs no AI at all: drop photos, scans or PDFs and press **Make one PDF**. Everything else uses her AI: the local AI
she downloads once for your Mac, or an online AI you switch on in Settings under **AI**. The
question field names the AI that answers next; click it to choose another. Each conversation is kept in
the window's sidebar, so you can search for it and pick it up later.

While using the local AI, choose **Ask [provider]…** to get one online answer. Pippa shows who will receive the question
and which text you can include. You can shorten an excerpt before sending it. Your next question uses the Mac again.
Settings → **AI → Choose per app** has a separate rule for Mail, Documents, Calendar, Reminders and Photos.
An explicitly enabled **Allow Mac access** grant lets the selected online AI use Pippa’s Mac tools directly, except the WhatsApp search; tool
results and direct file attachments then go to that provider without an excerpt review. The grant is off by default
and belongs to that provider, model and account. See [privacy and permissions](privacy-and-permissions.md).

## Where you meet her

- **The window.** A new conversation offers a few suggestions. If you say yes, it also shows your day: next events with
  the join link, due reminders and new documents. Past conversations are in the sidebar, where you can search, export and
  delete them; a deleted one can be brought back for ten minutes.
- **Pippa Island** sits at the notch, or under Pippa's menu bar symbol on a Mac without one. Press ⌥ Space for a quick
  question, drop a file on it, or click **Open Pippa** for the window. It shows what she is working on, your next event
  ten minutes ahead, and a finished file you can drag out. It goes on with your last conversation while its answer is
  showing or its last message is under ten minutes old; the pencil (⌘N) starts a new one. You can switch it off in
  **Settings → General**.
- **Selected text in another app.** Select it, press ⌥ Space and choose **Rewrite**, **Shorten**, **Explain**,
  **Translate** or **Reply**. **Replace** puts the new text back in place of the selection, only when you press it.
- **The keyboard.** ⌘K finds conversations, actions, settings and recent files. In the message field, `@` adds a
  person, appointment, reminder, mail, Safari tab or file, and `/` shows what Pippa can do.
- **Your voice.** Click the microphone and talk. Your Mac turns it into text itself; nothing is sent until you press
  **Send**.
- **Tasks in the background.** Say "do this in the background" and keep using the chat. **For You → Tasks** shows what is
  running, what needs your answer and what is done, with each step. A task goes on after a restart. The Mac has to be
  awake and Pippa open.
  A task you start once can also use websites: you sign in, she does the rest there and asks before each step.
- **Things that start by themselves.** Say when: "every Friday at four", "20 minutes before each appointment", "when the
  school writes", "when a new PDF lands in Downloads", "until the end of February". Pippa looks at the source now and then
  without an AI and starts only when something is new. It can be anything she can read, a folder or a public web page.
  A task can also wait in the middle: "Ask Paul about Saturday, and when he says yes, put it in the calendar."
- **For You → Tasks** lists all of it. Switch one off, change it, or turn on one of the ready-made ones, such as a morning
  overview or letters with a deadline. **Today** holds what Pippa prepared. When something waits, the closed Pippa Island
  says "Something for you" until you have opened it. If you ask the same thing on three days, she offers to do it by
  herself.

## Everyday jobs

**Mail and Calendar** mean Apple's apps. Add a Google, Outlook or Exchange account there and Pippa can use it. She does not
operate other mail or messaging apps, also not with **Let Pippa use other apps**, because a message could go out there
without her card.

Ask **“Find the emails from the daycare”** and Pippa searches the sender and subject in every folder of every account:
Inbox, Archive, Sent, your own folders, Trash and Junk. Each email names its folder. A folder with more
than 20,000 emails, such as a large archive or All Mail in a Gmail account, takes up to a minute the first time and less
after that, until you quit Pippa. Of such a folder she looks at the newest 500 matches and says so when there are more.

Ask **“When was I last at the dentist?”** and Pippa searches titles, places, notes and people in every calendar, a year back
and two years ahead. For an earlier time, name it. New events can come with an alert: “Remind me an hour before.”

Turn on **WhatsApp** in Settings → Permissions, and **“Find my mum's waffle recipe”** also looks through your WhatsApp chats.
Pippa searches by words, person and date, says who wrote it and when, and can read what was said around a message. She reads
only and never sends anything there. It needs WhatsApp for Mac and the AI on your Mac: an online AI cannot search your chats.
What WhatsApp has not loaded onto this Mac, she cannot find.

Ask **“Go through my inboxes”** for priorities and proposed next steps. Pippa keeps accounts separate and names any
account she could not read. She can keep to unread or read messages, check Sent and Drafts, and see whether Mail marks a
message as replied to, forwarded or flagged, so she does not propose answering what you already answered. One answer
shows at most 100 previews with the local AI, or 300 with an online AI that has Mac access, in bounded pages, taking the
newest messages from each account so a busy inbox does not hide a smaller one. A preview is only the header and start of
a message; Pippa uses its exact reference to read the whole message before assessing it in detail, and can save a
threaded reply draft straight from a received or sent message reference (unsent drafts stay open for editing in Mail).
This overview does not move, flag, mark as read, delete or send messages. Account-specific rows do not open an ambiguous
`message://` link: find the message in the account named on its card. This requires the local AI or an online AI with
explicit Mac access.

| What you need | How Pippa helps |
|---|---|
| **A letter you can act on** | Ask what it says, what you need to do and by when. She quotes the passage her answer comes from, and flags full dates (with a year, including nearby ones) in her answer that do not appear in what she read; dates without a year and deadlines measured from receipt still need checking against the original. A PDF or a phone photo works. |
| **A PDF ready to send** | Drop photos or scans and press **Make one PDF**, or ask for one PDF in your own words. Pippa keeps your order, checks every page and reports the real file size. Give a size limit, such as 10 MB, and she aims for it. Your originals stay unchanged. |
| **An appointment or a reminder** | Ask Pippa to add it to Calendar or Reminders, or to add the deadline from a letter. She can span appointments across up to 31 days, such as a trip from Friday to Sunday, and with the local AI or an online AI that has Mac access she can put an appointment in the calendar you name (otherwise she uses your default calendar). If a named calendar does not exist, is read-only or its name is ambiguous, she adds nothing and says so. A card under her answer shows what was actually added. |
| **What's coming up** | Ask about today, this week or a range of dates. She reads your calendar, including who organized a meeting, who accepted, your own answer, meeting links and notes, and your open reminders with their notes and priority. |
| **A file you can't find** | Ask "Where is the invoice for my helmet?" Pippa searches your Mac's Spotlight index by content, file name and folder, optionally by year or kind, and lists the newest first. The files appear on a card: look inside with Space, drag one out, show it in Finder or ask about it. |
| **A tidier folder** | Ask her to rename a file, move it, or sort a folder's files into subfolders or into another folder. She also renames many at once, such as "put the date first in the names of these 120 photos": if one name does not work, she changes none and says why. Moves never overwrite another file, and never put one into a document, an app or a photo library or take one out of it, and one **Undo** takes them all back, with the folders she made for them. A file she removes goes to the Trash, never deleted for good. |
| **A change to a text file** | Ask her to change something in it. The answer shows what was removed and added, with Undo. |
| **A small program** | Ask for a little game, a timer or a calculator as a web page in your Downloads folder. She writes it, opens it where you don't see it and without the internet, and corrects errors that show up. She doesn't play it through, so try it yourself. She can also use small scripts of her own to get something done; this works on every Mac, with nothing to install. |
| **A new document** | Ask for a PDF, Word or RTF document, a table as CSV or Excel, or a web page, calendar file, contact card or plain text. She saves a new file and never overwrites one. |
| **A tidier inbox** | Ask "Sort my inbox into my folders." Pippa looks at the folders you already have in each account, with how many mails they hold and a few examples, works out first what would go where without moving anything, then moves the mails from the inbox into those folders in small batches. She never creates a folder and never moves into Trash, Junk, Sent or Drafts. She checks each moved mail in its new folder. If one does not show up, she stops and names it. Large sorting jobs are for an online AI with Mac access: in a test inbox of 240 made-up mails, it sorted all 190 that belonged in a folder correctly. The AI on this Mac did not finish that test and moved nothing wrongly. |
| **A reply ready to review** | Pippa finds and reads your newest matching mails in Apple Mail, including document attachments, keeps the account and original message identity for a reply, and saves an unsent draft in the same thread, from a mail she read or an inbox/sent search result. Mail stays in the background, so you can keep working. Review it in Mail and send it yourself, or ask Pippa to send it: a card shows recipient, subject and text, and the mail goes out only when you press **Send**. |
| **A clearer piece of writing** | Shorten a text, make it clearer and friendlier, fix spelling, summarize it or turn notes into a checklist. |

A few more things she can do when you ask:

- **Documents.** Questions about PDFs (also locked ones: she asks for the password in a secure field the AI never sees), Word files, spreadsheets and photos of documents, with text recognition for
  scans.
- **Under an answer.** Up to three next steps, such as a reminder for a deadline. Select some text to ask about it or add
  it to Reminders. She can read an answer aloud, and you can copy it with or without formatting.
- **Charts and drawings.** Ask for a chart, a flow or an overview and it appears in the answer. Enlarge it in the panel,
  zoom into a drawing, and switch between versions when she makes it again. A chart also shows its numbers as a table.
  Drawings and pages are shown without scripts and without internet access. The island shows charts; drawings open in
  her window.
- **Tables to work with.** Click a heading to sort by it and to see the column's sum, average and how many rows are in it.
  She adds up what stands there in one currency or one unit; what the sum means is yours to say. Percentages, dates and times
  are never added. Rows that are already the sum of others stay out, and she says how many. Where a cell is not plainly a
  number, or a row may be a total, there is no sum and she says why. Copy a table into Numbers or Excel, or save it as an
  Excel or CSV file.
- **Checklists.** Tick items off right in the answer; the ticks stay. **Add to Reminders** hands over what is still open,
  with Undo.
- **Drafts to correct.** A draft she only writes into her answer stands on a card with recipient and subject. Correct it
  there, copy the text, or open it as a new email and send it yourself. Her first version stays one click away, and with
  your next question she learns what you changed. An online AI without Mac access gets only the words you type, so it does
  not learn of it by itself; a conversation you hand over holds your version.
- **Answers to pass on.** Save a whole answer, or one chart, table or draft, as PDF, Word or a picture, print it, or use
  the Mac's Share menu.
- **Photos.** Find matching photos in your Photos library.
- **The web.** Look something up online, after showing you the exact search text and getting your OK.
- **Websites.** When a page needs clicking through, she opens it in a browser panel in her window. She asks before each
  new site and each click or entry, asks once for a whole form with every value on the card, and leaves sign-ins,
  passwords and codes to you. One yes can cover plain clicks on a site for the answer. You see what she does, and can
  take over or stop at any time. You can use the panel yourself, too: search in a page, change its size, show only its
  text, save a file, or ask Pippa about it. Your sign-ins there stay on your Mac.
- **Filling in private details.** Keep your IBAN, address or customer number in **Settings → Vault** and say “Fill in my
  IBAN on this page”. A card shows which entry goes where. After your yes and Touch ID, or your password, Pippa types it;
  sending the form is a question of its own. The AI needs only the entry's name. Complete long numbers from the Vault
  stay hidden from it on websites; it can read other details a site shows, such as your address. Letters, mails and files
  you give Pippa are read as they are. More in [Privacy and permissions](privacy-and-permissions.md#the-vault).
- **The app in front.** Ask about what's open and she reads it; for apps that can't hand over their content, she reads
  the text its window hands to macOS Accessibility, read only, after you allow it.
- **Working in other apps.** Off by default, under Settings → Permissions. "Put these three numbers into the open Numbers
  table": she fills in fields, clicks buttons and chooses menu items, one visible step at a time. She asks before she
  starts. If you allow the app for the answer, filling in fields and selecting rows need no further question. Buttons,
  dialogs, pop-up menus and other commands still do. She never touches passwords, and Stop or Esc in that app ends it. Apps for
  mail and messages she leaves to you: she writes a draft, or a text to copy.
- **Remembering.** Tell her a fact about yourself, such as your doctor's name, and she keeps it for later
  conversations. Ask her to forget it, and it's gone. She never keeps account, card or ID numbers
  or passwords among these facts; for a number she offers the Vault.

## Good to know

- **Local AI can miss details.** Answer quality and speed depend on your Mac and the task. Check important names,
  amounts and dates against the original.
- **Spotlight finds what it has indexed.** When it finds nothing, Pippa looks at the file names in Documents,
  Desktop and Downloads herself, though not in a task that runs in the background. What a file elsewhere says, or a cloud file that isn't downloaded, can still be missing.
- **macOS asks first.** The first time Pippa needs your Documents folder, Calendar, Reminders, Photos or Mail, macOS
  asks you. In Pippa's Settings, the Permissions page shows what is allowed and opens the right place in System
  Settings if you want to change it. More in [Privacy and permissions](privacy-and-permissions.md).
- **Pippa acts, then tells you.** What she can undo, such as adding a reminder, saving a draft, moving files or sorting
  mails, she does without asking. The line under her answer says what she did and what she checked in Mail, Calendar,
  Reminders or your files. **Undo** takes back the whole answer and leaves alone what you changed since. If she was
  interrupted, the line says so, and she does not repeat that step. A click on the line lists each change, the unclear
  ones first, and leads to it.
- **Pippa asks in the conversation.** Before sending a mail, before her first web search in a conversation, before new
  websites and most steps on them, before each command that goes online, and before a command that changes your files, a
  card in the conversation asks you. The
  same question shows in Pippa Island, so you can answer it without switching windows.
- **Busy online AI.** When an online AI says it has too many requests, Pippa waits 15, 30, 60 and 60 seconds, shows
  the countdown and continues. If it is still busy, press **Continue** after a minute. When your allowance with that
  provider is used up, she says so instead of waiting.
- **Setting up on a new Mac.** Before the AI download, Pippa checks that there is enough free disk space and tells you
  how much more is needed. If Hugging Face is blocked or fails, she continues from a verified copy on GitHub. If her AI
  runs short of memory, she tells you briefly and what helps, and if files in her own AI installation are missing she
  repairs them. She never brings up Apple's window asking you to install developer tools.
- **Something didn't work?** [Open an issue](https://github.com/tschnorpfeil/pippa/issues) with the version, what you
  asked, what happened and what you expected. Use made-up examples and remove personal details from screenshots.

## Demo

On [heypippa.app](https://heypippa.app/en/) you can let Pippa tidy up the page, undo it, and answer a made-up email. The
demo is scripted; there is no AI behind it.
