<p align="center"><img src="site/icon-512.png" width="104" height="104" alt="Pippa's app icon: three wobbly blue rings on a light tile"></p>
<h1 align="center">Pippa</h1>
<p align="center"><b>A free, open-source AI agent that gets things done on your Mac.</b></p>

<p align="center"><a href="https://github.com/tschnorpfeil/pippa/releases/latest/download/Pippa.dmg"><b>Download for Mac</b></a> &nbsp;|&nbsp; <a href="https://heypippa.app/en/">Try the demo</a> &nbsp;|&nbsp; <a href="https://github.com/tschnorpfeil/pippa/releases/latest">What's new</a> &nbsp;|&nbsp; <a href="https://github.com/tschnorpfeil/pippa/discussions">Discussions</a></p>

<p align="center"><img src="docs/images/demo-undo.gif" width="900" alt="“Does your Mac look like this?” appears on a cluttered blue desktop. Click Tidy up and Pippa sorts 28 files into three folders and the Trash. Undo puts them back."></p>

Press ⌥ Space and type “Tidy up my Downloads.” Click **Undo** to put the files back where they were.

Pippa needs an M1 Mac or later with macOS 26.2 or newer. With at least 16 GB of memory, her AI works offline without an account.

Or install with Homebrew:

```sh
brew install --cask tschnorpfeil/tap/pippa
```

## What she does for you

| You say | You get |
|---|---|
| Where is the invoice for my bike helmet? | Pippa can find the invoice by its contents, even if it’s called RE-88210. |
| Which emails still need an answer from me? | A list of people waiting for a reply and how long they’ve been waiting. Pippa skips emails you’ve already answered. |
| Tell her Tuesday works, and put it in my calendar. | A reply saved as a draft in Mail and an appointment in Calendar. |
| How much do I owe, and by when? | The amount and due date, with a quote from the letter. A photo taken on your phone works too. |
| Make one PDF from these photos, under 10 MB. | One PDF in the order you chose. Pippa aims for 10 MB. If size doesn’t matter, **Make one PDF** works without AI. |
| Does the total in this spreadsheet add up? | A fresh total and a list of any rows the calculation missed. |
| Tidy up my Downloads. | Files sorted into folders. Moving a file never overwrites another one. |

You can type, dictate or drop files on Pippa. She also:

- rewrites, shortens or translates text you selected in another app, and replaces it when you press **Replace**;
- shows tables you can sort, checklists you can tick and drafts you can correct, and saves answers as PDF or Word;
- opens websites in her own browser, where you watch and can take over, and asks before she clicks or types;
- fills in fields and clicks buttons in other Mac apps, if you turn that on, while you watch and can stop her;
- fills your IBAN or address from the **Vault** into a website after your yes and Touch ID or your password;
- works on longer tasks in the background, asks when she needs you and goes on after a restart;
- shows your day on the start page, if you say yes, and does things by herself at a time or when something is new;
- opens anything with ⌘K, and takes `@` for things on your Mac and `/` for what she can do.

She can also open a locked PDF without showing the password to the AI. More in [What Pippa can do](docs/what-pippa-can-do.md).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
    <img src="docs/images/window-light.png" width="860" alt="Three people are waiting for a reply. Clara Berger has waited six days. Pippa drafts a reply confirming Tuesday and adds the heating appointment to Calendar. Undo reverses both changes.">
  </picture>
  <br><sub>Pippa 1.3</sub>
</p>

## When she asks first

| Without asking | With your approval |
|---|---|
| Move and rename files | Send an email |
| Add appointments and reminders | Search the web, asked before the first search in each conversation |
| Save a reply as a draft | Click or type on a website (one yes can cover plain clicks on a site) |
| Sort emails into existing folders | Run a command that changes your files or goes online |

The app enforces this, not the AI. Removed files go to the Trash. **Undo** leaves new folders behind, empty, and can’t bring files back from another drive.

<p align="center"><img src="docs/images/island-send.png" width="440" alt="Pippa Island asks “Send this mail?” and shows Alex’s reply to Clara confirming Tuesday at 10. The buttons are Open Pippa, Don’t Send and Send."></p>

## Where your data goes

Once downloaded, Pippa’s built-in AI works offline. You don’t need an account, and the app doesn’t track you.

Pippa goes online to download her AI and updates, to search the web and open websites, and to send emails when you click **Send**. The **Vault** keeps details she fills in on websites; letters, mails and files you give her are read by the AI as they are. You can also connect ChatGPT, Claude or another provider. That provider then receives what you type. By default you review text from your Mac before sharing it. If you turn on **Mac access**, the provider’s AI can read files and apps directly without that review. More in [Privacy and permissions](docs/privacy-and-permissions.md).

## Will Pippa run on my Mac?

Pippa needs Apple silicon (M1 or later) and macOS 26.2 or later. Which AI runs on your Mac depends on its memory:

| Memory | AI | Download |
|---|---|---|
| 32 GB or more | Qwen 4 35B, with image support | about 31.3 GB |
| 16 to 24 GB | Ornith 1.5 9B | about 5.4 GB |
| Less than 16 GB | An online AI you choose | No AI download |

With less than 16 GB, connect an online AI. To let it sort files or check your inbox, turn on **Mac access** in Settings → AI.

The app is under 100 MB. Pippa checks your free space and asks before downloading her AI. If you already have the same model in oMLX, LM Studio or Hugging Face, she uses that — or you can connect an already-running **LM Studio** or **Ollama** server on this Mac in **Settings → AI** without downloading Pippa’s built-in AI. More in [Pippa’s local AI](docs/models.md).

## When something else fits better

- For **long documents or difficult questions**, switch to ChatGPT or Claude in Pippa’s settings.
- For **timers**, use Siri.
- For **hundreds of emails**, use an online AI with **Mac access**. In our test with 240 emails, the smaller built-in AI moved none.
- **Check important amounts and deadlines** against the original. Pippa flags dates with a year that she couldn’t find in the document, but she can still miss details.

If she gets something wrong, [open an issue](https://github.com/tschnorpfeil/pippa/issues) with your version, what you asked and what happened. Please use made-up examples. For questions, workflows or model benchmarks, join [Discussions](https://github.com/tschnorpfeil/pippa/discussions).

## Good to know

- Pippa may answer in German when you ask about letters or deadlines. Her instructions for those tasks are in German.
- Pippa runs outside Apple’s App Sandbox so she can work with your folders and apps. macOS asks before she reaches protected folders, Mail, Calendar or Photos. She doesn’t need Full Disk Access.
- She checks for updates once a day and installs them when you quit or step away.
- [How to uninstall Pippa and remove her files](docs/privacy-and-permissions.md#remove-pippa)

## Build from source

You need an Apple silicon Mac with macOS 26.2 or later and the Command Line Tools with Swift 6 (`xcode-select --install`). Xcode is not needed.

```sh
scripts/build-app.sh                        # dist/Pippa.app
swift run --package-path app PippaChecks    # checks, no AI download needed
```

[Developing Pippa](docs/development.md) covers architecture, checks and releases. Please read [Contributing](CONTRIBUTING.md) before you open a pull request.

## Credits and license

Built on [Pi](https://github.com/earendil-works/pi), [oMLX](https://github.com/jundot/omlx), [MLX](https://github.com/ml-explore/mlx), [pi-web-access](https://github.com/nicobailon/pi-web-access), [Node.js](https://nodejs.org), [Sparkle](https://sparkle-project.org) and the open models [Ornith](https://huggingface.co/ornith-ai/Ornith-1.5-9B-MLX-4bit) and [Qwen 4 35B](https://huggingface.co/Jundot/Qwen4-35B-A3B-oQ3h-mtp). Full list: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

[MIT licensed](LICENSE), © 2026 Tobias Schnorpfeil. Pippa is an independent project and not affiliated with Apple, Microsoft, OpenAI, Anthropic, Ornith AI or Earendil Works. Mac and macOS are trademarks of Apple Inc.
