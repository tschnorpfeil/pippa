# How we talk about Pippa

For the website, the README, release notes and posts. Checked against version 1.5 and the market in December 2026.

## What we say first

**Does your Mac look like this?** The website opens as a desktop covered in loose files. Pippa tidies it, and Undo puts
the mess back. It shows both things that matter: she does the job, and you can take it back.

German: **Sieht dein Mac auch so aus?**

In a sentence: *Pippa is a free AI agent for your Mac. She drafts emails, adds appointments and fills out forms.* /
*Pippa ist eine kostenlose KI-Agentin für deinen Mac. Sie schreibt Mails, trägt Termine ein und füllt Formulare aus.*

The desktop already shows that she sorts files, so the sentence names other jobs. Never introduce her as an app that
sorts files. Show examples as jobs with a result ("Remind me to pay this bill."), not as questions to a search box.

For page titles: *Pippa, a free AI agent for your Mac* / *Pippa, deine kostenlose KI-Agentin für den Mac*.

## Why this and not something else

- "Local", "private" and "free" are true, and people ask about them, but Local Code by Draw Things, Osaurus and others
  say the same. They are reasons to trust Pippa, not the reason to try her.
- Siri on macOS 27 and Claude Cowork also act in apps or files. "She does things" alone is not special any more.
- What we can show and have not found in the public descriptions of those apps: the changes are listed under the answer,
  with one Undo button for them. That is a search result, not proof. Never write "the only one".
- Undo has limits. Moves to another drive have none, a sent email cannot be called back, and folders Pippa made stay,
  empty. Never write "undo everything".
- Paperwork is one use, not the pitch. It makes Pippa sound like a tax tool.

## Who it is for

People who have a Mac full of files and mail and no wish to learn about models. They worry that an AI will break
something. The Undo answers that worry before they ask.

## What to show, in this order

1. **Tidy up Downloads, then press Undo.** Everybody has that folder, it needs no explanation, and it moves.
2. **Which emails still need an answer from me?** New in 1.3, useful every week.
3. **The Send card.** Shows where Pippa stops.
4. **A letter: how much, by when, and the sentence that says so.** Strong in Germany.
5. **Photos into one PDF.** The first thing that works after installing, before any AI download.

Not yet: mini apps and "Pippa knows your life". They are not in the app.

## Say it like this

| Write | Not |
|---|---|
| She sorts the files and you can undo it. | Effortless file management |
| With 16 GB of memory or more, her AI runs on your Mac. An online AI is off until you turn it on. | Nothing ever leaves your Mac |
| Sorting hundreds of emails needs an online AI. | Handles any workload |
| Pippa asks before she sends an email. | You stay in control |

Cut first. A section needs a headline and at most one short sentence, and some need no sentence. The drawing or the demo
carries the point.

- Say what she does. Leave out why, how it feels and what follows from it.
- Limits go in the FAQ, in one or two sentences.
- No disclaimers under pictures and examples. Use invented names and data.
- No slogans ("Said and done. Or undone."), no jokes on the side, no three of everything.
- Name the file, the person, the button. Use the button names from the app.
- German and English are written separately, not translated.

## The look

The page is the screen of a MacBook. A black edge stays around it while you scroll, and Pippa hangs in its notch. Only her
colors: blue, light blue, white and black. No yellow or coral, no shadows or gradients. Her own buttons are blue on
black, download buttons are white on blue. Bagel Fat One for headlines, the system font for the rest, Gochi Hand for one
handwritten note. The drawings are icons of ordinary files, folders are light blue as on the Mac.

Her face is blue while she waits or works, green when she is done and red for a moment after Undo or "Don't Send".
While she types the reply, it turns into the same handwriting as in the app. One line bends from shape to shape; two
shapes never lie on top of each other.

Scrolling tidies. Each section arrives crooked and is straight once it fills the screen; scrolling back undoes it. The
first screen always fits the window, files and folders included.

## Ready to post

**One line.** Pippa is a free, open-source AI agent for your Mac. Ask her to reply to an email and add the appointment
to Calendar. One click undoes both changes.

**Show HN.** Title: *Show HN: Pippa, an open-source Mac AI agent with Undo*

> I built an AI agent for my Mac. I press ⌥ Space and ask her which emails I still need to answer. Then I can say
> “Tell Clara Tuesday works and put it on my calendar.”
>
> Pippa saves the reply as a draft and adds the appointment. The app records both changes in a journal so one click
> can undo them. Sending requires a separate click on Send, enforced in code. Undo doesn’t cover moves between drives
> yet.
>
> Pippa runs a 9B model through oMLX on Macs with 16 GB of memory and a larger model on Macs with 32 GB or more. The
> smaller model handles everyday jobs, but in our 240-email test it didn’t move a single message. An online model with
> Mac access correctly filed all 190 messages that belonged in folders.
>
> Requires Apple silicon and macOS 26.2 or later. Written in Swift, MIT licensed.

**r/macapps.** Title: *Pippa: a free, open-source AI agent for Mac that can tidy your Downloads and undo it in one
click*

**Deutsch, kurz.** Pippa ist eine kostenlose KI-Agentin für deinen Mac. Sag ihr, dass der Termin am Dienstag passt.
Sie legt die Antwort als Entwurf in Mail ab und trägt den Termin im Kalender ein. Beides kannst du mit einem Klick
rückgängig machen. Open Source, ab 16 GB Arbeitsspeicher auch offline.
