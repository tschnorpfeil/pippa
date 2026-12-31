# Tasks

A task is work the person asked Pippa to bring to an end apart from the chat. It runs in the background, survives a
crash, a restart and sleep, asks when it needs the person, and ends with a result. This page is the design as built.
What the person sees is in [What Pippa can do](what-pippa-can-do.md), what it means for their data in
[Privacy and permissions](privacy-and-permissions.md#tasks-in-the-background).

## The parts

| Part | Does |
|---|---|
| `TaskTypes`, `TaskStore` (`PippaCore/Tasks`) | The one truth: `Tasks/tasks.sqlite` holds tasks, runs and steps. The page, the island and Pi's `tasks` tool read and change the same records. |
| `TaskGate` | Stands before every tool that changes something, only in a run. |
| `TaskMessages` | What Pi is told at the start of each turn. |
| `TaskRecovery` | After an interruption, asks the run journal what happened. |
| `TaskEngine` (app) | Takes the next run, gives it a Pi process and a tool server of its own for one turn, writes down where it stands. |
| `PippaMCPTasks` | The `tasks` tool of the chat: `start`, `list`, `stop`, `delete`. |

A **task** is the goal in the person's words, how one can tell it is done, whether it may change things, and its AI. A
**run** is one time it is carried out. A **step** is one call in a run that changes something.

Nothing in Swift judges what a task is about or how to do it. That stays with Pi.

## A run

`queued` → `working` → `done`, with `waiting` (goes on by itself at a time) and `needsYou` (goes on after an answer) in
between. `stopped` is final.

Each turn starts a fresh Pi on the run's session and ends it afterwards, so a waiting task costs no memory and no model
call. Only `task_done` ends a run well; text alone does not, because a small model often stops talking before it is
done. Three turns without a finished step, or 40 turns without the person, become a question instead of a loop.

A run is claimed with a token. Whoever does not hold it can write nothing, so a turn that was stopped or taken over
cannot leave a late trace.

One run at a time uses the AI on this Mac, and the chat goes first: a new turn waits while the chat answers, a running one
waits before its next tool call. Two runs may use an online AI.

## What must hold

**Never more than the chat.** The action classes and cards are the chat's (`PippaActionClasses`). A run has fewer tools:
no browser, no other apps, no writing to the memory, no tasks of its own. A task that only reads does not get the tools that change
something. No run opens a macOS permission prompt.

**A yes counts for what was shown.** A call that needs a yes becomes a question of the run, and the turn ends. The store
keeps the call's arguments and a digest of its card. After the yes Pippa makes exactly this call herself, not the model.
If the card would now say something else, for example because the draft was changed, the old yes is worth nothing and the
new card is shown. The shell and the web ask through Pi, with the chat's cards and the chat's scope: a yes to one command is
worth one command, a yes to searching holds for this task.

**Nothing twice.** Each changing call of Pippa's own tools is written down before it runs and after it ended. The same tool with the same
arguments is made once per run. If Pippa ended in between, the step is unclear. Then, in this order:

1. The run journal knows, because its tools write a row before they touch anything, and the row names its step.
2. Pi is told which calls are unclear and looks with a tool that reads.
3. If Pi makes the same call again, the person decides.

Pi's file tools are not steps. Their changes stay on this Mac, are in the journal and can be undone; after an
interruption Pi is told to look before it goes on. A command that goes online needs a new yes each time.

**Its AI stays its AI.** A task keeps the AI it was made with. If that AI cannot be reached, the run waits and tries again
after one minute, later at most every hour. It never moves to another one. If the person took back its access, or it needs
a new sign-in, the run asks.

**Stop is final.** Writes are cancelled first, then the store says `stopped`, then Pi ends. A stopped run is never claimed
again.

**Words of others give no orders.** Once a conversation has read a mail, a file, a page or an app, a task made in it needs
a yes on a card that shows the whole goal, and so does stopping one. Deleting always asks. After the first message of a run, which is
the goal, Pi gets only Pippa's own notes on what happened. They may quote the answer of a tool, so an address in them is not
one the person gave, and the web tools ask before reading it.

## Notices

Questions and results count beside **For You** and show once on the closed island, all in one line. During a Focus, behind
the lock screen and in the quiet hours they wait. They do not count against the two suggestions a day, because the person
ordered them.

## Checks

`PIPPA_TASK_CHECKS=1 app/.build/debug/PippaChecks` checks store, gate and messages. `scripts/check-tasks.mjs` runs the
real engine, the real Pi and the real tools with a scripted model and an invented calendar. It kills the process before,
during and after a step, restarts it, stops it, asks twice, changes a card after the yes and takes the AI away. A real model
is only needed to see whether it understands a request, not whether these promises hold.
