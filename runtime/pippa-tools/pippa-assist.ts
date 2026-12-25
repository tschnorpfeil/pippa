/**
 * Small helps around Pi's tool loop and a quiet safety net. No permissions: Pi runs every tool without asking; the
 * shell's limits are in shell.ts. Loaded by Pippa next to its file tools:
 *
 *   pi --mode rpc --extension …/pippa-tools.ts --extension …/pippa-assist.ts
 *
 * - Loop brake: small models repeat the very same call (K2 sent the same failing reminder_add 20 times, read one file
 *   200 times, added the same reminder four times). Per answer an identical call that already failed twice, an
 *   identical change already running, completed or dispatched with an uncertain outcome, or any identical call run
 *   four times is stopped; after three stops the answer ends (session entry `pippa-loop-stop`, so Pippa can tell it
 *   apart from the person's Stop). Execution events also cover unknown tools, invalid arguments and blocked calls,
 *   which skip Pi's tool hooks.
 * - Tool names: small models put a prefix they saw on other tools in front of a real name (Ornith 1.5 9B called
 *   `web_fetch_content` four times for `fetch_content`, earlier `mcp__pippa__ask` and `mcp__pippa__list_folder`). Pi
 *   answers an unknown name with "Tool … not found" before any hook runs, and the model rarely guesses the fix. At
 *   `message_end`, before Pi runs the calls, a name that matches exactly one active tool after dropping such a prefix
 *   (or adding `mcp__pippa__`) is renamed; everything else stays as the model sent it.
 * - Call budget: after `MAX_CALLS` tool calls in one answer every further call is stopped (Qwen3.5 9B once made 48
 *   calls in 4 minutes); the measured tasks needed at most 14. Calls a `codemode` script makes (`parentToolCallId`)
 *   have their own bound, `MAX_SCRIPT_CALLS` per answer, and do not use up the answer's budget; the loop brake holds
 *   for them as for the model's own calls.
 * - File search results: `search_files` results become a session entry `pippa-search-result`, so Pippa shows the
 *   files found from the tool's output, never from the model's prose. Files that `list_folder` listed or `bash`
 *   printed as full paths become `pippa-listed-files`.
 * - Today's date: each new message starts with "[2026-10-09, Friday]". The system prompt has no date so it stays the
 *   same (prompt cache). The line is saved with the message, so earlier turns never change.
 * - Safety net, without asking: before `edit` or `write` changes an existing file, a copy goes to Pippa's backup
 *   folder (APFS clone, free on the same disk) and the tool result says where; copies older than `BACKUP_DAYS` go.
 * - Undo: every change the app can take back (an old version kept, a new file, a new folder, a move, the Trash) becomes a session
 *   entry `pippa-change` with the tool that made it; the app adds them to the answer's run journal, so Undo for the
 *   whole answer takes them back.
 */
import { constants, statSync } from "node:fs";
import { execFile } from "node:child_process";
import { copyFile, link, mkdir, readdir, rm, stat, utimes } from "node:fs/promises";
import { randomUUID } from "node:crypto";
import { promisify } from "node:util";
import { basename, join, dirname } from "node:path";
import { homedir } from "node:os";
import { resolvePath } from "./files.ts";

type ExtensionAPI = any;

const NATIVE_CHANGES = new Set(["mcp__pippa__calendar_add", "mcp__pippa__reminder_add", "mcp__pippa__mail_draft", "mcp__pippa__mail_move",
	"mcp__pippa__calendar_update", "mcp__pippa__reminder_update", "mcp__pippa__prepare_files", "mcp__pippa__save_document",
	// Sends one saved draft after the person's click (PippaMCPMailSend.swift): a change like the others for the loop brake.
	"mcp__pippa__mail_send"]);
/** Tools that change something: successful or uncertain changes are not repeated in one answer. */
const CHANGES = new Set(["write", "edit", "move_files", ...NATIVE_CHANGES]);
/**
 * Steps in an ordinary Mac app. Repeating one can be right (a "+" pressed three times, a list scrolled on), so a step that
 * worked is no duplicate; one with an unclear outcome is never repeated. They have a budget of their own: filling in a
 * table of twelve cells takes 13 to 25 of them, and a question about files still has its own calls left.
 */
export const APP_USE = "mcp__pippa__app_use";
export const APP_CALLS = 60;
const APP_REPEATS = 12;

/** Tool calls per answer before Pi is told to answer with what it has (docs/archive/measurements/model-compare). */
export const MAX_CALLS = 20;
/** Budget passed via `PIPPA_MAX_CALLS` for verified online routes with Mac access (`PiSession.LaunchRoute`). */
export const EXTENDED_MAX_CALLS = 80;

/** Budget for one answer: a valid route-provided `PIPPA_MAX_CALLS` (integer, 20..200) wins, otherwise `MAX_CALLS`. */
export function callBudget(env: NodeJS.ProcessEnv = process.env): number {
	const raw = env.PIPPA_MAX_CALLS?.trim();
	if (raw && /^\d+$/.test(raw)) {
		const set = Number(raw);
		if (set >= MAX_CALLS && set <= 200) return set;
	}
	return MAX_CALLS;
}

/** Calls from `codemode` scripts per answer. Paging through a few hundred mails takes 10 to 30 calls (pages of 20
 * to 50) plus one read per mail that needs a closer look; 200 leaves room for that and still ends a runaway loop well
 * before it floods an app with requests. */
export const MAX_SCRIPT_CALLS = 200;

/** A script's calls over their bound: the reason the script's `await tools.…` rejects with. */
export function overScriptBudget(calls: number, limit = MAX_SCRIPT_CALLS): string | undefined {
	if (calls <= limit) return undefined;
	return `Stopped: scripts already made ${limit} tool calls in this answer. Do not call more tools from scripts. Return what the script has so far, and answer the user with it; say in one short sentence what is left.`;
}

/** Prefixes a model may put in front of a real tool name. */
const NAME_PREFIXES = ["functions.", "mcp__pippa__", "pippa__", "pippa_", "web_"];

/** The active tool a mistyped name means, or `undefined`: the name is fine, or there is no single match. */
export function repairedToolName(name: unknown, active: readonly string[]): string | undefined {
	if (typeof name !== "string" || !name || active.includes(name)) return undefined;
	// Every name on the way counts: `functions.web_search` means `web_search`, even though `web_` is a prefix too.
	const candidates = new Set<string>();
	for (let bare = name, changed = true; changed;) {
		candidates.add(bare).add(`mcp__pippa__${bare}`);
		changed = false;
		for (const prefix of NAME_PREFIXES) if (bare.startsWith(prefix) && bare.length > prefix.length) { bare = bare.slice(prefix.length); changed = true; break; }
	}
	const matches = [...candidates].filter((candidate) => active.includes(candidate));
	return matches.length === 1 ? matches[0] : undefined;
}

/** The assistant message with repaired tool names (`repairedToolName`), or `undefined` when nothing changes. */
export function withRepairedToolNames(message: any, active: readonly string[]): any {
	if (message?.role !== "assistant" || !Array.isArray(message.content)) return undefined;
	let changed = false;
	const content = message.content.map((part: any) => {
		if (part?.type !== "toolCall") return part;
		const name = repairedToolName(part.name, active);
		if (!name) return part;
		changed = true;
		return { ...part, name };
	});
	return changed ? { ...message, content } : undefined;
}

/** Over budget: the reason Pi gets instead of the call. */
export function overBudget(calls: number, limit = MAX_CALLS): string | undefined {
	if (calls <= limit) return undefined;
	return `Stopped: you already used ${limit} tool calls for this answer. Do not call any more tools. Answer the user now with what you found, and say in one short sentence what you could not check.`;
}

/** Over the budget for steps in other apps: the person sees why in the chat, with Continue (ChatModel+AppUse.swift). */
export function overAppBudget(calls: number): string | undefined {
	if (calls <= APP_CALLS) return undefined;
	return `Stopped: you already used ${APP_CALLS} app_use calls for this answer. Do not call app_use again. Tell the person in one or two short sentences what is done and what is left; they can press Continue.`;
}

export interface LoopCount { runs: number; failures: number; successes: number; uncertain: number }

// These statuses are emitted before any effect by PippaMCPWrite.swift / PippaMCPEgress.swift. Unknown/new statuses fail closed.
const NATIVE_NO_EFFECT = new Set(["invalid_arguments", "cancelled", "needs_access", "denied", "unavailable", "failed",
	"not_dispatched", "not_checked", "busy", "nothing_selected", "no_message_id", "not_found", "ambiguous", "search_incomplete", "not_created",
	"stale_ref", "needs_calendar", "reply_needs_mail", "stays_on_mac",
	// app_use (PippaMCPAppUse.swift): the person uses the app themselves.
	"paused",
	// mail_move (PippaMCPMailMove.swift): refused before anything moved, or read back and nothing moved.
	"plan_required", "stale_plan", "cross_account", "not_inbox", "unknown_folder", "ambiguous_folder", "target_not_allowed", "same_folder",
	"folders_incomplete", "not_moved", "move_running",
	// mail_send (PippaMCPMailSend.swift): refused before the send event, or the draft changed after the card.
	"unknown_draft", "already_sent", "draft_gone", "no_sender", "no_recipient", "empty_body", "draft_changed", "not_sent",
	// calendar_update / reminder_update (PippaMCPCalendarUpdate.swift): refused before saving.
	"has_attendees", "recurring", "read_only", "changed",
	// The class gate (PippaMCPActionClass.swift): no class, or the person said no on the card.
	"blocked", "declined"]);

/** A tool result's text parts, joined, and parsed once as JSON when they are JSON (`ok`). */
export interface ResultText { text: string; ok: boolean; json?: any }

export function resultText(content: any[] | undefined): ResultText {
	const text = (content ?? []).filter((p) => p?.type === "text").map((p) => String(p.text ?? "")).join("\n");
	try { return { text, ok: true, json: JSON.parse(text) }; } catch { return { text, ok: false }; }
}

/** Only Pippa's top-level native write result establishes an effect. A lost/malformed reply proves neither outcome. */
function nativeChangeOutcome(tool: string, parsed: ResultText, isError: boolean, step = false): "success" | "failure" | "uncertain" | undefined {
	if (!NATIVE_CHANGES.has(tool) && !step) return undefined;
	// No structured confirmation: a transport error may arrive after the native app changed.
	if (!parsed.ok) return "uncertain";
	const result = parsed.json;
	if (result?.state === "unclear" || result?.status === "unclear" || result?.state === "dispatched" || result?.status === "dispatched") return "uncertain";
	if (result && Object.hasOwn(result, "dispatched") && typeof result.dispatched !== "boolean") return "uncertain";
	if (result?.done === true && !isError) return "success";
	if (result?.done === false && result.dispatched !== true && NATIVE_NO_EFFECT.has(result.status)) return "failure";
	return "uncertain";
}

/** `move_files` names a list by its file: written anew it is another call, so it counts with its size and time. */
export function countedInput(tool: string, input: any, cwd = process.cwd()): unknown {
	if (tool !== "move_files" || typeof input?.list !== "string") return input;
	try {
		const { size, mtimeMs } = statSync(resolvePath(input.list, cwd));
		return { ...input, list: [input.list, size, mtimeMs] };
	} catch { return input; }
}

/**
 * Loop brake for one answer: `undefined` lets the call run (and counts it), otherwise the reason Pi gets instead.
 * Identical means same tool and same arguments.
 */
export function loopBrake(counts: Map<string, LoopCount>, keys: Map<string, string>,
	toolCallId: string, tool: string, input: unknown, changes = false): string | undefined {
	const app = tool === APP_USE;
	let key: string;
	// JSON object order has no meaning: a model can reorder fields (including nested ones) on its next attempt.
	try {
		key = `${tool} ${JSON.stringify(input ?? {}, (_key, value) =>
			value && typeof value === "object" && !Array.isArray(value)
				? Object.fromEntries(Object.keys(value).sort().map((name) => [name, value[name]])) : value)}`;
	} catch { return undefined; }
	const count = counts.get(key) ?? { runs: 0, failures: 0, successes: 0, uncertain: 0 };
	if ((changes || app) && count.uncertain >= 1) {
		return `Stopped: this exact '${tool}' call has an unclear outcome; the native app may already have changed. Repeating it could make a duplicate. Check the native app before trying again; do not repeat this action in this answer or claim it succeeded.`;
	}
	if (changes && count.successes >= 1) {
		return `Stopped: this exact '${tool}' call already worked in this answer; doing it again would make a duplicate. It is done. Do not call it again; tell the user in one short sentence what was done.`;
	}
	if (changes && count.runs > count.failures + count.successes + count.uncertain) {
		return `Stopped: this exact '${tool}' call is already running; doing it again could make a duplicate. Wait for its result before deciding what to do next.`;
	}
	if (count.failures >= 2) {
		return `Stopped: this exact '${tool}' call already failed ${count.failures} times in this answer. Do not repeat it. Change the arguments (read the error), take another way, or tell the user in one short sentence what did not work.`;
	}
	if (count.runs >= (app ? APP_REPEATS : 4)) {
		return `Stopped: you already ran this exact '${tool}' call ${count.runs} times in this answer; the result will not change. Use what you already have and answer the user now.`;
	}
	count.runs++;
	counts.set(key, count);
	keys.set(toolCallId, key);
	return undefined;
}

/** File locations from a search result, never inferred from the model's prose. */
export function searchFiles(content: any[], parsed: ResultText = resultText(content)): string[] {
	const result = parsed.json;
	if (parsed.ok && result !== null && result !== undefined) {
		return Array.isArray(result.files) ? result.files.map((f: any) => f?.path).filter((p: any) => typeof p === "string" && p.startsWith("/")) : [];
	}
	return parsed.text.split(/[\n\0]/).filter((p) => p.startsWith("/") && !/[\r\t]/.test(p));
}

/** Files a folder listing or a shell command showed: `list_folder`'s file entries, otherwise full paths on their own
 * line. Folders stay out. */
export function listedFiles(tool: string, content: any[], command = "", parsed: ResultText = resultText(content)): string[] {
	const text = parsed.text;
	if (tool === "list_folder") {
		const entries = parsed.ok ? parsed.json?.entries : undefined;
		return Array.isArray(entries) ? entries.filter((e: any) => e?.kind === "file" && typeof e?.path === "string").map((e: any) => e.path) : [];
	}
	// `ls /folder` or `ls ~/folder` (no long format): plain names below that folder.
	const ls = command.match(/^\s*ls((?:\s+-[A-Za-z1]+)*)\s+(["']?)((?:\/|~\/)[^"'|;&<>`$]*?)\2\s*$/);
	if (tool === "bash" && ls && !/l/.test(ls[1])) {
		const folder = ls[3].replace(/^~(?=\/)/, homedir()).replace(/\/$/, "");
		return text.split("\n").map((l) => l.trim()).filter((l) => l && !l.includes("/") && !l.endsWith(":")).map((l) => `${folder}/${l}`);
	}
	if (tool === "bash") return text.split(/[\n\0]/).map((l) => l.trim()).filter((l) => l.startsWith("/") && !l.endsWith("/") && !/[\r\t]/.test(l));
	return [];
}

/** "[2026-10-09, Friday]": today in the Mac's time zone, in no particular language. */
export function todayLine(now: Date): string {
	const pad = (n: number) => String(n).padStart(2, "0");
	const weekday = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][now.getDay()];
	return `[${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}, ${weekday}]`;
}

/** The message with today's date in front; a skill button (`/skill:name text`) keeps its command first. */
export function withToday(text: string, line: string): string {
	if (!text.startsWith("/")) return `${line}\n${text}`;
	if (!text.startsWith("/skill:")) return text;
	const space = text.indexOf(" ");
	return space === -1 ? `${text} ${line}` : `${text.slice(0, space)} ${line}\n${text.slice(space + 1)}`;
}

export const BACKUP_DAYS = 30;
/** Larger files are not copied (a clone is free on APFS, a real copy of a huge file is not). */
const BACKUP_MAX_BYTES = 1024 ** 3;

/** Where old versions go: `PIPPA_BACKUP_DIR`, else `Backups` next to Pippa's memory file; none in trial runs. */
export function backupDirectory(env: Record<string, string | undefined> = process.env): string | undefined {
	if (env.PIPPA_BACKUP_DIR) return env.PIPPA_BACKUP_DIR;
	return env.PIPPA_MEMORY_FILE ? join(dirname(env.PIPPA_MEMORY_FILE), "Backups") : undefined;
}

/** Copies an existing file into `directory` before it changes; the copy's path, or `undefined` (new file, folder, too big). */
export async function backUp(file: string, directory: string, now = new Date(), validate?: () => void): Promise<string | undefined> {
	let info;
	try { info = await stat(file); } catch { return undefined; }
	if (!info.isFile() || info.size > BACKUP_MAX_BYTES) return undefined;
	const pad = (n: number) => String(n).padStart(2, "0");
	const stamp = `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())} ${pad(now.getHours())}.${pad(now.getMinutes())}.${pad(now.getSeconds())}`;
	await mkdir(directory, { recursive: true });
	validate?.();
	// Cloned first under a name of its own, then linked to the dated one, which never replaces an older copy. On macOS
	// `cp -p` keeps Finder tags and other extended attributes (Node's copyFile drops them); `-c` clones on APFS.
	const temporary = join(directory, `.part-${randomUUID()}`);
	try {
		if (process.platform === "darwin") await promisify(execFile)("/bin/cp", ["-c", "-p", file, temporary], { timeout: 120_000 });
		else await copyFile(file, temporary, constants.COPYFILE_FICLONE | constants.COPYFILE_EXCL);
		// The copy keeps the file's own dates; the age that counts for pruning is the copy's.
		await utimes(temporary, now, now);
		for (let n = 1; n < 100; n++) {
			const copy = join(directory, `${stamp}${n > 1 ? ` (${n})` : ""} ${basename(file)}`);
			try {
				validate?.();
				await link(temporary, copy);
				return copy;
			}
			catch (error: any) { if (error?.code !== "EEXIST") throw error; }
		}
		throw new Error(`Could not create backup for ${file}: all backup slots for ${stamp} are taken.`);
	} finally {
		await rm(temporary, { force: true });
	}
}

/** Removes copies older than `days` (by the time they were made, set in `backUp`). */
export async function pruneBackups(directory: string, days = BACKUP_DAYS, now = Date.now()): Promise<void> {
	let names: string[];
	try { names = await readdir(directory); } catch { return; }
	for (const name of names) {
		const path = join(directory, name);
		try { if (now - (await stat(path)).mtimeMs > days * 86_400_000) await rm(path, { force: true }); } catch { /* next one */ }
	}
}

/** One change Pippa can take back (app: Executor.recordFileChanges). `restore`: copy `copy` back over `file`;
 * `create`: the file is new, undo moves it to the Trash; `folder`: the folder is new, undo removes it once it is empty;
 * `move`/`trash`: put `to` back at `from`. `external`: a shell
 * command the person allowed online; it gets a row, but nothing to take back (`unclear` when it failed or was stopped). */
export type Change =
	| { kind: "restore"; file: string; copy: string; sha256?: string }
	| { kind: "external"; label: string; unclear?: true }
	| { kind: "create"; file: string; sha256?: string }
	| { kind: "folder"; file: string }
	| { kind: "move" | "trash"; from: string; to: string };

/** What a finished tool call changed, from its own result (never from the model's text). */
export function changesOf(tool: string, details: any, isError: boolean): Change[] {
	const before = details?.pippaBefore;
	if (tool === "bash") {
		// A failed or interrupted command can already have overwritten files. Keep copies made before a write attempt.
		const kept: Change[] = Array.isArray(details?.pippaKept)
			? details.pippaKept.filter((k: any) => typeof k?.file === "string" && typeof k?.copy === "string")
				.map((k: any) => ({ kind: "restore", file: k.file, copy: k.copy }))
			: [];
		// A command the person allowed online (shell.ts): an `external` row, named by the command, without its output.
		const command = details?.pippaOnline?.command;
		const failed = isError || details?.pippaOnline?.failed === true;
		const online: Change[] = typeof command === "string" && command.trim()
			? [{ kind: "external", label: command.replace(/\s+/g, " ").trim().slice(0, 200), ...(failed ? { unclear: true } : {}) }] : [];
		return [...kept, ...online];
	}
	if ((tool === "edit" || tool === "write") && before?.copy) {
		return [{ kind: "restore", file: before.file, copy: before.copy, ...(before.after ? { sha256: before.after } : {}) }];
	}
	if (isError) return [];
	if ((tool === "edit" || tool === "write") && before) {
		return before.created ? [{ kind: "create", file: before.file, ...(before.after ? { sha256: before.after } : {}) }] : [];
	}
	if (tool === "move_files") {
		const moved: any[] = Array.isArray(details?.moved) ? details.moved : details?.from && details?.to ? [details] : [];
		// New folders first: undo goes backwards and comes to them when what moved there is back.
		const created: any[] = Array.isArray(details?.created) ? details.created : [];
		// The Trash: undo needs the place inside it; without one there is nothing to take back.
		return [...created.filter((file) => typeof file === "string").map((file): Change => ({ kind: "folder", file })),
			...moved.filter((m) => typeof m?.from === "string" && typeof m?.to === "string")
				.map((m): Change => ({ kind: m.trash === true ? "trash" : "move", from: m.from, to: m.to }))];
	}
	return [];
}

export default function (pi: ExtensionAPI) {
	const backups = backupDirectory();
	if (backups) void pruneBackups(backups);
	const counts = new Map<string, LoopCount>();
	const keys = new Map<string, string>();
	// Pi validates before tool_call and skips tool_result for blocked/invalid calls. Execution events bracket all
	// attempts, including those failures. Keep only starts that have not reached our tool_call handler.
	const unhandled = new Map<string, { toolName: string; input: unknown; toolCallId: string; parentToolCallId?: string }>();
	let stops = 0;
	const stoppedScripts = new Set<string>();
	let calls = 0;
	let scriptCalls = 0;
	let appCalls = 0;
	/** Calls of app_use that act: a look changes nothing, whatever becomes of its reply. */
	const steps = new Set<string>();
	const searchCalls = new Set<string>();
	const found = new Set<string>();
	const commands = new Map<string, string>();
	let searched = false;
	let truncated = false;
	const reset = () => { counts.clear(); keys.clear(); unhandled.clear(); commands.clear(); stops = 0; stoppedScripts.clear(); calls = 0; scriptCalls = 0; appCalls = 0; steps.clear(); searchCalls.clear(); found.clear(); searched = false; truncated = false; };
	const recordStop = (tool: string, ctx: any) => {
		if (++stops === 3) {
			pi.appendEntry("pippa-loop-stop", { v: 1, tool, searched, files: [...found].slice(0, 200), truncated: truncated || found.size > 200 });
			ctx?.abort?.();
		}
	};
	const attempt = (event: any, ctx: any) => {
		// A script's own calls: their bound tells the script, not the model, and does not end the answer by itself.
		if (event.parentToolCallId) {
			const over = overScriptBudget(++scriptCalls);
			if (over) return over;
		}
		const app = event.toolName === APP_USE;
		if (app && event.input?.action === "act") steps.add(event.toolCallId);
		const overApp = app ? overAppBudget(++appCalls) : undefined;
		// Once per answer: the chat says why she stopped and offers Continue.
		if (app && appCalls === APP_CALLS + 1) pi.appendEntry("pippa-loop-stop", { v: 1, tool: event.toolName, steps: APP_CALLS });
		const reason = overApp ?? (app || event.parentToolCallId ? undefined : overBudget(++calls, callBudget()))
			?? loopBrake(counts, keys, event.toolCallId, event.toolName, countedInput(event.toolName, event.input, ctx?.cwd), CHANGES.has(event.toolName));
		// One script counts once toward ending the answer: it may batch many items and stop several of them at once.
		if (reason && !(event.parentToolCallId && stoppedScripts.has(event.parentToolCallId))) {
			if (event.parentToolCallId) stoppedScripts.add(event.parentToolCallId);
			recordStop(event.toolName, ctx);
		}
		return reason;
	};
	const outcome = (id: string, isError: boolean, native?: "success" | "failure" | "uncertain") => {
		const key = keys.get(id);
		keys.delete(id);
		const count = key ? counts.get(key) : undefined;
		if (count) { if (native === "uncertain") count.uncertain++; else if (native === "failure" || isError) count.failures++; else count.successes++; }
	};
	// Only a new message; a message sent while Pi is still working (steering) is shown back as typed. The date goes in
	// once per session and again when the calendar day changes, not on every turn.
	let dateSent: string | undefined;
	pi.on("session_start", async () => { dateSent = undefined; });
	pi.on("input", async (event: any) => {
		if (event?.streamingBehavior || typeof event?.text !== "string") return { action: "continue" };
		const line = todayLine(new Date());
		if (line === dateSent) return { action: "continue" };
		const transformed = withToday(event.text, line);
		// Non-skill slash commands (such as `/pippa-native-ready`) stay untouched and must not consume the day's header.
		if (transformed === event.text) return { action: "continue" };
		dateSent = line;
		return { action: "transform", text: transformed };
	});
	// Once per message of the person. Pi also ends and starts its loop inside one answer, after a rate limit or a
	// compaction (`agent_end`, `agent_start`); every limit here holds on through that.
	pi.on("before_agent_start", async (event: any) => { if (event?.messageType !== "custom") reset(); });
	// Pi replaces the finalized message in place before it runs the calls, so the renamed call runs and is saved.
	pi.on("message_end", (event: any) => {
		const message = withRepairedToolNames(event?.message, pi.getActiveTools?.() ?? []);
		return message ? { message } : undefined;
	});
	pi.on("tool_execution_start", (event: any) => {
		unhandled.set(event.toolCallId, { toolName: event.toolName, input: event.args, toolCallId: event.toolCallId,
			parentToolCallId: event.parentToolCallId });
	});
	pi.on("tool_execution_end", (event: any, ctx: any) => {
		const missed = unhandled.get(event.toolCallId);
		unhandled.delete(event.toolCallId);
		if (missed) attempt(missed, ctx);
		// tool_result already recorded executed calls; only rejected calls still have a key. Never count twice.
		// A call that never reached tool_call was rejected by Pi's validation; no native request was attempted.
		outcome(event.toolCallId, event.isError === true, missed ? undefined
			: nativeChangeOutcome(event.toolName, resultText(event.result?.content), event.isError === true, steps.delete(event.toolCallId)));
	});

	pi.on("tool_call", async (event: any, ctx: any) => {
		const tool: string = event.toolName;
		unhandled.delete(event.toolCallId);
		const loop = attempt(event, ctx);
		if (loop) return { block: true, reason: NATIVE_CHANGES.has(tool) || tool === APP_USE
			? JSON.stringify({ done: false, status: "not_dispatched", dispatched: false, tell: loop }) : loop };
		if (tool === "bash") commands.set(event.toolCallId, String(event.input?.command ?? ""));

		if (tool === "search_files" || (tool === "bash" && /(^|\s)mdfind\b/.test(String(event.input?.command ?? "")))) {
			searchCalls.add(event.toolCallId);
			searched = true;
		}
		return undefined;
	});

	pi.on("tool_result", async (event: any) => {
		const command = commands.get(event.toolCallId);
		commands.delete(event.toolCallId);
		const backup = event.details?.pippaBefore;
		// One parse of the result text for every reader below.
		const parsed = resultText(event.content);
		const searching = searchCalls.delete(event.toolCallId);
		const searchHits = searching ? searchFiles(event.content, parsed) : [];
		if (event.toolName === "search_files" && searching) {
			pi.appendEntry("pippa-search-result", { v: 1, files: searchHits.slice(0, 200) });
		}
		else if ((event.toolName === "list_folder" || event.toolName === "bash") && !event.isError) {
			const files = listedFiles(event.toolName, event.content, command, parsed).slice(0, 200);
			if (files.length) pi.appendEntry("pippa-listed-files", { v: 1, files });
		}
		if (searching) {
			// Failed or time-limited searches may still return useful partial locations.
			for (const path of searchHits) if (found.size < 201) found.add(path);
			// Plain mdfind results have no structured truncation flag.
			const result = parsed.ok ? parsed.json : undefined;
			truncated ||= result?.truncated === true || Number(result?.left_out) > 0;
		}
		outcome(event.toolCallId, event.isError === true, nativeChangeOutcome(event.toolName, parsed, event.isError === true, steps.has(event.toolCallId)));
		const changes = changesOf(event.toolName, event.details, event.isError === true);
		if (changes.length) pi.appendEntry("pippa-change", { v: 1, tool: event.toolName, changes });
		// Now Undo knows them (files.ts `noteMoves`).
		if (event.toolName === "move_files" && typeof event.details?.note === "string") await rm(event.details.note, { force: true });
		if (backup?.copy) {
			const note = `The previous version of ${basename(backup.file)} is kept locally.`;
			return { content: [...(event.content ?? []), { type: "text", text: note }] };
		}
		return undefined;
	});
}
