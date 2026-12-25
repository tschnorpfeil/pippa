/** File helpers for Pippa's narrow file tools (pippa-tools.ts). */
import { execFile } from "node:child_process";
import { constants } from "node:fs";
import { copyFile, lstat, mkdir, readdir, rename, stat, unlink } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, isAbsolute, join, resolve } from "node:path";

/** Like Pi itself: leading @ dropped, ~ expanded, relative to the working folder. */
export function resolvePath(raw: unknown, cwd: string): string {
	let p = String(raw ?? "").trim().replace(/^@/, "");
	if (p === "~") p = homedir();
	else if (p.startsWith("~/")) p = join(homedir(), p.slice(2));
	return isAbsolute(p) ? resolve(p) : resolve(cwd, p);
}

export async function exists(path: string): Promise<boolean> {
	try {
		await lstat(path);
		return true;
	} catch {
		return false;
	}
}

export async function sameEntry(a: string, b: string): Promise<boolean> {
	if (a === b) return false;
	try {
		const [sa, sb] = await Promise.all([lstat(a), lstat(b)]);
		// Distinct hard links share an inode too; rename would silently do nothing.
		return sa.dev === sb.dev && sa.ino === sb.ino
			&& !(await readdir(dirname(b))).includes(basename(b));
	} catch {
		return false;
	}
}

export async function isFolder(path: string): Promise<boolean> {
	try {
		return (await stat(path)).isDirectory();
	} catch {
		return false;
	}
}

/**
 * Target of "rename or move": if `to` is an existing folder, `from` ends up inside it (like Finder and mv); otherwise
 * `to` is the new name or path. A relative `to` without a folder part stays in the folder of `from`
 * ("Einkauf.txt" -> "Liste.txt" means rename, not move to the working folder).
 */
/** What a target like "Bills" is meant from: the folder of the person's file. Only files in Pippa's own working folder stay there. */
function base(from: string, cwd: string): string {
	return `${from}/`.startsWith(`${cwd}/`) ? cwd : dirname(from);
}

export async function moveTarget(from: string, rawTo: unknown, cwd: string): Promise<string> {
	const text = String(rawTo ?? "").trim();
	const plainName = text !== "" && !text.includes("/") && !text.startsWith("~") && !text.startsWith("@");
	const to = plainName ? join(dirname(from), text) : resolvePath(text, base(from, cwd));
	if ((await isFolder(to)) && !(await sameEntry(from, to))) return join(to, basename(from));
	// "Move it to Archiv": a folder of that name in the working folder counts too.
	if (plainName) {
		const inCwd = resolvePath(text, base(from, cwd));
		if ((await isFolder(inCwd)) && !(await sameEntry(from, inCwd))) return join(inCwd, basename(from));
	}
	return to;
}

/** A list as models write it: also as text (`"[\"a.pdf\"]"`), which Pi turns into a list with that one text. */
function listOf(raw: unknown): unknown[] {
	const list = Array.isArray(raw) ? raw : raw == null ? [] : [raw];
	if (list.length !== 1 || typeof list[0] !== "string" || !list[0].trim().startsWith("[")) return list;
	try {
		const read = JSON.parse(list[0]);
		return Array.isArray(read) ? read : list;
	} catch {
		return list;
	}
}

/**
 * The arguments of `move_files` before Pi checks them. Models also name some files of a folder as `from`, `files`, `to`.
 * That is a group; read as `from` and `to` alone it would move the whole folder.
 */
export function moveArguments(raw: any): any {
	if (!raw || typeof raw !== "object") return raw;
	let { files, ...args } = raw;
	if (files !== undefined) {
		// Some files and only one folder: that is where they belong (`besideTarget`).
		if (args.to === undefined && args.from === undefined) args.to = args.folder;
		if (args.groups !== undefined || typeof args.to !== "string" || isTrash(args.to)) return raw;
		const { from, to, ...rest } = args;
		args = { ...rest, folder: from ?? args.folder, groups: [{ into: to, files }] };
	}
	if (typeof args.groups === "string") args.groups = listOf(args.groups);
	if (Array.isArray(args.groups)) args.groups = args.groups.map((group: any) => group && typeof group === "object" ? { ...group, files: listOf(group.files) } : group);
	return args;
}

/**
 * Models also give the target as `folder`, or no `folder` at all: the files lie beside the new subfolder, not in it.
 * Returns that target when it is the only one and every file is found next to it, none in it and none of that name in
 * the working folder, which a bare name could mean as well; otherwise nothing.
 */
async function besideTarget(rawFolder: unknown, groups: [unknown, unknown][], cwd: string): Promise<string | undefined> {
	const intos = groups.map(([into]) => String(into ?? "").trim());
	if (!intos.length || intos.some((into) => !into)) return undefined;
	const target = resolvePath(rawFolder || intos[0], cwd);
	if (!rawFolder && !/^[/~]/.test(intos[0])) return undefined;
	if (intos.some((into) => ![target, join(target, basename(target))].includes(resolvePath(into, target)))) return undefined;
	const names = groups.flatMap(([, files]) => (Array.isArray(files) ? files : [files])).map((name) => String(name ?? "").trim());
	for (const name of names) {
		const beside = resolvePath(name, dirname(target));
		if (!name || dirname(beside) !== dirname(target) || beside === target || !(await exists(beside))) return undefined;
		for (const other of [resolvePath(name, target), resolvePath(name, cwd)]) if (other !== beside && (await exists(other))) return undefined;
	}
	return names.length ? target : undefined;
}

/** One planned item of `move_files`: `from` → `to` (target folder `into`), or why it cannot move. */
export interface PlannedMove {
	name: string;
	from: string;
	to: string;
	into: string;
	error?: string;
}

/**
 * Plan of `move_files` (pippa-tools.ts).
 * `rawGroups` groups the files by target, `[{ into: "Bilder", files: ["a.jpg", "b.png"] }, { into: "PDFs/2026", files: [...] }]`,
 * so every target name is written once (fewer output tokens than one `{name, into}` object per file). A list of typed
 * objects rather than a map `{"Bilder": [...]}`: some chat templates drop `additionalProperties`, so the model saw
 * an untyped object and wrote comma-separated strings (r7 sort). A map is still accepted. A target is a subfolder of
 * `folder`: relative (may be nested) or a path that lands inside `folder`; a target outside `folder` gets a per-item
 * error (other places: `from`/`to`). A name is a file or folder in `folder`.
 * Without `folder` it is the one the first file lies in; `folder` may also name the target itself (`besideTarget`). Never overwrites: an existing target, a missing source or a second item with the same target gets an `error`.
 * `created`: target folders (and folders in between) that do not exist yet and will be created; `folders`: the topmost
 * of those, like a plain `mkdir -p`.
 */
export async function planMoves(rawFolder: unknown, rawGroups: unknown, cwd: string): Promise<{ folder: string; items: PlannedMove[]; folders: string[]; created: string[] }> {
	const targets = new Set<string>();
	const folders: string[] = [];
	const created: string[] = [];
	let groups: [unknown, unknown][] = Array.isArray(rawGroups)
		? rawGroups.map((group: any) => [group?.into, group?.files])
		: rawGroups && typeof rawGroups === "object" ? Object.entries(rawGroups as Record<string, unknown>) : [];
	const target = await besideTarget(rawFolder, groups, cwd);
	if (target) groups = groups.map(([, files]) => [target, files]);
	const folder = target ? dirname(target) : resolvePath(rawFolder || base(resolvePath(groups.flatMap(([, names]) => names)[0], cwd), cwd), cwd);
	const items: PlannedMove[] = [];
	for (const [rawTarget, rawNames] of groups) {
		const intoText = String(rawTarget ?? "").trim();
		// Written as a path ("~/Downloads/Bilder") is fine as long as it lands inside folder (r7: models do that).
		const into = resolvePath(intoText, folder);
		const outside = !into.startsWith(`${folder}/`);
		for (const raw of Array.isArray(rawNames) ? rawNames : rawNames == null ? [] : [rawNames]) {
			const name = String(raw ?? "").trim();
			const from = resolvePath(name, folder);
			const to = join(into, basename(from));
			const item: PlannedMove = { name: name || "?", from, to, into };
			items.push(item);
			if (!name || !intoText) item.error = "needs a file name and a target folder";
			else if (outside) item.error = "target must be a subfolder of folder; for other places use from and to";
			else if (!(await exists(from))) item.error = "not found";
			// Without `folder` a bare name may mean the working folder as well as the one the first file lies in.
			else if (!rawFolder && !target && resolvePath(name, cwd) !== from && (await exists(resolvePath(name, cwd)))) item.error = `there are two files of this name, in ${folder} and ${cwd}; give the whole path`;
			else if (from === to) item.error = "already there";
			else if (into === from || into.startsWith(`${from}/`)) item.error = "cannot move a folder into itself";
			else if (targets.has(to) || (await exists(to))) item.error = `'${basename(to)}' already exists there`;
			else if ((await exists(into)) && !(await isFolder(into))) item.error = `'${basename(into)}' is a file, not a folder`;
			if (item.error) continue;
			targets.add(to);
			const missing: string[] = [];
			for (let dir = into; dir !== dirname(dir) && !(await exists(dir)); dir = dirname(dir)) missing.unshift(dir);
			for (const dir of missing) if (!created.includes(dir)) created.push(dir);
			if (missing.length && !folders.some((f) => missing[0] === f || missing[0].startsWith(`${f}/`))) folders.push(missing[0]);
		}
	}
	return { folder, items, folders, created };
}

/** Short label of a target folder for results: relative to `folder` with a trailing slash, otherwise the path with ~. */
export function folderLabel(into: string, folder: string): string {
	if (into.startsWith(`${folder}/`)) return `${into.slice(folder.length + 1)}/`;
	const home = homedir();
	return into === home || into.startsWith(`${home}/`) ? `~${into.slice(home.length)}/` : `${into}/`;
}

/** One file or folder renamed or moved (`move_files` with `from`, `to`); validates both, never overwrites. `creates`: a
 * missing target folder is made, as `write` would have done; otherwise it is more likely a misspelt one. */
export async function moveOne(rawFrom: string, rawTo: string, cwd: string, check: (path: string) => void, creates = false) {
	const from = resolvePath(rawFrom, cwd);
	const to = await moveTarget(from, rawTo, cwd);
	if (!(await exists(from))) throw new Error(`Not found: ${from}`);
	if (from === to || ((await exists(to)) && !(await sameEntry(from, to)))) throw new Error(`Something named '${basename(to)}' already exists in ${dirname(to)}. Nothing was changed.`);
	if (!creates && !(await exists(dirname(to)))) throw new Error(`The folder ${dirname(to)} does not exist. Nothing was changed.`);
	check(from);
	check(to);
	if (creates) await mkdir(dirname(to), { recursive: true });
	try {
		await rename(from, to);
	} catch (error: any) {
		if (error?.code !== "EXDEV") throw error;
		// A cross-volume rename fallback must not copy the target of a symlink entry.
		if ((await lstat(from)).isSymbolicLink()) throw error;
		check(from);
		check(to);
		await copyFile(from, to, constants.COPYFILE_EXCL);
		check(from);
		await unlink(from);
	}
	return { content: [{ type: "text", text: `Moved to ${to}.` }], details: { from, to } };
}

/** `to: "trash"` in `move_files`: the macOS Trash, not a file named "trash". */
export function isTrash(to: unknown): boolean {
	return typeof to === "string" && to.trim().toLowerCase() === "trash";
}

let trashSeq = 0;

/** The Mac's trash via /usr/bin/trash (macOS 15+, FileManager.trashItem; no Finder automation, no system prompt).
 * For tests: `PIPPA_TRASH_DIR` instead of the real trash. Returns the location inside the trash. */
export async function moveToTrash(path: string, check?: (path: string) => void): Promise<string | undefined> {
	const fake = process.env.PIPPA_TRASH_DIR;
	if (fake) {
		const dir = join(fake, `${Date.now()}-${++trashSeq}`);
		const target = join(dir, basename(path));
		check?.(path);
		check?.(target);
		await mkdir(dir, { recursive: true });
		check?.(path);
		check?.(target);
		await rename(path, target);
		return target;
	}
	// Absolute path (starts with "/"): can never be read as an option; /usr/bin/trash has no "--".
	const output = await new Promise<string>((done, fail) => {
		check?.(path);
		execFile("/usr/bin/trash", ["-v", path], { timeout: 30_000 }, (error, stdout, stderr) => {
			if (error) fail(new Error(String(stderr || error.message).trim().split("\n").pop() || "trash failed"));
			else done(`${stdout}\n${stderr}`);
		});
	});
	const matched = output.match(/Moved ".*" to "(.*)"\s*$/m)?.[1];
	if (matched) return matched;
	const fallback = join(homedir(), ".Trash", basename(path));
	return (await exists(fallback)) ? fallback : undefined;
}

/** `move_files` with `to: "trash"`: one file or folder to the Trash, never deleted for good. `details.to` is its place
 * in the Trash (for undo), when the system names it. */
export async function trashOne(rawFrom: string, cwd: string, check: (path: string) => void) {
	const from = resolvePath(rawFrom, cwd);
	if (!(await exists(from))) throw new Error(`Not found: ${from}`);
	const to = await moveToTrash(from, check);
	return { content: [{ type: "text", text: `Moved ${from} to the Trash.` }], details: { from, trash: true, ...(to ? { to } : {}) } };
}
