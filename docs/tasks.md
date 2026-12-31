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
| `TaskGate+Browser`, `BrowserSteps+Task` | The browser in a run: a step on a page that waits for its yes, and how it is done after it. |
| `TaskMessages` | What Pi is told at the start of each turn. |
| `TaskRecovery` | After an interruption, asks the run journal what happened. |
| `TaskEngine` (app) | Takes the next run, gives it a Pi process and a tool server of its own for one turn, writes down where it stands. |
| `PippaMCPTasks` | The `tasks` tool of the chat: `start`, `list`, `change`, `pause`, `resume`, `stop`, `delete`. |
| `TaskTrigger`, `TaskWatch`, `TaskWhen` | What starts a task by itself, where that stands, and the exact forms `tasks` takes for a time or a source. |
| `TaskPrepared` | What Swift does without an AI: the overviews, letters in a folder, what is new, a question that comes back. |
| `TaskMigration` | Takes over the routines of Pippa 1.8 and older, once. |

A **task** is the goal in the person's words, how one can tell it is done, whether it may change things, its AI, and
what starts it, if not the person. An automation is no other thing: it is a task with a trigger. A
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

## Triggers

A trigger is a time, or a source to read again: any tool that only reads with fixed arguments, a folder or file, a public web page, or
another task that came to its end. There is no list of supported sources: every reader puts its entries under `data`, and
`TaskReading` finds them there. A reader added later is a source without further code.

`TaskWatch` keeps a fingerprint of each entry. New is what has an unknown name, or says something else than before. The first reading
only says what is there. These are not news: a day that slides into a calendar window, a series that moves on, an entry that
only moved up in a list that was cut, a mail that was read, and what the task itself made. An appointment that is gone from a day still in view is
news. What is new and the run it starts are saved in one transaction, so a crash neither loses an event nor counts it twice. News that come
before the run had its turn join it.

After sleep only the newest missed time counts. A source that cannot be read is tried again ever later, and the page says so.
When its end has come without any event, the task says that once. A pause makes nothing up.

Pi gets what is new as the answer of `task_news`, marked as untrusted, never as a message.

**Waiting in a run.** With `task_wait` a run waits for an answer, a file or a time in the middle of its work. The first call shows what is there
now; the second begins the wait, and exactly what was shown is what later readings are compared with. So nothing falls into the gap between
looking and waiting. The turn ends, Swift watches, and the same session goes on. A page can be watched only if its address stands in the
task, because an address could carry data out.

**Without an AI.** A task that prepares something (`TaskPrepared`) is done by Swift and stands in For You → Today. "Tell me when …" without
more to do needs no AI. The question behind such an item is fixed text, so nothing that was read becomes an instruction.

## What must hold

**Never more than the chat.** The action classes and cards are the chat's (`PippaActionClasses`). A run has fewer tools:
no other apps, the browser only in work the person started once, no writing to the memory, no tasks of its own. A task that only reads does not get the tools that change
something. No run opens a macOS permission prompt.

**A yes counts for what was shown.** A call that needs a yes becomes a question of the run, and the turn ends. The store
keeps the call's arguments and a digest of its card. After the yes Pippa makes exactly this call herself, not the model.
If the card would now say something else, for example because the draft was changed, the old yes is worth nothing and the
new card is shown. The shell and the web ask through Pi, with the chat's cards and the chat's scope: a yes to one command is
worth one command, a yes to searching holds for this task.

**A page is read again after the yes.** A step in the browser is kept as what its card named: the address, and each
element with its role, name, target and form, never a ref (`BrowserPlan`). After the yes Pippa takes the page as it is, or
loads its address again if the tab is gone, and does the step only if all of it is there exactly once and the other fields
hold what they held. Otherwise the yes is over and the AI has to ask anew. Each yes is worth one step; the same step later
asks again. An address that acts is never loaded again by itself. What a page wants to open elsewhere, by a redirect or in a window, is stopped and
asked about.

**Each task has its own tab** (`TaskTab`) in the chat's pool, with its own turns and yeses. It stays while the task runs or
waits, at most two at a time; a third waits for room. It never opens the panel by itself. Stop closes it at once. A task's
pages save no files, fill in nothing from the Vault and know no yes for a whole site.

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
a yes on a card that shows the whole goal, and so does stopping one. A repeating task that may change things and a
web page to be watched need one in any case. Deleting always asks. After the first message of a run, which is
the goal, Pi gets only Pippa's own notes on what happened. They may quote the answer of a tool, so an address in them is not
one the person gave, and the web tools ask before reading it.

**What the AI on this Mac wrote stays here.** Its result may rest on chats, which never go to an online AI. So an online AI
neither gets it through `tasks` nor goes on with it as the next task, and a task that holds something from a chat it does
not see at all (`PippaTask.chats`, `TaskRun.chats`). An address is asked only after the yes that shows the whole of it.

## Notices

Questions and results count beside **For You** and show once on the closed island, all in one line. During a Focus, behind
the lock screen and in the quiet hours they wait. At a time the person chose they come in the quiet hours too. They do not
count against the two suggestions a day, because the person ordered them. A task can also be told to stay silent.

## Checks

`PIPPA_TASK_CHECKS=1 app/.build/debug/PippaChecks` checks store, gate and messages. `scripts/check-tasks.mjs` runs the
real engine, the real Pi and the real tools with a scripted model and an invented calendar. It kills the process before,
during and after a step, restarts it, stops it, asks twice, changes a card after the yes and takes the AI away. For triggers it kills the process around the moment an event becomes a run, lets a time
pass while Pippa is closed, takes a folder away and brings it back, and lets a run wait across a restart. A real model
is only needed to see whether it understands a request, not whether these promises hold.
