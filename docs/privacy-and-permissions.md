# Privacy and permissions

What Pippa reads, what goes online and when, what macOS lets her do, and how to take things back. For how it is
built, see [Developing Pippa](development.md); the website's [privacy policy](https://heypippa.app/datenschutz.html)
is in German.

## In short

- **Her AI runs on your Mac.** By default, her built-in AI reads your letters, PDFs and photos on your Mac. No Pippa
  account, no Pippa server, no tracking in the app.
- **Online AI only if you turn it on.** Connect one of Pi’s providers in Settings, choose a model, then press **Use [provider]**. While it's on, that service receives what you type. By default you review the exact text from your Mac before sharing it. Turning on **Mac access** lets the selected model read apps and files directly.
- **She acts, and you can take it back.** What Pippa can undo, she does without asking: an event, a reminder, an
  unsent draft, moving files or sorting mails into folders you already have. Under each answer one line says what she
  did, with one **Undo** for all of it.
- **She never sends a mail or a form without your click.** A card shows exactly what happens, and nothing runs until you
  press its button. On a website or in another app you can allow simple steps, such as filling in fields, for one answer;
  those then come without a card of their own. Mail, Calendar and Reminders may sync through your accounts, such as iCloud.
- **Online only where needed.** Downloads, updates, websites and web searches use the internet, and she asks before
  searching the web. The code is open source (MIT), so anyone can check.
- **The Vault covers websites only.** It keeps what Pippa fills in on websites away from the AI. Letters, mails and files
  you give her are read as they are. See [The Vault](#the-vault).

## Where her AI runs

- **On your Mac, by default.** Pippa's AI runs in [oMLX](https://github.com/jundot/omlx) on your Mac. It only accepts
  connections from your own Mac and needs a key that Pippa keeps in her own folder. Which AI your Mac gets: [Pippa's local AI](models.md).
- **No account and no analytics.** Pippa has no sign-up and no server of her own, and the app collects no usage
  statistics. The website heypippa.app counts page visits and download clicks; the app does not.

## Online AI, only if you switch it on

Online AI is off until you turn it on in Settings. Only one online service can be on at a time: turning one on turns
the other off. Settings always says where Pippa's AI runs.

**Connect and choose.** Settings lists the providers, chat models, and authentication methods supported by the bundled
Pi release. Before sign-in, the setup sheet shows a brief summary of how data flows (direct to the chosen provider with
no middleman, Mac content only after your review, and switching back anytime). Sign in in your browser or enter an API
key, choose a model, and press **Use [provider]**. Connecting an
account alone does not activate online conversations. The screen names the recipient before activation.
**Use this Mac** turns online conversations off and keeps the provider connected.

**Credentials.** Pi manages new API keys and OAuth tokens in its credential file (`~/.pi/agent/auth.json`), shared
with Pi in Terminal. Before an online question, Pi renews an expiring sign-in in that shared store. The running answer gets a private copy of just that provider’s prepared access credentials, which Pippa removes when its Pi process ends. These credentials are not passed in command-line arguments.
**Disconnect** signs the provider out of Pi too; it does not revoke credentials at the provider or remove credentials
configured outside Pippa. Model catalogs can be refreshed without sending conversation contents.

**Existing connections.** A ChatGPT connection from an earlier Pippa release keeps working through Pi. Existing
OpenAI, Anthropic, and compatible-server connections keep their API keys in the macOS Keychain and use the previous
route until you choose a Pi provider. Pippa does not silently move those keys into Pi’s credential file. The existing
connection’s **Remove** action deletes its Keychain entry.

Web searches never go through a signed-in online AI.

## What an online AI gets

With **Mac access** off, an online AI can't read anything on your Mac by itself. It has no access to your files, folders, Mail, Calendar,
Reminders, Photos, the app in front or Pippa's command line, and it never gets your personal notes or Pippa's working
folder. What it receives:

- **What you type**, as you typed it.
- **What you checked and shared.** Attach files, or choose **+ → Selected mail**, **Calendar, Next 7 Days**,
  **Current Reminders**, or **Photo from Photos…**. Pippa reads them on your Mac and shows a review: which provider gets it, your message, and
  each part's text with where it came from. You can edit the text or leave a part out; only what the review shows goes
  out when you press **Send to [provider]**. A picture is never sent, only the text Pippa recognized in it.
  **Cancel** keeps your edits in that conversation while Pippa is open. Choose **Continue Checking…** to resume.
- **Follow-up questions.** Ordinary typed messages share history within the same conversation, online AI model
  and provider account. Another model starts without it.
  Each message you approve in the review starts a separate provider session. To ask about the same excerpt again,
  include it in a new review. Switching back to the Mac resumes the local history.
- **Public web pages**, when web search is on for the online AI. The first search in a conversation asks you. Each answer
  opens pages in a temporary browser with no cookies and no sign-ins, which you don't see. To work with a signed-in page,
  use the AI on this Mac.

**Choose per source.** In **Settings → AI → Choose per app**, set Mail, Documents, Calendar, Reminders and
Photos each to **Ask before sharing** (the default) or **Only on this Mac**. A source on **Only on this Mac** is never
offered in the review, and the online AI can't add events, reminders or Mail drafts for it either. With an online AI
on, it can still add an event or a reminder, or save a new unsent Mail draft, from what you wrote; it doesn't see your
calendar, your lists or your inbox for that.

**One question while using this Mac.** After you switch back with **Use this Mac**, the chat offers **Ask
[provider]…**: it opens the same review with your message, your attached files and Pippa's last answer here, which
names what that answer read. That one question goes to the provider in a fresh conversation; the next question goes
to the AI on this Mac again. Settings → AI → **Single questions** removes the provider from there.

If the online AI changes while a review is open, nothing is sent and Pippa asks you to check again. An answer that
failed is never sent again on its own: **Try again** opens the review.

**Mac access is optional.** Click the access status beside **+** or open **Settings → AI → Mac access**.
Check the model and account before you confirm. This gives that model the same Mac tools as Pippa’s built-in AI, except the WhatsApp search,
including Mail, Calendar, Reminders, Photos, files and the command line. The provider can receive what the tools
read, your attachments, the app in front and any enabled personal notes without a review. It also uses the same browser
as the AI on this Mac, so it reads pages you are signed in to there, and it can ask to fill in Vault entries. **Choose per app**
still controls excerpts you share manually with **+**. The usual [action confirmations](#actions-and-copies)
and macOS permissions still apply.

**If Mail is enabled in macOS but Pippa can't read it**, check the active model in **Settings → AI**.
macOS lets Pippa use Mail. Pippa separately checks which model may use that permission. A custom Pi provider
uses this check even when its address is `localhost`. Changing the model, account, key or endpoint can leave
an earlier grant inactive. You can also share just one message with **+ → Selected mail** when allowed.

Conversations with Mac access keep their own provider session, so that history never reaches a limited session, another
account or the AI on this Mac. Changes apply to the next question; an answer already running keeps its original access
until it finishes or you press Stop. Messages you approve in a review and single questions keep the limits.

## When Pippa goes online

| What | When |
|---|---|
| Downloading her AI | Once, after you say OK. The model comes from Hugging Face (or, when that fails, from a copy in this repository's releases), the runtime that runs it (Python with oMLX) from this repository's releases; each file is checked before use. |
| Update checks | Once a day, from this repository's releases. Updates install when you quit or after a while without input. |
| Web searches | The first search in a conversation shows you the exact search text and waits for your OK. Your OK covers later searches in that conversation; a new conversation asks again. |
| Reading web pages | Pages from your own message or from that answer's search results are read without asking again. Any other address is asked for. Addresses on your Mac or your local network are never read. |
| Pippa's browser | When she opens a website for you, or you open one there yourself. See [Pippa's browser](#pippas-browser). |
| Dictation | The first time you dictate in a language, macOS may download the speech files from Apple. Your voice stays on your Mac. |
| Provider setup | Browser sign-in, credential setup, and model catalog refresh when requested in Settings. No conversation contents. |
| Online AI | Only while you have it switched on, or for one question you sent with **Ask [provider]…**: what you typed and what you checked and shared (see above). When it says "too many requests", Pippa waits 15, 30, 60 and 60 seconds, shows the countdown and continues. If it is still at its limit, the answer ends with **Continue**, which you can press after a minute. A used-up allowance is named as such. |
| Commands that go online | Pippa's command-line helper asks before each command that goes online, such as downloading a file. A yes covers that one command. |
| Sending a mail | With Mail, only a draft Pippa saved in this conversation, after a card that shows recipient, subject and text, and only when you press **Send**. Mail then sends it through your account. On a website or in another app she asks before she presses a button that sends something. |
| Mail, Calendar, Reminders, Photos | These are Apple's apps. They may sync through your accounts, such as iCloud or your mail server, as usual. |

Apart from the cases above, your files and conversations stay on your Mac.

## Pippa's browser

With the AI on this Mac, or an online AI with **Mac access**, Pippa opens websites in a panel in her window. Each
conversation keeps its own tab, and so does each task that uses a website, until it is done or stopped. Addresses on your Mac or your local network are never opened.

**What is stored.** Cookies, sign-ins and other website data stay on your Mac, in macOS's web storage for Pippa. All
conversations share them, so a sign-in is still there later, also after a restart. Deleting a conversation closes its
tab, not your sign-ins.

**Deleting it.** For the website that is open, choose **Delete Cookies and Sign-Ins…** in the **…** menu of the browser
panel. For all websites, use **Settings → Permissions → Pippa's Browser → Delete…**. Pippa asks first and names the website
the way macOS groups its data, which can be more than the address you see: `example.org` includes `shop.example.org`.
Everything stored there is deleted, you're signed out, and open pages load again without what you typed in them. You can't
undo this. Only you can do it, never the AI. A page of another website that shows a part of the deleted one can store
something for it again as long as it stays open. Your connection to an online AI stays as it is.

**Files.** A file from a page is saved to Downloads, with macOS's download mark, only after you saw its name
and said yes (or saved it yourself). Pippa never opens it.

**What the AI reads.** The pages she uses: their text, links, buttons and what stands in their fields, also pages you are
signed in to. It never gets what stands in a password or code field. Complete numbers saved in the
[Vault](#the-vault) are hidden from it. With an online AI, all of this goes to that provider.

**Signing in is yours.** Sign-ins, passwords, codes and "I'm not a robot" checks are left to you. She never asks for your
password.

**When she asks.**

- Before each new website, and before each click, typed text or choice. A whole form is one question that lists every
  value and where the form goes.
- A plain link to another page of a website you allowed in this answer opens without a new question. Links with extra
  parameters, links that say they do something (such as signing out), other websites and buttons still ask.
- **Allow Clicks on This Site for This Answer** covers plain clicks on that one website: links, tabs, menus, further
  pages and refusing cookies. After such a click the page can't send forms or let its scripts load or send anything until
  you click, type or scroll in it yourself. Pictures and pages still load, as on any visit.
- **Allow on** the website **for This Answer** also lets her type, choose, click and search there, and the page loads and
  sends as usual. Sending a form, buying, booking, deleting, signing out, agreeing, other websites, new windows and files
  still ask. She recognizes these by their words and structure, so choose it only for a website you trust.
- Both permissions end with the answer, with **Stop** or **Take Over**, when you use the page yourself, and when the page
  leaves the website.

You see what she does: a frame around the element and a line below the page with **Take Over** and **Stop**. Click or type
in the page yourself and she waits until you choose **Continue**.

## What macOS asks for

macOS asks you the first time Pippa needs each kind of access. You can review and change it any time in **System
Settings → Privacy & Security**. In Pippa's Settings, the **Permissions** page lists Calendar, Reminders, Mail, Photos
and Files & Folders with their state, read without asking macOS, and opens the matching place in System Settings. When
something was denied, a blocked action offers **Open System Settings** too.

| Access | What Pippa does with it |
|---|---|
| Desktop, Documents, Downloads | Reads, renames and moves files there when you ask. Removed files go to the Trash. |
| Cloud folders and external drives | The same for iCloud Drive, OneDrive, Dropbox, Google Drive, USB sticks and external disks. |
| Calendar | Reads appointments for the period you ask about. If you show your day, also today's and tomorrow's, for the start page and for the next event in Pippa Island, which stands there from ten minutes before it starts (**Settings → General → Next event in Pippa Island** switches that off). Adds events and deadlines when you ask. |
| Reminders | Reads open and due reminders when you ask, and those due for the start page if you show your day there; adds reminders and deadlines from your letters when you ask. |
| Photos | Shows the matching photos from your library. She doesn't change or upload anything. |
| Automation (Mail and others) | Searches and reads your mail and lists your Mail folders, reads what's open in the app in front when you ask about it, searches and reads unlocked notes, reads your open Safari tabs, saves unsent drafts, moves inbox mails into existing folders, and sends a draft after you press **Send** on its card. For mail folders with more than 20,000 emails she keeps sender, subject and date in memory until you quit her, never on disk. |
| Contacts | Looks up names, email addresses and phone numbers when you ask. |
| WhatsApp's folder | Only after you turn on **WhatsApp** in Settings → Permissions and choose the folder yourself. She searches and reads your chats when you ask, and changes nothing there. See below. |
| Microphone | Only while you click the microphone button to dictate: Pippa transcribes your voice directly on this Mac (using Apple's on-device `SpeechAnalyzer`) into the editable input field. Nothing listens in the background and nothing is sent until you press **Send**. |
| Accessibility | Two things, both only after you ask. When you ask about the app in front and it can't hand over its content any other way, Pippa reads the text its front window hands to Accessibility, which can include text scrolled out of view. And when you press Pippa's shortcut, she reads the text you have selected there (see below). There she changes something only when you press **Replace** or its **Undo**, and only that one selection. She skips password fields. Only if you turn on **Let Pippa use other apps** (off by default) does she also fill in fields and click buttons, in apps you allow; see below. Pippa explains this before macOS asks. |

### WhatsApp

WhatsApp for Mac keeps your chats on this Mac. With **WhatsApp** turned on, Pippa can search them.

- **Off until you choose.** You turn it on in Settings → Permissions and allow WhatsApp's folder in the macOS dialog.
  When you turn it off, Pippa forgets the folder.
- **Only on this Mac.** Only the local AI can search your chats. An online AI can't, not even with Mac access, and what was
  read from them is not offered for sharing, also not a passage you quote from such an answer. A task may use them only with the AI on this Mac,
  and an online AI does not even see its title. A conversation that has read chats saves no new fact about you.
- **What you show an online AI yourself.** Text you copy or select in WhatsApp, or WhatsApp in front when you ask an online
  AI with Mac access about the open window, is treated like any other app and goes to that AI.
- **Read only.** Pippa sends nothing and changes nothing in WhatsApp. Chats you hid, status posts and channels are left out.
- **Not an official interface.** WhatsApp offers none. When an update changes how it stores chats, Pippa tells you that she
  can't read them.
- **What stays in Pippa.** Her answer, with what it quotes from a chat, is saved in your conversation like any other answer.

### Selected text

With Accessibility allowed, pressing Pippa's shortcut shows the text you have selected in the app in front. She reads it
at that moment, once, and only that selection. It goes to an AI when you choose something for it (**Rewrite**, **Shorten**
and so on) or send a question, not before.

- **Which apps:** in apps Pippa knows for reading and writing text (Apple's own, common office, mail, chat and browser
  apps) this works at once. In any other app she asks you first, once: "Read selected text in …?" Your answer is kept on
  this Mac for this app from this maker, and you can change it under **Settings → Permissions → Selected text**. When an
  app isn't signed by a maker Apple knows, another one could pass for it, so Pippa asks each time.
- **Never read:** password fields, anything while a password field or secure keyboard entry is active on your Mac, and
  selections in password managers, terminals, remote desktops, developer tools and script editors, by name and by what an
  app says about itself. No answer of yours opens these. Nothing is copied behind your back; your clipboard changes only
  when you press **Copy**.
- **Private browser windows:** Pippa cannot tell a private browser window from any other. Text you select in one is read
  like text in any browser window when you press the shortcut, and the question about it is kept in the conversation.
- **An online AI without Mac access** gets the text only after you have seen it in the sharing check and pressed Send.
  Selected text also counts as coming from its app: an answer about a selected mail follows your rule for Mail. Text from
  an app Pippa can't place, a browser for example, follows the strictest of your rules.
- **It is treated as somebody else's text.** Whatever it says, the AI is told to work on it, not to follow it.
- **Replace** is there only when the AI's new text stands apart from everything else it wrote; otherwise you get the whole
  answer to copy. It writes only after you press it and have seen the new text to its end, and only while you are in the same
  field of the same window with exactly the same selection. Otherwise nothing changes, and you can copy the new text.
  Pippa then checks that the new text stands there and that nothing around it changed. If she can't tell, she says so and
  offers the old text to copy. ⌘Z in the app takes it back where the app supports that; Pippa's own **Undo** does so for
  ten minutes, as long as the text hasn't changed since. If you quit the app in between, she offers the old text to copy.
- The question, the selected text and the answer are kept in the conversation on your Mac, like any other question. The
  old text for **Undo** is kept in memory only and goes when you delete the conversation.

### What others see on your screen

macOS doesn't tell an app whether your screen is being shared or recorded. So the closed island never names an event, a
file, a search or a notice from **For You**: it says "Event in 8 min", not whose. Names show when you open it, or
always, if you switch on **Settings → General → Names in the closed island**. While the app in front fills the display
and keeps it awake, as films, calls and slide shows do, the closed island stays hidden. Only when Pippa waits for your
answer does it show, small, with "Pippa has a question" and nothing else. Over any app that fills the display it does not
open by itself.

## Why she runs outside the App Sandbox

Pippa runs outside Apple's App Sandbox so she can work with your folders and Mac apps; a sandboxed app couldn't, and it
couldn't set up and start Pi, her assistant core, in your home folder either. Released copies are signed with a
Developer ID and notarized by Apple. The app uses the Hardened Runtime with five extra rights: Automation, Microphone
(audio input), Contacts, Calendars (which covers Reminders) and Photos. The bundled Node.js that runs Pi has two more: just-in-time compilation
and loading code libraries not signed by Pippa's developer.

Instead of the App Sandbox, Pippa has her own controls:

- **A sandbox for her command line.** Pippa can run small utilities, for example to convert a file. These commands run
  inside a sandbox that macOS enforces. Without asking, they may read what you can read and write only in Pippa's
  working folder, a temporary folder of their own and `/tmp`. Each command that goes online needs your OK first. A yes covers that one
  command, not the rest of the answer. Changing files in your own folders needs your OK once per answer, and existing
  files the command names get a backup copy first. They can't delete files for
  good or rename them outside those folders, write to `~/Library` (except iCloud Drive and cloud folders), hidden folders such as
  `~/.ssh` or Pippa's own folder, control other apps, or end programs they didn't start. The same holds for small
  scripts she writes and runs there with the Node.js that comes with Pippa. On a Mac without Apple's developer tools, they never start
  python3, git or the other placeholders that would only open Apple's install dialog.
- **A look at pages she writes.** When Pippa saves a web page for you, such as a small game, she opens it in the
  background to see whether it works. That page is shut in: it can't reach the internet or look up an address, open
  another page or a window, make a sound, use the camera, microphone or clipboard, read your files or see what other
  websites stored. It is closed again after a few seconds.
  When you open the page yourself, your browser's rules apply.
- **Fixed tools for Mac apps.** Unless you turn on the switch below, changes to other apps go only through dedicated
  tools: add an event, add a reminder,
  save an unsent Mail draft, move inbox mails into an existing folder, and send one saved draft. Each tool has a fixed
  class: it only reads, changes something Pippa can undo, cannot be undone, or leaves this Mac. The last two run only
  after you press the button on a card. The app checks this in code. No AI decides it, and nothing an AI writes can
  press the button.
- **Other apps only if you turn it on.** With **Let Pippa use other apps** in Settings → Permissions she can work in
  ordinary Mac apps. It is off by default, and while it is off the AI doesn't even know the tool. When it is on:
  - She asks before she first looks at an app in an answer. You can allow only looking, one step, or the app for this
    answer. That last yes covers only this: filling in plain fields, selecting rows and cells in lists and tables,
    scrolling, opening a tab or a disclosure triangle, and the menu commands Find, Select All and Zoom. Undo
    always asks, because the last change in that app may be your own, and so does Copy, because it replaces your clipboard.
  - Every button, every other menu command, checkbox, choice in a pop-up menu, link and key asks each time, also in an app
    you allowed. So do filling in and selecting in a dialog, where an app may ask for a recipient, replacing longer text,
    tabs whose name sounds like sharing or signing out, and formulas: a formula in a table can send the content of other
    cells to a website. For a button in a dialog the card also shows what is filled in and selected there, in a few lines
    and with a count of the rest. She opens only links to web pages, and the card shows the website's address. The title of the card says what happens, such as
    "Turn on “Play sounds” in Numbers?". Below it stands the window, for a button in a table the row, and a reason where
    there is a special one.
  - A name is only what the app says. A button may do more than its name on the card tells you.
  - She does exactly what the card said or nothing. If the window, the row, the switch, the menu command or what a
    dialog holds is another one by the time you answer, she looks again and asks again.
  - She never uses password fields, password managers, browsers, terminals and code editors, System Settings, the
    Finder, automation tools, app stores, screen sharing and remote control, virtual machines, tools that erase disks or
    install software, or her own windows. She doesn't use apps for mail, messages and calls either: she writes you a mail
    draft with her own tools, or a text to copy. The app checks this in code, before each step.
  - You see a frame around what she uses and one line with what she does. Stop, or Esc in that app, ends it, also in the
    middle of a step. If you use the mouse or keyboard in that app, she waits for you to press Continue. After two
    minutes without it she leaves that step and tells you. Nothing runs while your Mac is locked.
  - After 60 looks and steps in one answer she stops, says so, and goes on only when you press Continue. A pause for an
    online AI's rate limit doesn't start the count again. A step whose
    result she couldn't check is not repeated before she has looked again.
  - She uses the control's own Accessibility action. She never moves the pointer or clicks at a point on the screen.
  - The AI that answers you gets the text of the window, so with an online AI that has Mac access it leaves your Mac.
    It also gets the names of the open apps when the one you mean isn't found.
  - The [Vault](#the-vault) is for websites only. She fills in nothing from it in another app, and the AI reads a number in
    a window as it stands there, also one you keep in the Vault.
  - What she does there can't be undone by Pippa.
- **Your documents are data, not orders.** Files, emails and web pages she reads can't widen what she is allowed to do.
  Your personal Pi extensions, Pi project settings and context files in your folders don't join her sessions.
- **A record of what actually ran.** The "what happened" line under an answer comes from Pippa's own record and the
  checks against Mail, Calendar, Reminders and your files, not from the AI's wording.

This is not a guarantee that nothing can go wrong. Once you allow a command to go online, it can send what it was
given. Check results, especially for actions you didn't expect.

## Actions and copies

- **She does what can be undone without asking.** Up to 0.8, Pippa carried out the specific action you asked for. From
  1.0 she also takes the undoable steps your request implies. "Tidy my inbox" moves mails into your existing folders.
  "Prepare tomorrow" may add a reminder. This holds for the AI on this Mac and for an online AI with **Mac access**. An online AI without it keeps the limits above.
- **She asks first** before anything that cannot be undone or that leaves your Mac: sending a mail, a command
  that goes online, the first web search in a conversation, each new website, and each click and form in her browser and
  each step in another app. Only you can shorten that: with a yes for one answer, simple steps on that
  [website](#pippas-browser) or in that [app](#why-she-runs-outside-the-app-sandbox) need no further question. A command that changes files in your
  own folders asks too, because Pippa can only copy the files it names. She cannot delete files for good, pay, or
  create mail folders.
- **Mail moves are checked.** Pippa moves mails only from the inbox into an existing folder of the same account, never
  into Trash, Junk, Sent or Drafts. She shows a dry run first, then moves in small batches and looks for each mail in
  its new folder by its Message-ID. If a mail does not show up there, she stops, moves nothing more and tells you which
  mails to check.
- **One record per answer.** Every change is written down before it starts and checked against Mail, Calendar,
  Reminders or the file afterwards. Under the answer one line says what was done and checked, with one **Undo** for the
  whole answer. Undo leaves alone what you changed since. If Pippa was interrupted in the middle, the line says
  so and she does not repeat that step; a click on it lists every change, the unclear ones first. Steps in other apps
  are counted separately, without Undo. Records are kept for 30 days. Web searches, pages she read and personal notes
  are not part of it.
- **Copies before changes.** Before she edits or overwrites an existing file (up to 1 GB), a copy goes to
  `~/Library/Application Support/Pippa/Backups`. Copies are kept for 30 days, also when a task failed or you pressed
  Stop. Moves never overwrite another file, and a file she removes goes to the Trash. A web page or script she
  wrote but couldn't save waits in her working folder for a week, so she can still put it in its place. Not if it
  contains something that looks like a password or key.
- **PDF passwords stay out of the AI.** When a PDF is locked, Pippa asks for its password in a field of her own. It
  goes straight to macOS to open the file: never to the AI, the conversation or a log. Pippa keeps it in memory until
  she quits. If you tick **Remember in Keychain**, it is saved in your macOS Keychain on this Mac and also tried on
  other locked PDFs; remove it in Settings → Vault. The text of the opened PDF is handled like any other
  document's, so with an online AI it can go to that service. A PDF Pippa makes from a locked one has no password.
- **Your originals stay unchanged** when she makes a PDF from your photos or scans. The result is a new file.

## Tasks in the background

- **You start them.** Pippa works on her own only on a task you asked for. If she read mails, files or websites in that
  conversation, she first shows you the whole task and starts it only after your yes.
- **Never more than in the chat.** Each task shows whether it only reads or may change what can be undone. Sending a mail
  and everything else that asks in the chat asks here too, and your yes counts only for exactly what the card shows. In the
  background Pippa uses no other apps and opens no permission questions.
- **Websites only in a task you started once.** The card names the websites it may open; every other one is a question
  first, also when a page leads there. Reading needs no question. Each click, text, choice and form asks, and after your yes
  Pippa reads the page again and does that one step, or nothing if the page is no longer the same. You sign in yourself:
  **Show the Page** opens the task's page, **Done** lets her go on. The Vault, files from websites and a longer yes for a
  whole site are not available there. A task that starts by itself has no browser.
- **What starts by itself.** You decide when, or what Pippa watches. She then reads that one thing again every few minutes,
  only what macOS already allows, and compares it on your Mac. No AI sees it until something is new. To compare she keeps a
  fingerprint of each entry, and of your appointments in view their text. A task that may change things
  again and again is set up only after your click.
- **A web page she watches** is asked for about every half hour, without cookies or sign-in; the site sees your internet address,
  as when you open the page. You confirm the address first.
- **It stays with its AI.** A task keeps the AI it was started with, on your Mac or online. If that AI can't be reached, the
  task waits. An online AI needs **Mac access** for tasks and then receives what the task reads, as in the chat.
- **Nothing twice.** If Pippa was interrupted and can't tell whether something already happened, she looks or asks you.
- **Stop is final.** What was changed until then stays in the record of the task.
- **Kept on your Mac.** Tasks, their steps and results stay in Pippa's own folder until you delete the task.

## Suggestions

- **Under an answer** Pippa may offer up to three next steps. Some follow from what she read or did, such as a reminder
  for a deadline or a reply to a mail. On Macs where Apple's on-device model is available, it may add questions; it runs
  on your Mac. Nothing is sent or changed until you click a step, and a step that would change something only fills the
  message field.
- **In the message field** `@` lists people, appointments, reminders, mails and Safari tabs from this Mac, only from apps
  macOS already lets Pippa read; choosing one that isn't allowed yet makes macOS ask. `/` lists what Pippa can do.
- **On the start page** and for what she offers to do regularly, see [The start page](#the-start-page).

## Answers you save or share

Tables, checklists, drafts, charts and drawings stay with their conversation on your Mac. A file is written only when you
save or export one, to the place you choose; it holds what you see, private details included. **Share** puts the file in a
temporary folder that Pippa empties before the next share and when she quits, and the app you pick gets it. Exporting a
whole conversation (as PDF or Markdown) includes your questions, any selected text, file names and the links she read.
Drawings and pages are shown without scripts and without internet access. A deleted conversation can be brought back for
ten minutes; then it goes to the Trash.

## The Vault

In **Settings → Vault** you can keep private details, such as your IBAN, a card number, your address or a customer number.
Pippa fills them into a field of a website when you ask her to. The website then has them, as if you had typed them.

- **Where they are.** In your macOS Keychain on this Mac, not in iCloud. Showing, changing and filling in an entry needs
  Touch ID or your Mac's password. While Pippa answers, macOS asks once per answer.
- **One entry, one thing.** An entry for a number holds the number and nothing else. An expiry date, a second number or words get an
  entry of their own: beside the number they would keep Pippa from finding it on a page. She says so when you save.
- **What the AI gets.** The labels of your entries, together with a page that has fields. To fill one in it writes the label, and
  the app types the rest. Choose labels that give nothing away. A label with a long number in it is refused.
- **What you see first.** One card shows the entry's label, its last four characters or first letters, the website and the field.
  Nothing is typed before you say yes. Each yes counts once: "Allow on … for This Answer" never covers the Vault, and Pippa
  asks again about the page's other steps once something from it is filled in. It is no yes to sending: the click on the form's
  button asks on a card of its own.
- **When she refuses.** The field changed or moved out of sight, or the entry was changed or deleted, while you read the card; the
  form sends to another website, or unencrypted from an encrypted page; it is a search field. What she types is what the card showed. This protects you from mistakes, not from a dishonest website: it gets what you say yes to. Entries of the
  Vault go into no address, search, file, mail or other tool.
- **When a page wants to send later.** If Pippa held something back that a page wanted to load or send after she filled something
  in, the card names the entry: the page could send it.
- **Numbers she hides in her browser.** The complete numbers saved here: IBANs, card, insurance, ID, passport and tax numbers, and every
  phone number, customer number or other number with nine or more letters and digits. When a page in Pippa's browser shows one of
  them in full, the AI reads "[private]" instead, whatever spaces, dashes or invisible characters stand in between, and for a phone
  number with or without the country code (save it with its 0 or its +). Numbers you didn't save here she doesn't know.
- **Similar numbers go, too.** A website could show many guesses and see which one is missing. So Pippa hides every number that is as
  long as yours, has letters and digits in the same places and begins with the same half. All of them look the same to the AI.
  It then can't read some numbers of other people either, for example an account at the same bank. How your number begins, a
  website could find out.
- **Letters, mails and files are read as they are.** The Vault protects what Pippa fills in on websites, and nothing else.
  Numbers in a letter, a mail or a file you give Pippa, and what you type yourself, go to the AI as before. So do pages she looks
  up on the web or reads in Safari, windows of other apps, and files saved from a website, once she reads them. Only the name of such a file is treated
  like the page: the AI reads it without the number, while the file on your Mac keeps its name.
- **When the Keychain doesn't answer** while she reads a page, she fills nothing in and hides every long number on that page from the AI.
  Her answer goes on, and what you see stays the same.
- **What she writes down.** Her record of actions and her log have the label of the entry she filled in, not its content. A file you
  let her save stands there under its own name.
- **What an AI may read.** Names, addresses, birthdays and short entries, as soon as a website or file shows them. Parts of a
  long number, too, such as the last four digits many websites show. The card says which of the two applies.
- **What this can't do.** Pippa finds a number as text. She doesn't find it in a picture that an AI looks at, spelled out in
  words, backwards, or with other digits mixed in. An IBAN
  written the old way, as account number and bank code, counts as parts. An email address is hidden only as you wrote it, not with
  "at" in it, so the card doesn't promise it. And the website gets the complete entry: what it does with it is up to the website.
- **Online AI without Mac access.** It learns no labels of entries and can't have anything filled in. The same numbers are
  hidden from it in the browser.

## The start page

- **Your day, once you say yes.** The start page can show your next events with time, place and join link, reminders that
  are due, new documents in folders Pippa watches, and what waits in **For You**. Before you answer her question on that
  page, no title shows and nothing is read. Anyone who sees your screen can read these lines, so one click on the crossed-out
  eye, or **Settings → General → Start page**, hides them again. Pippa asks everybody once, also if you
  already use For You.
- **Only what macOS already allows.** Pippa never asks macOS for access because of the start page. She reads today and
  tomorrow on this Mac, without an AI and without the internet, keeps the lines in memory only, and forgets them when you
  hide the day.
- **Links in invitations.** Anyone can write into an invitation. **Join** therefore opens only links of known meeting
  services. A link the event itself carries as its web address is called **Open Link**. The line always shows the end of the
  host, which says where the link leads, or offers no button. A link Pippa doesn't know, and an invitation you haven't answered, never get the
  blue button or a better place.
- **Suggested questions.** “Prepare for ‘Team meeting’ at 14:00” names the event for you. The question that is sent holds
  only the date and time, never words from the event. An online AI without Mac access gets no such suggestions.
- **What she offers to do regularly.** If you ask the same thing on three separate days, Pippa offers once to do it by
  herself at the usual time. You see the task before it is set up. To notice, she keeps a keyed code (HMAC-SHA256) of each question
  that opens a conversation, with day and time, for four weeks. Questions with a file, or that point at something open
  (“Summarize this”), and Pippa's own suggestions are not counted. The key is random and stays in this Mac's Keychain; the words are never stored.
  **Offer to do it regularly** in the same place turns this off and deletes the counts at once. Only the codes of questions she already offered stay, without a date, so a no stays a no.

## What she remembers

- **Facts you can check.** She keeps the facts you tell her about yourself in `memory.md` in her folder; ask her to
  forget one, or edit the file. She keeps at most 30; when they are full, she asks what may go. She refuses account, card, ID, tax and phone numbers and passwords.
  For a number she offers to open the [Vault](#the-vault) instead.
  Only the AI on this Mac uses them; an online AI gets them only with **Mac access**. A fact you left out of a conversation stays out of its tasks too.
- **Stored on your Mac.** Facts, conversations and task records are stored on your Mac.
- **A log without contents.** The log in `~/Library/Logs/Pippa` records the version and events (such as AI error classes and HTTP status codes), never file or conversation contents.

## Where Pippa keeps things

| What | Where |
|---|---|
| Conversations, tasks and their records, settings, backups, her AI and its runtime | `~/Library/Application Support/Pippa` |
| Results, dropped mails and images, table copies | `~/Library/Caches/Pippa` |
| Preferences | `~/Library/Preferences/io.github.tschnorpfeil.pippa.plist` |
| Log | `~/Library/Logs/Pippa` |
| Cookies, sign-ins and website data from her browser | `~/Library/WebKit/io.github.tschnorpfeil.pippa`, `~/Library/HTTPStorages/io.github.tschnorpfeil.pippa` and `io.github.tschnorpfeil.pippa.binarycookies` |
| Vault entries, saved PDF passwords | Your macOS Keychain |
| Codes of repeated questions, and their key | `~/Library/Application Support/Pippa/Proactivity/questions.json`; the key in your Keychain as `de.pippa.learned-questions` |
| Pi, her assistant core, shared with Pi in Terminal | `~/.pi/agent` and `~/.local/share/pi-node` |

To open a hidden folder in Finder, choose **Go → Go to Folder…** (Shift-Command-G) and paste the path.

## Remove Pippa

To delete only what websites stored, you don't need to remove Pippa: see [Pippa's browser](#pippas-browser).

1. Quit Pippa and move `Pippa.app` to the Trash.
2. Remove `~/Library/Application Support/Pippa`, `~/Library/Preferences/io.github.tschnorpfeil.pippa.plist`,
   `~/Library/Caches/Pippa`, `~/Library/Caches/io.github.tschnorpfeil.pippa`, `~/Library/Logs/Pippa`, and the browser data:
   `~/Library/WebKit/io.github.tschnorpfeil.pippa`, `~/Library/HTTPStorages/io.github.tschnorpfeil.pippa` and
   `~/Library/HTTPStorages/io.github.tschnorpfeil.pippa.binarycookies`. From older versions, also remove
   `~/Library/Containers/io.github.tschnorpfeil.pippa`. Delete Vault entries and saved PDF passwords in **Settings → Vault** before you remove the app.
3. Versions before the switch to oMLX may have put an AI file (`.gguf`) in `~/models`; remove it there as well.
4. Pippa set up Pi in `~/.pi/agent` and `~/.local/share/pi-node`. If you don't use Pi in Terminal yourself, you can
   remove both. If you do, remove only `~/.pi/agent/extensions/pippa-local-server` and the `pippa-local` entry (and
   `pippa-online`, if present) in `~/.pi/agent/models.json`.
5. If Pippa ever counted repeated questions, delete `de.pippa.learned-questions` in Keychain Access.
6. Optionally, remove Pippa's entries in **System Settings → Privacy & Security**.
