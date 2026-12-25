/**
 * Pippa's file tools for Pi. Loaded by Pippa:
 *
 *   pi --mode rpc --extension runtime/pippa-tools/pippa-tools.ts --extension runtime/pippa-tools/pippa-assist.ts …
 *
 * - `search_files`: the person's own files by content, file name or folder name with Spotlight's index (search.mjs),
 *   anywhere in the home folder and iCloud Drive, read-only.
 * - `list_folder`: one folder, read-only (list-folder.ts).
 *   Both return facts (facts.mjs): at most 20 entries with name, full path, kind, size, full modification time and a
 *   Markdown file's front-matter `updated`; sorted, the newest file marked, the rest counted; JSON that always fits
 *   the result cap (budget.ts).
 * - `move_files`: rename or move one item (`from`, `to`; `to: "trash"` moves it to the macOS Trash), or sort many
 *   files into (new) subfolders in one call (`folder`, `groups: [{into, files}]`). Never overwrites, never deletes for
 *   good; every move can be undone (pippa-assist.ts `changesOf`).
 * - `read`: Pi's own read, with documents (PDF, Word, …) returned as text in the same call (document.ts). A document
 *   too long for one result comes back as notes on all of it, taken part by part by the model (digest.ts; notes kept
 *   in PIPPA_DIGEST_DIR, set by the app).
 * - `write` and `edit`: Pi's own, behind the same guard, with a copy of the old file first; the app shows what changed
 *   (from the copy and the file, not from the arguments) with Undo. The result says in one line whether a saved program
 *   holds; a long program that could not be saved waits in the working folder (written.ts).
 * - `ask`: one question to the person with 2-4 choices or their own words, as a card in the chat and on Pippa Island
 *   (ask.ts).
 * - `bash`: Pi's own shell tool, run inside a macOS sandbox (shell.ts): writing outside Pippa's working folder and the
 *   internet need the person's OK; app control stays blocked. Pi's direct RPC shell is refused (it would bypass it).
 *
 * With PIPPA_EGRESS=online (an online AI answers) only `ask` is registered and everything else is blocked (egress.ts).
 *
 * Pippa's own folder and Pi's sign-in folders stay closed to every tool here, on every route (protected.ts): a call
 * that names them is refused before it runs, `read`, `write` and `move_files` check again as they run, listings and
 * searches leave them out, and the shell's sandbox denies them.
 *
 * Two hooks keep what the model reads small (budget.ts): shorter parameter texts of Pi's built-in tools in every
 * provider request, and a cap on each tool result from the model's context window.
 */
import { constants } from "node:fs";
import { access, mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { basename, dirname } from "node:path";
import { isUtf8 } from "node:buffer";
import { createHash } from "node:crypto";
import { Type } from "@earendil-works/pi-ai";
import { createBashToolDefinition, createEditToolDefinition, createReadToolDefinition, createWriteToolDefinition, detectSupportedImageMimeTypeFromFile } from "@earendil-works/pi-coding-agent";
import { backupDirectory, backUp } from "./pippa-assist.ts";
import { capResult, FACT_RESULT_CHARS, resultLimit, shortenParameters } from "./budget.ts";
import { exists, folderLabel, isTrash, moveArguments, moveOne, planMoves, resolvePath, trashOne } from "./files.ts";
import { search } from "./search.mjs";
import { shellTool } from "./shell.ts";
import { listFolder } from "./list-folder.ts";
import { readTool } from "./document.ts";
import { askTool } from "./ask.ts";
import { registerLocalContextGuard } from "./context-guard.mjs";
import { blockReason, egress, hideWorkingFolder, onlyAllowedTools, readOnly, readOnlyBlockReason } from "./egress.ts";
import { assertMovableEntry, checkedFile, fileToolPath, guarded, isProtected, PROTECTED_REASON, protection, toolCallReason } from "./protected.ts";
import { refuseRedirects } from "./transport.ts";
import { guardVault } from "./vault.ts";
import { checkWritten, isUnsaved, keepText, pageLook, pruneUnsaved } from "./written.ts";

type ExtensionAPI = any;

/** Pi reads and writes text as UTF-8: any other bytes come back as replacement characters, and saving them destroys the
 * file. Such a file is left as it is, by `edit` and by `write`. */
function assertUtf8(path: string, bytes: Buffer): Buffer {
	if (isUtf8(bytes)) return bytes;
	throw new Error(`Not changed: ${basename(path)} is not UTF-8 text (another encoding such as Latin-1 or UTF-16, or not a text file), so saving it would destroy characters. Do not try to change it another way. Tell the person; if they want, write the new text to a new file with another name.`);
}


/** Short versions for Pi's built-in tools (Pi 1.1.0: read 303, bash 270, edit 330, write 141 characters). */
export const BUILTIN_DESCRIPTIONS: Record<string, string> = {
	read: "Read a file: text, image, or a document (PDF, Word, Excel, RTF, Pages …) as text; long files in parts by line (offset/limit).",
	write: "Save text to a file; create or overwrite.",
	edit: "Replace exact, unique text passages in a file.",
	bash: "Run a command when no dedicated tool fits, or a script with node; save text with write.",
};

export default function (pi: ExtensionAPI) {
	// A provider request is never replayed to another address (transport.ts).
	refuseRedirects();
	guardVault(pi);
	// An online AI answers: only `ask`, every other call blocked, no working-folder path (egress.ts).
	// If both online egress and read-only mode are set, fail closed and register no tools.
	const online = egress();
	const readOnlyGuard = readOnly();
	if (online && readOnlyGuard) {
		const closed = { tools: new Set<string>() };
		pi.on("before_provider_request", (event: any) => onlyAllowedTools(closed, event?.payload));
		pi.on("before_agent_start", (event: any) => hideWorkingFolder(event));
		pi.on("tool_call", (event: any) => ({ block: true, reason: readOnlyBlockReason(closed, String(event?.toolName ?? ""))! }));
		pi.on("user_bash", () => ({ result: { output: "Direct shell execution is disabled in Pippa.", exitCode: 1, cancelled: false, truncated: false } }));
		return;
	}
	if (online) {
		pi.on("before_provider_request", (event: any) => onlyAllowedTools(online, event?.payload));
		pi.on("before_agent_start", (event: any) => hideWorkingFolder(event));
		pi.on("tool_call", (event: any) => {
			const reason = blockReason(online, String(event?.toolName ?? ""));
			return reason ? { block: true, reason } : undefined;
		});
		pi.on("user_bash", () => ({ result: { output: "Direct shell execution is disabled in Pippa.", exitCode: 1, cancelled: false, truncated: false } }));
		pi.registerTool(askTool());
		return;
	}
	// The local model only (it checks the provider itself): stubbed write/edit texts and the length-deadlock rescue.
	// Results are capped below (budget.ts), so the guard leaves them alone.
	registerLocalContextGuard(pi, { capToolResults: false });
	// First of all tool_call handlers (this extension loads first; Pi stops at the first block): nothing that names a
	// protected place runs, and no copy of it is kept (pippa-assist.ts). In read-only mode, any non-read tool is also blocked.
	const where = protection();
	const outside = (path: string) => !isProtected(path, where);
	pi.on("tool_call", async (event: any, ctx: any) => {
		const name = String(event?.toolName ?? "");
		if (readOnlyGuard) {
			const denied = readOnlyBlockReason(readOnlyGuard, name);
			if (denied) return { block: true, reason: denied };
		}
		const reason = toolCallReason(name, event?.input, ctx?.cwd ?? process.cwd(), where);
		if (!reason) return undefined;
		const { path, file_path, content } = event?.input ?? {};
		return { block: true, reason: reason + (name === "write" ? await keepText(path ?? file_path, content, where) : "") };
	});
	pi.on("before_provider_request", (event: any) => {
		const filtered = readOnlyGuard ? (onlyAllowedTools(readOnlyGuard, event?.payload) ?? event?.payload) : event?.payload;
		const shortened = shortenParameters(filtered);
		return shortened ?? (filtered !== event?.payload ? filtered : undefined);
	});
	const backups = backupDirectory();
	if (!readOnlyGuard) {
		const shell = shellTool(createBashToolDefinition, { keep: backups ? (file) => backUp(file, backups) : undefined, protection: where });
		pi.on("agent_start", () => shell.resetAnswer());
		pi.registerTool(shell.definition(process.cwd()));
	}
	const checked = (path: string) => checkedFile(path, where);
	pi.registerTool(readTool((cwd) => createReadToolDefinition(cwd, { operations: {
		access: (path) => access(checked(path), constants.R_OK),
		readFile: (path) => readFile(checked(path)),
		detectImageMimeType: (path) => detectSupportedImageMimeTypeFromFile(checked(path)),
	} }), undefined, { path: (raw, cwd) => checked(fileToolPath(raw, cwd)) }).definition(process.cwd()));
	if (!readOnlyGuard) {
		// Now: pippa-mcp.ts takes the server's key out of the environment.
		const look = pageLook();
		void pruneUnsaved(where);
		for (const create of [createWriteToolDefinition, createEditToolDefinition]) {
			const cwd = process.cwd();
			pi.registerTool({
				...create(cwd),
				async execute(id: string, params: any, signal: AbortSignal | undefined, onUpdate: any, ctx: any) {
					let file: string | undefined;
					let before: { file: string; copy?: string; created?: boolean; after?: string } | undefined;
					let attempted = false;
					// Pi resolves the input before passing it to these operations. Freeze the canonical target for
					// edit's read and write and revalidate it after awaiting the backup.
					const target = (path: string) => {
						const current = checked(path);
						if (file !== undefined && current !== file) throw new Error(PROTECTED_REASON);
						return file = current;
					};
					const tool = create(cwd, { operations: {
						access: (path: string) => access(target(path), constants.R_OK | constants.W_OK),
						readFile: async (path: string) => assertUtf8(path, await readFile(target(path))),
						mkdir: async (dir: string) => { await mkdir(checked(dir), { recursive: true }); },
						writeFile: async (path: string, content: string) => {
							const resolved = target(path);
							if (await exists(resolved)) assertUtf8(resolved, await readFile(resolved));
							if (backups) {
								const created = !(await exists(resolved));
								try {
									const copy = await backUp(resolved, backups, undefined, () => { target(path); });
									before = { file: resolved, copy, created };
								} catch {
									throw new Error("Not changed: Pippa could not keep a copy of the old version first.");
								}
							}
							signal?.throwIfAborted();
							const destination = target(path);
							attempted = true;
							try {
								await writeFile(destination, content, "utf8");
							} finally {
								// What is on disk now, also after a write that failed halfway: the app tells a later save
								// by the person apart from Pippa's own by it.
								if (before) before.after = await readFile(destination).then((bytes) => createHash("sha256").update(bytes).digest("hex"), () => undefined);
							}
						},
					} });
					try {
						const result = await tool.execute(id, params, signal, onUpdate, ctx);
						const said = file && await checkWritten(file, look, signal);
						return { ...result, content: [...result.content, ...(said ? [{ type: "text", text: said }] : [])],
							details: before ? { ...result.details, pippaBefore: before } : result.details };
					} catch (error) {
						const message = error instanceof Error ? error.message : String(error);
						// Not after Stop: the person wants nothing more of it. `edit` has no whole text to keep.
						const text = message + (signal?.aborted ? "" : await keepText(params?.path, params?.content, where));
						if (!attempted || !before?.copy) throw new Error(text);
						return { content: [{ type: "text", text }], details: { pippaBefore: before }, isError: true };
					}
				},
			});
		}
	}
	// Pi's direct RPC shell (`!command`) bypasses the tool wrapper and its sandbox; Pippa never offers it.
	pi.on("user_bash", () => ({ result: { output: "Direct shell execution is disabled in Pippa.", exitCode: 1, cancelled: false, truncated: false } }));
	// One result must not fill a 16k window (Pi's read and bash allow 50 KB, ~14k tokens).
	pi.on("tool_result", (event: any, ctx: any) => {
		// A script's own calls never enter the conversation: the script gets the whole result, structured fields
		// included (returning `content` here would drop them); only the script's output is capped, as a top-level result.
		if (event?.parentToolCallId) return undefined;
		const content = capResult(String(event?.toolName ?? ""), event?.content, resultLimit(ctx?.model?.contextWindow), event?.input);
		return content ? { content } : undefined;
	});

	if (!readOnlyGuard) pi.registerTool(askTool());

	pi.registerTool({
		name: "search_files",
		label: "Dateien suchen",
		description: "Find the person's own files by content, file name or folder name (Spotlight), anywhere in their home folder and iCloud Drive. Newest first.",
		parameters: Type.Object({
			query: Type.String({ description: "1-3 topic words, e.g. Zahnarzt or Rechnung/invoice; omit generic words like Dokument and PDF." }),
			year: Type.Optional(Type.String({ description: "Only when the person names a year; never guess one." })),
			kind: Type.Optional(Type.String({ description: "Only when the person names a file type: pdf, image, word, excel, presentation, text, video, audio." })),
			sort: Type.Optional(Type.Union([Type.Literal("newest"), Type.Literal("name")])),
		}),
		annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
		async execute(_id: string, params: any) {
			const result = await search(String(params?.query ?? ""), params?.year ? String(params.year) : undefined, undefined,
				{ kind: params?.kind ? String(params.kind) : undefined, sort: params?.sort === "name" ? "name" : "newest", maxChars: FACT_RESULT_CHARS, keep: outside, names: !readOnlyGuard });
			return { content: [{ type: "text", text: JSON.stringify(result) }], details: result };
		},
	});

	pi.registerTool({
		name: "list_folder",
		label: "Ordner ansehen",
		description: "List a folder: subfolders first, then files newest first. To find documents by topic use search_files.",
		parameters: Type.Object({
			path: Type.Optional(Type.String({ description: "Exact path as given; default: working folder." })),
		}),
		annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
		// Applies while list_folder is active: short descriptions through Pi's existing loadout hook.
		prepareLoadout: (loadout: any) => ({
			descriptions: Object.fromEntries(
				Object.entries(BUILTIN_DESCRIPTIONS).filter(([name]) => loadout?.declared?.some((tool: any) => tool.name === name)),
			),
		}),
		async execute(_id: string, params: any, _signal: AbortSignal | undefined, _onUpdate: unknown, ctx: any) {
			const folder = resolvePath(params?.path || ".", ctx?.cwd ?? process.cwd());
			if (isProtected(folder, where)) throw new Error(PROTECTED_REASON);
			return listFolder(folder, undefined, undefined, outside);
		},
	});

	if (!readOnlyGuard) pi.registerTool(guarded({
		name: "move_files",
		label: "Dateien einsortieren",
		description: "Rename or move one item: from, to (new name, folder, or \"trash\" for the Trash). Sort many: folder (where they are now), groups (its subfolders, created if missing). Never overwrites.",
		parameters: Type.Object({
			from: Type.Optional(Type.String()),
			to: Type.Optional(Type.String()),
			folder: Type.Optional(Type.String()),
			// Grouped by target: each subfolder name is written once (output tokens). Typed objects, not a map (files.ts planMoves).
			groups: Type.Optional(Type.Array(Type.Object({ into: Type.String(), files: Type.Array(Type.String()) }))),
		}),
		annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
		executionMode: "sequential",
		prepareArguments: moveArguments,
		async execute(_id: string, params: any, _signal: AbortSignal | undefined, _onUpdate: unknown, ctx: any) {
			const cwd = ctx?.cwd ?? process.cwd();
			const check = (path: string) => assertMovableEntry(path, where);
			// What is not understood must not change what is: `from` and `to` beside it could be a whole folder.
			const unknown = Object.keys(params ?? {}).filter((key) => !["from", "to", "folder", "groups"].includes(key));
			if (unknown.length) throw new Error(`Unknown arguments: ${unknown.join(", ")}. Use from and to for one item, or folder and groups for many. Nothing was changed.`);
			if (params?.from && isTrash(params?.to) && !params?.groups) return trashOne(params.from, cwd, check);
			if (params?.from && params?.to && !params?.groups) return moveOne(params.from, params.to, cwd, check, isUnsaved(resolvePath(params.from, cwd), where));
			const plan = await planMoves(params?.folder, params?.groups, cwd);
			if (!(await exists(plan.folder))) throw new Error(`There is no folder at ${plan.folder}. folder is where the files are now; groups name its subfolders, new ones too. Nothing was changed.`);
			const moved: { from: string; to: string }[] = [];
			const failed: { name: string; error: string }[] = [];
			for (const item of plan.items) {
				if (item.error) { failed.push({ name: item.name, error: item.error }); continue; }
				try {
					// Checked again right before the move: never overwrite, even if something appeared since planning.
					if (await exists(item.to)) throw new Error(`'${basename(item.to)}' already exists there`);
					check(item.from);
					check(item.to);
					if (isProtected(item.into, where)) throw new Error(PROTECTED_REASON);
					await mkdir(item.into, { recursive: true });
					check(item.from);
					check(item.to);
					await rename(item.from, item.to);
					moved.push({ from: item.from, to: item.to });
				} catch (error) {
					failed.push({ name: item.name, error: String((error as Error)?.message ?? error) });
				}
			}
			const counts = new Map<string, number>();
			for (const m of moved) {
				const label = folderLabel(dirname(m.to), plan.folder);
				counts.set(label, (counts.get(label) ?? 0) + 1);
			}
			const summary = [...counts].map(([label, n]) => `${n} → ${label}`).join(", ");
			const errors = failed.map((f) => `${f.name}: ${f.error}`).join("; ");
			const text = [moved.length ? `${moved.length} moved in ${folderLabel(plan.folder, plan.folder)}: ${summary}.` : "", failed.length ? `Not moved: ${errors}.` : ""].filter(Boolean).join(" ");
			// Nothing moved: an error, so the receipt says "not moved" (partial success stays a normal result).
			if (moved.length === 0) throw new Error(`${text || "No files given."} Nothing was changed.`);
			return { content: [{ type: "text", text }], details: { folder: plan.folder, moved, failed } };
		},
	}, () => where));
}
