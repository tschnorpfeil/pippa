<p align="center"><img src="site/icon-512.png" width="104" height="104" alt="Pippa's app icon: three wobbly blue rings on a light tile"></p>
<h1 align="center">Pippa</h1>
<p align="center"><b>A free Mac app that tidies up your files and helps you answer your email.</b><br>
You tell her what you need, she does it, and there is an Undo button if you don't like the result.</p>

<p align="center"><a href="https://github.com/tschnorpfeil/pippa/releases/latest/download/Pippa.dmg"><b>Download for Mac</b></a> &nbsp;|&nbsp; <a href="https://heypippa.app/en/">Try it on the website</a> &nbsp;|&nbsp; <a href="https://github.com/tschnorpfeil/pippa/releases/latest">What's new</a></p>

<p align="center"><img src="docs/images/demo-undo.gif" width="900" alt="A yellow desktop full of loose files asks: Does your Mac look like this? A click on Tidy up sends 28 files into four folders. A click on Undo puts them all back."><br>
<sub>This is the demo from the website. Further down you can see the real app.</sub></p>

Press ⌥ Space anywhere on your Mac and ask for something like "Tidy up my Downloads" or "Which emails still need an answer from me?" Pippa works with your own files, Mail, Calendar and Reminders. Under her answer she lists what she changed, and next to it is the **Undo** button.

You need a Mac with an M1 chip or later and macOS 26.2. If it has at least 16 GB of memory, Pippa's AI runs on the Mac itself and you don't need an account anywhere. The code is open source under the MIT license.

## What you can ask her

| You say | You get |
|---|---|
| Where is the invoice for my bike helmet? | The file, even if it is called RE-88210. Pippa searches the text inside your files. |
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

Tidying up is something she just does, because you can undo it. An email can't be called back, so she shows it to you first.

| Without asking | Only after you say yes |
|---|---|
| Move and rename files | Send an email |
| Add appointments and reminders | Search the web, one OK per conversation |
| Save a reply as a draft | Fill in a form on a website |
| Sort emails into your folders | Run a command that changes your files or goes online |

This list is built into the app, so the AI can't talk its way around it. Files she removes go to the Trash. When she has sorted files into new folders, Undo puts the files back and leaves the empty folders. If she moves files to another drive, Undo can't bring them back from there and you have to move them yourself.

<p align="center"><img src="docs/images/island-send.png" width="440" alt="Pippa Island under the notch: Needs your OK. Send this mail? With recipient, subject and the full text, and the buttons Open Pippa, Don't Send and Send."></p>

## Where your data goes

If your Mac has at least 16 GB of memory, Pippa's AI runs right on it, so your files don't have to be uploaded anywhere for her to read them. Once the AI is downloaded, it works without internet. You don't need an account, and the app doesn't track you.

She goes online to download her AI and updates, for web searches and websites after you agree, and to send an email you approved. You can also switch on an online AI such as ChatGPT, Claude or OpenRouter. Your questions then go to that provider. Content from Mail, documents, Calendar, Reminders and Photos goes along only after you have checked it, unless you turn on **Mac access** for that AI. All of it in detail: [Privacy and permissions](docs/privacy-and-permissions.md).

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
