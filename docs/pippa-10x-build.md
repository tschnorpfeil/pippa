# Building a part of Pippa 2

The working rules for everyone who builds a stream of [pippa-10x.md](pippa-10x.md). They come from the first wave, in
which every stream reported green checks and every independent review still found a blocker.

## Before you build

Read [pippa-10x.md](pippa-10x.md): your stream, "What does not change" and "Design direction" bind you. Then `CLAUDE.md`,
`CONTRIBUTING.md` and the parts of [development.md](development.md) you touch.

## What the first wave taught

- **Ask what happens to the person's data**, not only whether the feature works: another file encoding, a change they made
  in between, a restart, a second window, a closed page, a stopped answer.
- **Allow lists, not deny lists.** A list of dangerous words or apps is never complete.
- **When in doubt, do less and say so.** A cell kept as text beats a wrong number. No suggestion beats a poor one.
- **A check that never failed proves nothing.** Break the behaviour once and see the check turn red. Test through the real
  view or model, not only through a helper.
- **A filter can leak.** If the AI or a page can tell from the result what was removed, it learned something.
- **Look at the picture.** Empty, one, many, too long, German, light, dark, 640 pt and 1800 pt.

## Seams you can use

- Side panel: `SidePanelModel.shared.show(.details | .artifact(id) | .browser)`; artifacts: `ArtifactRegistry.shared.register(PanelArtifact(…))`.
- Motion: `Theme.arrive`, `leave`, `move`, `press`, `stream`. Nothing else.
- Snapshots: `Snapshots+<Area>.swift` and one line in `Snapshots.areas`. Limit a run with `PIPPA_SNAPSHOT_ONLY=<area>`.
- Strings: the table of your area (`Answers`, `Artifacts`, `Browser`, `Composer`, `Today`, …), English and German.
- Documents and tables: `DocumentExport`, `DocumentTable` in `PippaCore/Documents/`.
- Short helper texts on the device: `LocalReflexModel` (Apple's model; every use has a fallback without it).

## Commands

```sh
swift build --package-path app -j 3                      # other builds run on this Mac
app/.build/debug/PippaChecks                              # about 3 minutes
swift run --package-path app PiRPCChecks
scripts/while-away.sh app/.build/debug/Pippa --check-approvals   # checks inside the app
python3 scripts/check-strings.py
node --experimental-strip-types --test $(ls runtime/pippa-tools/*.test.mjs | grep -v /real-pi-)
PIPPA_SNAPSHOT_ONLY=<area> scripts/while-away.sh app/.build/debug/Pippa --snapshot <folder outside the repo>
```

**Someone uses this Mac.** Every run of `Pippa` itself (`--check…`, `--snapshot…`) and every script that opens a window goes
through `scripts/while-away.sh`. It runs only while the screen is locked or nobody has touched mouse and keyboard for two
minutes, and ends the run when someone comes back, both with exit 75. That is "not run", never "passed": name it in the report, commit, and stop. Do not wait in a loop and do not work
around it. Building, `PippaChecks`, `PiRPCChecks`, the strings check and the Node tests open no window and always run, with
`nice -n 15` in front.

A locked and an unlocked screen are not the same to macOS and SwiftUI: an unlocked one draws, and joins changes that a locked
one shows one by one. Before a merge into main, `--check-approvals` passes once each way.

Every `--check…` and `--snapshot…` run and `PippaChecks` starts in an empty home folder of its own (`CheckHome`), so it never
reads or changes the person's Pippa. Settings are `Pippa.defaults` in the app and `CheckHome.defaults(_:)` in a check, never
`UserDefaults.standard` or a suite name. No tool reaches the person's real home folder in such a run (`CheckHome.personsFolders`). The Keychain is not part of that: a check uses a stand-in or a service of its own and
deletes it afterwards. A program that lacks `CheckHome` is run with `CFFIXED_USER_HOME=<temporary folder>`.

`PIPPA_SNAPSHOT_LIVE=1` draws real glass and needs an unlocked screen: only the orchestrator runs it, at a time agreed with the
person. Look at the pictures with your image reader; never judge a layout from code.

## Limits

- English everywhere in the repo, except the German string tables and German product content.
- Stay in your files. In someone else's file, change a few lines and name them in the report. No new dependency.
- Made-up data only. No mail, no real calendar, no files, accounts or online AI of the person, no `Pippa --ask`.
- Nothing outside your worktree and temporary folders. No push, no pull request, no subagents.
- Others build and check on this Mac at the same time. End a process only by its PID and only when it belongs to your
  worktree, never with `pkill -f`. Trust a result only when its build ended with "Build complete!".
- Commit on your worktree's branch in sensible steps, each message ending with a `Co-Authored-By` line for your model.

## Report

At most 300 words: branch and final SHA; what a person can do now that they could not do before; decisions you took;
the gate's result per command; what you did not check; the paths of the five most telling pictures.
