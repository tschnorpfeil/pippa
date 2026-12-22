# oMLX 0.8.8 and four local models, 2026-12-22

MacBook Air M5, 32 GB, macOS 27.2.1. Ten invented tasks (eight German, two English) from the model comparison of
[model-compare](model-compare/README.md), three rounds, interleaved, 32K window, Pi 1.6.0 with Pippa's prompt, tools
and skills. The app's real MCP server ran over demo data, so documents, drafts and reminders passed Pippa's own checks.
Web pages were saved fixtures. A task was stopped after 240 seconds; the app has its own limits.

## Results

| Model | oMLX | Solved (automatic grade) | Timeouts | Median per task | Footprint loaded / peak | Reading | Writing |
|---|---|---|---|---|---|---|---|
| Inkling 2 Mini oQ3e (shipped, 32 GB) | 0.8.3 | 24 of 30 | 0 | 64 s | 13.3 / 18.4 GB | 486 tok/s | 26 tok/s |
| Inkling 2 Mini oQ3e | 0.8.8 | not run | | | 13.3 / 18.4 GB | 754 tok/s | 27 tok/s |
| Inkling 2 Mini oQ3h | 0.8.8 | 25 of 30 | 0 | 71 s | 14.3 / 17.4 GB | 694 tok/s | 23 tok/s |
| Inkling 2 Mini oQ2h | 0.8.8 | 24 of 30 | 0 | 59 s | 11.3 / 15.4 GB | 711 tok/s | 24 tok/s |
| Qwen4 35B-A3B oQ3h, effort low, MTP, n-gram table on SSD | 0.8.8 | 21 of 30 | 0 | 36 s | 18.4 / 19.5 GB | 1,130 tok/s | 39 tok/s |
| Ornith 1.5 9B 4-bit (shipped, 16 and 24 GB) | 0.8.8 | 15 of 30 | 10 | 138 s | 5.5 / 7.2 GB | 797 tok/s | 25 tok/s |
| Ornith 1.5 9B 4-bit | 0.8.3 | 8 of 20 | 7 | | 5.5 / 7.0 GB | not run | |

Speed: prompts of about 9K to 10K tokens, two or four per model, each run after four minutes of rest on mains power
(oQ3e on 0.8.8: one run of two prompts, without that rest). The median per task is not a clean speed comparison: round 1
of the Inkling and Qwen4 models ran on battery and throttled.

## Reading the answers

- **The Inkling builds are equal within noise.** One or two tasks in thirty decide nothing. oQ2h addressed the reply
  to the property manager to "Frau Beispiel", the user herself, in two of three drafts, and added one sum wrongly.
- **The automatic grade is strict with Qwen4 by three answers** that named the excluded amounts as excluded. Its real
  faults are worse than its count: Chinese characters in two German answers, one ID-card fee invented without a web
  search, and one draft addressed to a different property manager from another mail. Effort `high` was not tried.
- **All models skipped the web search** in the task that asks for it; the policy itself answers most of the question.
- **Ornith fails on tasks with several documents**, on both runtimes. Part of it is Pippa's `read_document`, below.

## Two faults in Pippa's tools

- `read_document` with `query` matches the whole phrase literally (`PippaMCPTurn.swift`, `contains`). In the three main
  rounds every one of the 53 calls with a query came back without text, 50 of them from Ornith, which then took the PDFs
  for scans without text and kept trying.
- `front_read` returns a mail's `messageID`, and models pass it to `mail_draft` as `reply_to`, which refuses it. The
  second attempt usually works.

## Limits

Ten tasks, three rounds, one Mac, invented data. Nothing here ran on a 16 or 24 GB Mac: whether oQ2h fits beside
other apps on 24 GB is open. The runtime was built by CI run 50901873308 with all five native kernel packages.
