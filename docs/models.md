# Pippa's local AI

Pippa has no picker for local models; the one in the question field switches between this Mac and signed-in online
services. She picks the local model that fits your Mac's memory and serves it through
[oMLX](https://github.com/jundot/omlx): **Qwen 4 35B** in oQ3h
([`Jundot/Qwen4-35B-A3B-oQ3h-mtp`](https://huggingface.co/Jundot/Qwen4-35B-A3B-oQ3h-mtp)) on 32 GB Macs
and up, and **Ornith 1.5 9B** in MLX 4-bit
([`ornith-ai/Ornith-1.5-9B-MLX-4bit`](https://huggingface.co/ornith-ai/Ornith-1.5-9B-MLX-4bit)) on 16 and 24 GB Macs.
She tells you the download size and asks before downloading. With an online AI switched on, she works without that
download.

The [README](../README.md#will-it-run-on-my-mac) has the short version.

## Which Macs

| Mac | Local AI | Context | Thinking | Download | Memory in use |
|---|---|---|---|---|---|
| Apple silicon, 32 GB or more | Qwen 4 35B (oQ3h, vision) | 32K tokens | High (`reasoning_effort`) | ~31.3 GB | ~17.8 GB |
| Apple silicon, 24 GB | Ornith 1.5 9B (MLX 4-bit) | 32K tokens | Medium | ~5.4 GB | ~6.5 GB |
| Apple silicon, 16 or 18 GB | Ornith 1.5 9B (MLX 4-bit) | 16K tokens | Medium | ~5.4 GB | ~6.5 GB |
| Less than 16 GB | None; use an online AI | | | | |

Qwen 4 reads its n-gram table from the SSD, so it needs less memory than its download size suggests. On a 32 GB Mac it
still needs most of the memory oMLX may use: with many other apps open it may not load until some are closed.

Sizes are decimal gigabytes and include the Python runtime with oMLX (~0.33 GB). oMLX unloads the model by itself when
Pippa has been idle for a while, and upgrading a Mac to a new catalog model moves the old model folder to the Trash once
the new one is verified.

## Why this model and engine

- **One model.** The old table by memory meant three models to tune and test. One model that fits every supported Mac
  is one thing to test and one thing to fix.
- **One answer** may be 6,144 tokens long on 16 GB, 8,192 on 24 GB and 16,384 with Qwen 4. A small page or program takes
  3,000 to 6,000. An answer cut off in the middle of a step goes on once by itself, shorter (`goOnAfterCut`).
- **Ornith 1.5 9B** is built on Qwen 3.5 9B, the model Pippa used before on 16 and 24 GB. In Pi it runs at 25 to
  30 tokens per second on a 24 GB Mac and leaves the Mac usable.
- **Qwen 4 at temperature 0.3, not the publisher's 1.0.** The 3-bit build slips English or garbled words into German
  answers ("etwabeatmung", "gerçekten"). Three German questions, 12 answers per setting, words per 1,000 that macOS's
  German dictionary doesn't know (rare but correct compounds are among them): 33 at 1.0, 27 at 0.6, 25 at 0.3. Without
  multi-token prediction it was 45 and 25 at 1.0 and 0.6, and neither a minimum probability
  of 0.1 nor thinking off or high helped. Some garbled words remain at every setting. Inkling 2 Mini, the model before,
  had 9 at 0.6 in the same test, with shorter and plainer answers. On 14 everyday tasks in the app Qwen 4 at 0.3 wrote
  clean German, called tools more directly and answered in 8 to 84 seconds, Inkling in 23 to 175.
- **Qwen 4 thinks at high, not low** (it knows no medium). Asked for the last day to give notice under a 21-page lease, it
  was right in three of three runs at high; at low in four of five, and once it argued with itself in the answer and
  ended on a wrong date. At low it also put a gross price in a net row in two of three comparisons, at high in none.
  Everyday tasks took a few seconds longer, hard ones about a third.
- **oMLX instead of llama.cpp.** MLX is built for Apple silicon; oMLX serves an OpenAI-compatible API, keeps its own
  prompt cache on disk and unloads the model when idle. Pippa no longer builds or bundles an engine of her own.

The decision and what it removed: [Local AI: oMLX and Ornith 1.5 9B](omlx-switch.md). Other engines, models and
speed-ups compared, with a plan by memory size: [research, November 2026](local-ai-research-2026-11.md).

These are small tests, not quality guarantees. Local AI can miss details or get facts wrong; check important names,
amounts and dates against the original.

## Where the files go

Everything lives in `~/Library/Application Support/Pippa`:

| What | Folder |
|---|---|
| Model files (one pinned revision, each file with size and SHA-256) | `omlx/models/ornith-1.5-9b-mlx-4bit/` |
| oMLX settings (loopback only, fixed port, key) and its prompt cache | `omlx/settings.json`, `omlx/cache/` |
| Python runtime with oMLX (pinned archive, SHA-256 checked) | `mlx-runtime/<version>/` |

The model comes from Hugging Face, the runtime from Pippa's GitHub releases. Downloads resume and are verified before
use. If Hugging Face fails (blocked, refused, broken off or stuck), Pippa fetches the same files from a mirror on
Pippa's GitHub releases without asking, and switches back and forth on every failed attempt, continuing where the
file stopped. Each file is still checked against the SHA-256 pinned in the catalog, so the mirror cannot slip in
other bytes. If the same model is already on your Mac from oMLX (`~/.omlx/models`), LM Studio (`~/.lmstudio/models`)
or the Hugging Face cache (`~/.cache/huggingface/hub`), Pippa checks each file's SHA-256 and clones it (APFS, no extra
space) instead of downloading it. The other app's files are left as they are.

The server listens only on 127.0.0.1. Pippa starts it when needed; `pi` in the terminal starts the same server through
Pippa's extension when the app is not running.

## Changing the model

For developers:

1. Put the new entry in [`catalog.json`](../app/Sources/PippaCore/Resources/catalog.json) (key, label, repo, context,
   thinking, memory). The key is the folder name and the model id that oMLX serves and Pi asks for.
2. Pin it: `scripts/pin-model.sh <key> <hf-repo>` writes the revision and each file's size and SHA-256.
   `build-app.sh` refuses a model that is not pinned (`scripts/check-default-models.py`).
3. Mirror it: add `license` (as the publisher states it) and `mirror` (`url`: the release download folder of this repo
   with tag `model-<key>-<revision[:7]>`, `partSize`: below 2 GiB, GitHub's asset limit) to the entry, then run
   `scripts/mirror-model.sh <key> --dry-run` and, once that looks right, without `--dry-run`. It finds the pinned files
   on this Mac (Pippa's model folder, `~/.omlx/models/<repo>`, the Hugging Face cache), checks size and SHA-256 of
   each, and publishes them as a pre-release that is never "latest", with the model card as `MODEL-CARD.md`. On the
   mirror a file is named after its path with `/` replaced by `--`; a file above `partSize` lies there in parts
   `<name>.part-0`, `.part-1`, … of `partSize` bytes that, joined, are the file. Publish the mirror before the release
   that ships the catalog entry; until then Pippa only finds the mirror empty and keeps trying Hugging Face.
4. Check the memory floor and context in `ModelSelector` ([`Models.swift`](../app/Sources/PippaCore/Models.swift)) and
   the thinking switch in `PiModelTuning`.
5. A new oMLX version means a new runtime archive with oMLX's native kernels: push to a `ci/mlx-runtime-*` branch (or
   start `.github/workflows/mlx-runtime.yml` by hand), check the run's kernel and minimum-macOS steps, publish the
   artifact as the `mlx-runtime-<version>` pre-release, then copy its manifest to
   [`mlx-runtime.json`](../app/Sources/PippaCore/Resources/mlx-runtime.json). `scripts/build-mlx-runtime.sh` alone
   builds without kernels on a Mac without Xcode, for local checks only, and leaves `mlx-runtime.json` as it is.

## Using an existing local server (LM Studio, Ollama)

If you already run a local OpenAI-compatible model server on this Mac — such as **LM Studio**
(`http://127.0.0.1:1234/v1`), **Ollama** (`http://127.0.0.1:11434/v1`), or another loopback server — you can connect
Pippa to it instead of downloading her built-in oMLX runtime and model. Open **Settings → AI → Local model server** (or
click **Use LM Studio or Ollama…** during first-run setup): Pippa checks the standard loopback ports, lists available
models from `/v1/models`, and tests the chosen model before switching.

- **No oMLX download or background server.** While an external local server is active, Pippa does not download her
  bundled weights or start oMLX. You can switch back to Pippa's built-in AI at any time from **Settings → AI**.
- **Loopback only, enforced in code.** Pippa accepts only `http://` addresses on `127.0.0.1`, `localhost`, or `[::1]`
  and rejects LAN IPs, remote hosts, non-HTTP schemes, proxies, and HTTP redirects at every step (URL parsing, model
  discovery, connection testing, Pi configuration, and runtime requests). Pi reads this server (`pippa-loopback`) from a
  private process-scoped folder and leaves `~/.pi/agent/models.json` and `pippa-local` untouched.
- **Same safety controls, untested models.** Pippa's tool list, `--no-context-files`, action-class confirmations,
  RunJournal **Undo**, Touch ID **Vault**, and per-app permissions work the same way. Because Pippa's tools and prompts
  are only tested against her built-in local AI, tool-calling reliability depends on the model you choose. Load the model
  with at least a **32k context window** in LM Studio or Ollama so Pippa's tool definitions and instructions fit
  comfortably, and make sure the selected model runs locally on your Mac rather than forwarding requests to a remote
  service.

## Online AI instead

If you prefer, Pippa can work with an online AI: sign in with your ChatGPT subscription, or add your own OpenAI or
Anthropic key in Settings. While it's on, what you type goes to that service; anything from your Mac goes along only after you check the exact text. See
[Privacy and permissions](privacy-and-permissions.md#online-ai-only-if-you-switch-it-on).
