<p align="center"><img src="site/icon-512.png" width="104" height="104" alt="Pippa's app icon: three wobbly blue rings on a light tile"></p>
<h1 align="center">Pippa</h1>
<p align="center"><b>Tell your Mac what needs doing.</b><br>
Pippa is a free assistant for your Mac. She sorts files, finds unanswered emails and drafts replies.<br>You see what she changed, and you can undo it.</p>

<p align="center"><a href="https://github.com/tschnorpfeil/pippa/releases/latest/download/Pippa.dmg"><b>Download for Mac</b></a> &nbsp;|&nbsp; <a href="https://heypippa.app/en/">Try the demo</a> &nbsp;|&nbsp; <a href="https://github.com/tschnorpfeil/pippa/releases/latest">What's new</a></p>

<p align="center"><img src="docs/images/demo-undo.gif" width="900" alt="Demo with made-up files: someone asks Pippa to tidy up Downloads. Fourteen loose files fly into four folders, Pippa shows 14 changes saved. A click on Undo puts every file back and leaves the four folders empty."><br>
<sub>The scripted demo from the website, with made-up files. The app itself is pictured below.</sub></p>

You press ⌥ Space and say what you want: "Tidy up my Downloads" or "Which emails still need an answer from me?" Pippa works in the apps you already use. Under her answer you see what she changed, with an **Undo** button.

She needs a Mac with Apple silicon and macOS 26.2 or later. With 16 GB of memory or more, her AI runs on your Mac and you need no account. MIT licensed, no subscription.

## What you can ask her

| You say | You get |
|---|---|
| Where is the invoice for my bike helmet? | The file, found by what is in it. The file name does not have to say "invoice". |
| Which emails still need an answer from me? | A short list from the past 14 days with how long each person has waited. Emails you already answered are left out. |
| Tell her Tuesday works, and put it in my calendar. | A reply saved as a draft in Mail and an appointment in Calendar. |
| How much do I owe, and by when? | The amount, the date and the sentence from the letter that says so. A phone photo of the letter is enough. |
| Make one PDF from these photos, under 10 MB. | One file, pages in your order. Without a size limit, the **One PDF** button does this with no AI at all. |
| Does the total in this spreadsheet add up? | The sum, calculated again, and the rows that were left out. |
| Tidy up my Downloads. | Files sorted into folders. She never overwrites a file. |

She can also open locked PDFs (she asks for the password in a field the AI never sees), work through a website in a browser panel while you watch, and prepare a morning overview if you switch that on. You can type, talk or drop files on her. Everything, with limits: [What Pippa can do](docs/what-pippa-can-do.md).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
    <img src="docs/images/window-light.png" width="860" alt="Pippa's window. Asked which emails still need an answer, she lists three with sender, subject and days waiting. Told that Tuesday works, she saves a reply as a draft and adds an appointment. Below: 2 changes saved, with an Undo button.">
  </picture>
  <br><sub>Pippa 1.3, drawn by the app itself with made-up emails.</sub>
</p>

## When she asks first

She can tidy up on her own. Sending needs your OK.

| Right away, with Undo | Only with your OK |
|---|---|
| Move and rename files | Send an email |
| Add appointments and reminders | Search the web, one OK per conversation |
| Save a reply as a draft | Fill in a form on a website |
| Sort emails into your folders | Run a command that changes your files or goes online |

The app's code decides when she has to ask, not the AI. Files she removes go to the Trash. One exception to Undo: she can move files to another drive, but Undo cannot bring them back from there.

<p align="center"><img src="docs/images/island-send.png" width="440" alt="Pippa Island under the notch: Needs your OK. Send this mail? With recipient, subject and the full text, and the buttons Open Pippa, Don't Send and Send."></p>

## Where your data goes

On Macs with 16 GB of memory or more, Pippa has her own AI. Once it is downloaded, it works without internet. There is no Pippa account and no Pippa server, and the app does not track you.

She goes online to download her AI and updates, for web searches and websites after you agree, and to send an email you approved. You can also connect an online AI such as ChatGPT, Claude or OpenRouter. Then your questions go to that provider. Content from Mail, documents, Calendar, Reminders and Photos goes along only after you have checked it, unless you turn on **Mac access** for that AI. All of it in detail: [Privacy and permissions](docs/privacy-and-permissions.md).

## Will it run on my Mac?

Every Mac with Apple silicon (M1 or later) and macOS 26.2 or later can run Pippa. Intel Macs cannot. Memory decides which AI she uses:

| Memory | Her AI | Download |
|---|---|---|
| 32 GB or more | Inkling 2 Mini, can also look at pictures | about 13.4 GB |
| 16 to 24 GB | Ornith 1.5 9B | about 5.4 GB |
| Less than 16 GB | An online AI you choose | none |

With less than 16 GB you sign in to an online provider. To let that AI sort files or read your inbox, you also have to turn on **Mac access** for it.

The app is under 100 MB. She checks your free space and asks before downloading her AI. If you already have the same model from oMLX, LM Studio or Hugging Face, she uses that. Why these models: [Pippa's local AI](docs/models.md).

## When something else fits better

- **ChatGPT or Claude** are stronger at long texts and hard questions. You can use either as Pippa's online AI.
- **Siri** is quicker for a timer or a single command.
- **Large jobs**, such as sorting hundreds of emails, are too much for the AI on a small Mac. Connect an online AI for those.
- **Amounts and deadlines that matter** need your own look at the original. A local AI can miss details. Pippa marks full dates in her answer that she did not find in what she read.

If she gets something wrong, [open an issue](https://github.com/tschnorpfeil/pippa/issues) with your version, what you asked and what happened. Please use made-up examples.

## Good to know

- Her built-in instructions for letters and deadlines are in German, so an answer may come back in German.
- She runs outside the App Sandbox, because a sandboxed app could not work with your folders and Mac apps this way. macOS still asks before she reaches your files, Mail, Calendar or Photos. She does not need Full Disk Access.
- She checks for updates once a day and installs them when you quit or step away.
- To remove her and her files, follow [these steps](docs/privacy-and-permissions.md#remove-pippa).

## Build from source

You need an Apple silicon Mac with macOS 26.2 or later and the Command Line Tools with Swift 6 (`xcode-select --install`). Xcode is not needed.

```sh
scripts/build-app.sh                        # dist/Pippa.app
swift run --package-path app PippaChecks    # checks, no AI download needed
```

[Developing Pippa](docs/development.md) covers architecture, checks and releases. Please read [Contributing](CONTRIBUTING.md) before you open a pull request.

## Credits and license

Built on [Pi](https://github.com/earendil-works/pi), [oMLX](https://github.com/jundot/omlx), [MLX](https://github.com/ml-explore/mlx), [pi-web-access](https://github.com/nicobailon/pi-web-access), [Node.js](https://nodejs.org), [Sparkle](https://sparkle-project.org) and the open models [Ornith](https://huggingface.co/ornith-ai/Ornith-1.5-9B-MLX-4bit) and [Inkling 2 Mini](https://huggingface.co/mlx-community/Inkling-2-Mini-oQ3e-mtp). Full list: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

[MIT licensed](LICENSE), © 2026 Tobias Schnorpfeil. Pippa is an independent project and not affiliated with Apple, Microsoft, OpenAI, Anthropic, Ornith AI or Earendil Works. Mac and macOS are trademarks of Apple Inc.
