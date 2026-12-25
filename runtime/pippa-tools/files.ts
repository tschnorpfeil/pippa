/** File helpers for Pippa's narrow file tools (pippa-tools.ts). */
import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { appendFileSync, constants, type Stats } from "node:fs";
import { access, copyFile, lstat, mkdir, readdir, readFile, realpath, rename, rmdir, stat, unlink, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, extname, isAbsolute, join, resolve } from "node:path";
import { fold } from "./protected.ts";

/** Like Pi itself: leading @ dropped, ~ expanded, relative to the working folder. */
export function resolvePath(raw: unknown, cwd: string): string {
	return place(String(raw ?? "").trim().replace(/^@/, ""), cwd);
}

/** `~` expanded, relative to `folder`; every other character counts, as in a list a script wrote. */
function place(path: string, folder: string): string {
	return resolve(folder, path === "~" || path.startsWith("~/") ? join(homedir(), path.slice(1)) : path);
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

/** What a target like "Bills" is meant from: the folder of the person's file. Only files in Pippa's own working folder stay there. */
function base(from: string, cwd: string): string {
	return `${from}/`.startsWith(`${cwd}/`) ? cwd : dirname(from);
}

/** Standard folders by the name Finder shows on a German Mac: on disk they have the English one. */
const SHOWN_NAMES: Record<string, string> = { Schreibtisch: "Desktop", Dokumente: "Documents", Bilder: "Pictures", Musik: "Music", Filme: "Movies" };

/** Why no folder is made for "~/Dokumente/…": the person would look for the file in the other one. */
async function shownName(path: string): Promise<string | undefined> {
	const home = homedir(), name = path.startsWith(`${home}/`) ? path.slice(home.length + 1).split("/")[0] : "";
	return Object.hasOwn(SHOWN_NAMES, name) && !(await exists(join(home, name))) ? `there is no folder ~/${name}; its name on disk is ~/${SHOWN_NAMES[name]}` : undefined;
}

/**
 * Where `from` goes when `text` is written as its target: into a folder that is there or is written with a slash at the
 * end (like Finder and mv), otherwise `text` is the new name or path, from `folder`. Without a folder part it stays in
 * the folder of `from` ("Einkauf.txt" -> "Liste.txt" means rename, not move to the working folder).
 */
async function moveTarget(from: string, text: string, folder: string): Promise<string> {
	const plainName = !text.includes("/") && !text.startsWith("~");
	const to = place(text, plainName ? dirname(from) : folder);
	// Its own name: no move, and for a folder not one into itself.
	if (to === from) return to;
	if (text.endsWith("/")) return join(to, basename(from));
	// "Move it to Archiv": a folder of that name in `folder` counts too.
	for (const into of plainName ? [to, place(text, folder)] : [to]) {
		if ((await isFolder(into)) && !(await sameEntry(from, into))) return join(into, basename(from));
	}
	// ".../Doppelte" for a photo: as a name it would lose its ending, as a folder it is not there.
	if (!plainName && extname(from) && !extname(to) && !(await exists(to)) && !(await isFolder(from))) {
		throw new Error(await shownName(to) ?? `there is no '${basename(to)}'; write '${text}/' for a new folder, or a new name with its ending`);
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

/** Throws for a protected place (protected.ts `assertMovableEntry`). */
type Guard = (path: string) => void;

/** One planned move of `move_files`, or why it cannot be done. */
export interface PlannedMove {
	name: string;
	from: string;
	to: string;
	error?: string;
}

/** The folders of `dir` that are not there yet, the topmost first. */
async function missingFolders(dir: string): Promise<string[]> {
	const missing: string[] = [];
	for (let at = dir; !(await exists(at)); at = dirname(at)) missing.unshift(at);
	return missing;
}

/** The folder itself, however its path is written: links followed, folders that are not there yet as they are named. */
async function realFolder(dir: string): Promise<string> {
	return realpath(dir).catch(async () => (dirname(dir) === dir ? dir : join(await realFolder(dirname(dir)), basename(dir))));
}

/** The same text for two paths of one entry. APFS also takes ß and ss, or ﬁ and fi, for the same letters, but not ı and i.
 * `folders`: the real ones found so far. */
async function entryKey(path: string, folders: Map<string, string>): Promise<string> {
	const dir = dirname(path), folder = folders.get(dir) ?? await realFolder(dir);
	folders.set(dir, folder);
	return fold(fold(join(folder, basename(path))).replace(/[^ı]+/g, (part) => part.toUpperCase()));
}

/** For osascript: whether Finder shows each folder as one file; for one that is not there yet its ending decides. */
const ASK_FINDER = `ObjC.import("AppKit"); ObjC.import("CoreServices");
function run(paths) {
	return JSON.stringify(paths.map((path) => $.NSFileManager.defaultManager.fileExistsAtPath(path)
		? $.NSWorkspace.sharedWorkspace.isFilePackageAtPath(path)
		: $.UTTypeConformsTo($.UTTypeCreatePreferredIdentifierForTag($.kUTTagClassFilenameExtension, $(path).pathExtension, $()), $.kUTTypePackage)));
}`;

/** Which of these folders Finder shows as one file (a package). Without an answer each one with an ending counts as one. */
async function packages(folders: string[]): Promise<Set<string>> {
	const found = new Set<string>();
	for (let at = 0; at < folders.length; at += 500) {
		const part = folders.slice(at, at + 500);
		const shown = await new Promise<boolean[]>((done) => execFile("/usr/bin/osascript", ["-l", "JavaScript", "-e", ASK_FINDER, ...part], { timeout: 15_000 }, (_error, answer) => {
			try { done(JSON.parse(answer)); } catch { done(part.map((folder) => extname(folder) !== "")); }
		}));
		part.forEach((folder, index) => { if (shown[index]) found.add(folder); });
	}
	return found;
}

/** Refuses what would vanish inside a package, and what is a part of one (a photo library's pictures, a picture in an
 * .rtfd): the person sees one file there, not a folder. Asked once for all items. */
async function refusePackages(items: PlannedMove[]): Promise<void> {
	const home = `${await realFolder(homedir())}/`, ways = new Map<string, string[]>(), ask = new Set<string>();
	/** The folders above an entry, the topmost first; the person's home and what is above it are none. */
	const way = async (path: string): Promise<string[]> => {
		const dir = dirname(path), known = ways.get(dir);
		if (known) return known;
		const above: string[] = [];
		for (let at = await realFolder(dir); !home.startsWith(at === "/" ? at : `${at}/`); at = dirname(at)) above.unshift(at);
		for (const folder of above) if (extname(folder) || (await exists(folder))) ask.add(folder);
		ways.set(dir, above);
		return above;
	};
	const open = items.filter((item) => !item.error);
	for (const { from, to } of open) { await way(from); await way(to); }
	const shown = await packages([...ask]);
	const hit = async (path: string) => { const found = (await way(path)).find((folder) => shown.has(folder)); return found && basename(found); };
	for (const item of open) {
		const out = await hit(item.from), into = await hit(item.to);
		if (out) item.error = `it is a part of '${out}', which Finder shows as one file; what is inside stays as it is`;
		else if (into) item.error = `Finder shows '${into}' as one file, so nothing goes inside; choose another name or folder`;
	}
}

/** Why `from` cannot become `to`. Folders on the way are made: for one item (`one`) the last one only, since more are more
 * likely a misspelt path; for many, and with `deep`, all. */
async function obstacle({ from, to }: PlannedMove, guard: Guard, one: boolean, deep = !one): Promise<string | undefined> {
	try {
		// First of all: what is in a protected place, or not, is not for an answer either.
		guard(from);
		guard(to);
		if (!(await exists(from))) return "not found";
		if (from === to) return "already there";
		if (fold(to).startsWith(`${fold(from)}/`)) return "cannot move a folder into itself";
		const taken = await lstat(to).then(() => true, (error) => { if (["ENOENT", "ENOTDIR"].includes(error.code)) return false; throw error; });
		if (taken && !(await sameEntry(from, to))) return `'${basename(to)}' already exists there`;
		const missing = await missingFolders(dirname(to));
		const parent = missing.length ? dirname(missing[0]) : dirname(to);
		if (!(await isFolder(parent))) return `'${basename(parent)}' is a file, not a folder`;
		if (!deep && missing.length > 1) return `there is no folder ${missing[0]}; name one that is there`;
		const shown = await shownName(to);
		if (shown) return shown;
		// A copy to another disk and the original removed: nothing to undo, so never for many at once.
		if (!one && (await stat(parent)).dev !== (await lstat(from)).dev) return "is on another disk; use from and to for it";
		for (const folder of [dirname(from), parent]) await access(folder, constants.W_OK);
		// A file that is only read-only moves; a locked entry does not, nor a read-only folder to another one.
		const info = await lstat(from), refused = info.isSymbolicLink() ? "" : await access(from, constants.W_OK).then(() => "", (problem) => problem.code);
		if (refused === "EPERM") return "it is locked; the person can unlock it in Finder (Get Info)";
		if (refused === "EACCES" && info.isDirectory() && dirname(from) !== dirname(to)) return "a read-only folder cannot move to another one";
	} catch (error) {
		return String((error as Error)?.message ?? error);
	}
}

/**
 * Plan of `move_files` with `groups` (pippa-tools.ts).
 * `rawGroups` groups the files by target, `[{ into: "Bilder", files: ["a.jpg", "b.png"] }, { into: "PDFs/2026", files: [...] }]`,
 * so every target name is written once (fewer output tokens than one `{name, into}` object per file). A list of typed
 * objects rather than a map `{"Bilder": [...]}`: some chat templates drop `additionalProperties`, so the model saw
 * an untyped object and wrote comma-separated strings (r7 sort). A map is still accepted. A target is a subfolder of
 * `folder` (may be nested), or any other folder written as a whole path. A name is a file or folder in `folder`.
 * Without `folder` it is the one the first file lies in; `folder` may also name the target itself (`besideTarget`).
 * Never overwrites: an existing target, a missing source or a second item with the same target gets an `error`, and the
 * rest still moves.
 */
export async function planMoves(rawFolder: unknown, rawGroups: unknown, cwd: string, guard: Guard = () => {}): Promise<{ folder: string; items: PlannedMove[] }> {
	let groups: [unknown, unknown][] = Array.isArray(rawGroups)
		? rawGroups.map((group: any) => [group?.into, group?.files])
		: rawGroups && typeof rawGroups === "object" ? Object.entries(rawGroups as Record<string, unknown>) : [];
	const target = await besideTarget(rawFolder, groups, cwd);
	if (target) groups = groups.map(([, files]) => [target, files]);
	const folder = target ? dirname(target) : resolvePath(rawFolder || base(resolvePath(groups.flatMap(([, names]) => names)[0], cwd), cwd), cwd);
	const items: PlannedMove[] = [], targets = new Set<string>(), folders = new Map<string, string>();
	for (const [rawTarget, rawNames] of groups) {
		const intoText = String(rawTarget ?? "").trim();
		const into = resolvePath(intoText, folder);
		const inside = into.startsWith(`${folder}/`), whole = /^@?(\/|~(\/|$))/.test(intoText);
		for (const raw of Array.isArray(rawNames) ? rawNames : rawNames == null ? [] : [rawNames]) {
			const name = String(raw ?? "").trim();
			const from = resolvePath(name, folder);
			const item: PlannedMove = { name: name || "?", from, to: join(into, basename(from)) };
			items.push(item);
			if (!name || !intoText) item.error = "needs a file name and a target folder";
			else if (!inside && !whole) item.error = "target must be a subfolder of folder or a whole path (/… or ~/…)";
			// Without `folder` a bare name may mean the working folder, the one the first file lies in or the one beside the target.
			else if (!rawFolder && !target && (await exists(from))) {
				for (const other of inside ? [cwd] : [cwd, dirname(into)]) if (resolvePath(name, other) !== from && (await exists(resolvePath(name, other)))) item.error = `there are two files of this name, in ${folder} and ${other}; give the whole path`;
			}
			if (item.error) continue;
			const key = await entryKey(item.to, folders);
			if (targets.has(key)) item.error = `'${basename(item.to)}' already exists there`;
			else item.error = await obstacle(item, guard, false);
			if (!item.error) targets.add(key);
		}
	}
	await refusePackages(items);
	return { folder, items };
}

/**
 * The text of `list`: a file her own script wrote, so only from where the shell may write (the working folder and the
 * `temporary` ones). Its lines come back in errors, so `open` refuses protected places first. The lines themselves
 * instead of a file name are taken as they are.
 */
export async function readList(raw: string, cwd: string, temporary: string[], open: (path: string) => string): Promise<string> {
	if (/[\t\n]/.test(raw)) return raw;
	const path = open(resolvePath(raw, cwd));
	if (![open(cwd), ...temporary].some((folder) => path.startsWith(`${folder}/`))) throw new Error(`list must be a file in ${cwd}: let a script write one from<TAB>to per line there. Nothing was changed.`);
	const info = await stat(path).catch(() => undefined);
	if (!info?.isFile()) throw new Error(`There is no file ${path}: let a script write one from<TAB>to per line there. Nothing was changed.`);
	if (info.size > 2 * 1024 ** 2) throw new Error(`The list is too long; one call takes ${MAX_LIST_LINES} lines. Split it into several files. Nothing was changed.`);
	return readFile(path, "utf8");
}

/** Lines of a `list` in one call: more than a person's folder usually holds, few enough to check at once. */
export const MAX_LIST_LINES = 1000;

/**
 * Plan of `move_files` with `list`: one `from<TAB>to` per line, written by a script. Relative names count from
 * `rawFolder`, or the working folder. All or nothing: a line that is not understood, or that does not fit the disk or
 * another line, throws before anything moves. So do chains and swaps (a to b while b moves on): each line must be
 * possible as things are now, then their order does not matter.
 */
export async function planList(text: string, rawFolder: unknown, cwd: string, guard: Guard = () => {}): Promise<{ folder: string; items: PlannedMove[] }> {
	// Models name the target as folder too; where every name is a whole path, it means nothing.
	if (text.split(/\r?\n/).every((line) => !line.trim() || line.split("\t").every((name) => /^(\/|~\/)/.test(name)))) rawFolder = undefined;
	const folder = resolvePath(rawFolder || ".", cwd);
	if (!(await isFolder(folder))) throw new Error(`There is no folder at ${folder}. Nothing was changed.`);
	const lines = text.replace(/^\uFEFF/, "").split(/\r?\n/).map((line, index) => ({ line, number: index + 1 })).filter(({ line }) => line.trim());
	if (!lines.length) throw new Error("The list is empty: write one from<TAB>to per line. Nothing was changed.");
	if (lines.length > MAX_LIST_LINES) throw new Error(`The list has ${lines.length} lines; one call takes ${MAX_LIST_LINES}. Split it into several files. Nothing was changed.`);
	const items: PlannedMove[] = [], keys: { from: string; to: string }[] = [], sources = new Map<string, number>(), targets = new Map<string, number>(), folders = new Map<string, string>();
	for (const [index, { line, number }] of lines.entries()) {
		const [name, to, ...more] = line.split("\t");
		const item: PlannedMove = { name: `line ${number} (${name.slice(0, 120)})`, from: place(name, folder), to: "" };
		items.push(item);
		if (!name.trim() || !to?.trim() || more.length) { item.error = "not understood; write from, one real tab, to: printf '%s\\t%s\\n' \"$from\" \"$to\""; continue; }
		if (to.trim().toLowerCase() === "trash") { item.error = "the Trash takes one item per call, with from and to"; continue; }
		const whole = isAbsolute(name) || name.startsWith("~/"), plain = !to.includes("/"), from = whole && !rawFolder ? dirname(item.from) : folder;
		if (plain && !whole && dirname(item.from) !== folder) { item.error = `not clear in which folder; write './${to}' or '${join(dirname(name), to)}'`; continue; }
		const meant = place(to, plain ? dirname(item.from) : from);
		try {
			guard(item.from);
			guard(meant);
			item.to = await moveTarget(item.from, to, from);
			// A folder given the name of one that is there: the name is taken, it does not go inside.
			if (!to.endsWith("/") && item.to !== meant && (await isFolder(item.from))) item.error = `'${basename(to)}' already exists there`;
		} catch (error) { item.error = (error as Error).message; }
		// A script also writes lines for files that have their name already: no moves, unless there is no such file.
		if (item.error || item.from === item.to) continue;
		const key = keys[index] = { from: await entryKey(item.from, folders), to: await entryKey(item.to, folders) };
		const twice = sources.get(key.from) ?? targets.get(key.to);
		if (twice !== undefined) item.error = `the same ${sources.has(key.from) ? "file" : "target"} as line ${lines[twice].number}`;
		else { sources.set(key.from, index); targets.set(key.to, index); }
	}
	/** The other line that moves the entry `key` or a folder it is in. */
	const other = (key: string, among: Map<string, number>, self: number): number | undefined => {
		for (let at = key; at !== dirname(at); at = dirname(at)) {
			const hit = among.get(at);
			if (hit !== undefined && hit !== self) return lines[hit].number;
		}
	};
	for (const [index, item] of items.entries()) {
		if (item.error) continue;
		if (item.from === item.to) { if (!(await exists(item.from))) item.error = "not found"; continue; }
		const key = keys[index], moving = other(key.from, sources, index) ?? other(key.to, sources, index) ?? other(key.to, targets, index);
		item.error = moving !== undefined ? `depends on line ${moving}; give one of them a list and a call of its own (a swap needs a name in between)`
			: await obstacle(item, guard, false);
	}
	const changes = items.filter((item) => item.from !== item.to);
	await refusePackages(changes);
	const wrong = items.filter((item) => item.error);
	if (wrong.length) {
		throw new Error(`Nothing was moved: ${wrong.length} of ${items.length} lines cannot be done. ${wrong.slice(0, 5).map((item) => `${item.name}: ${item.error}.`).join(" ")}`
			+ `${wrong.length > 5 ? ` And ${wrong.length - 5} more.` : ""} Correct the list, with whole paths or names in folder, and call again with it.`);
	}
	if (!changes.length) throw new Error("Every file in the list has its name and place already. Nothing was changed.");
	return { folder, items: changes };
}

/** What a run of moves did. `created`: folders made for them, the topmost first. */
export interface MovesDone {
	moved: { from: string; to: string }[];
	failed: { name: string; error: string }[];
	created: string[];
}

/** Carries out a plan. Everything is checked again right before each move: never overwrite, even if something appeared since.
 * `one` may also go to another disk. With `each` what fails stays and the rest moves; with `all`, for a list, the first
 * failure stops it and takes back what moved. After Stop (`signal`) every line that is left fails. In `note` each
 * step is written down right before and after it (`movesNote`). */
export async function runMoves(items: PlannedMove[], guard: Guard, mode: "one" | "each" | "all" = "each", signal?: AbortSignal, note?: string): Promise<MovesDone> {
	const done: MovesDone = { moved: [], failed: [], created: [] };
	for (const { name, from, to, error } of items) {
		if (error) { done.failed.push({ name, error }); continue; }
		try {
			if (signal?.aborted) throw new Error("stopped");
			const missing = await missingFolders(dirname(to));
			if (missing.length) { guard(from); guard(to); }
			for (const dir of missing) {
				await mkdir(dir);
				done.created.push(dir);
				if (note) jot(note, { folder: dir, id: identity(await lstat(dir)).id, at: Date.now() });
			}
			const taken = (await exists(to)) && !(await sameEntry(from, to));
			if (note) jot(note, { from, to, ...identity(await lstat(from)), at: Date.now() });
			// Right before the move: a link may have taken the place of a folder.
			guard(from);
			guard(to);
			if (taken) throw new Error(`'${basename(to)}' already exists there`);
			await rename(from, to).catch((problem) => { if (mode !== "one" || problem?.code !== "EXDEV") throw problem; return copyAcross(from, to, guard); });
			jot(note, { to, state: "done" });
			done.moved.push({ from, to });
		} catch (problem) {
			jot(note, { to, state: "failed" });
			done.failed.push({ name, error: String((problem as Error)?.message ?? problem) });
			if (mode === "all") { await takeBack(done, guard, note); break; }
		}
	}
	// A folder made for something that then did not move goes again; `rmdir` leaves one with anything in it.
	if (done.failed.length) await removeEmpty(done);
	return done;
}

async function removeEmpty(done: MovesDone): Promise<void> {
	for (const dir of [...done.created].reverse()) await rmdir(dir).then(() => { done.created = done.created.filter((made) => made !== dir); }, () => {});
}

const DAY = 24 * 3_600_000;

/** Which entry it is, and what a rename leaves as it is and a change by the person does not. */
function identity(info: Stats): { id: string; content: string } {
	return { id: `${info.dev}:${info.ino}`, content: `${info.size}:${info.mtimeMs}` };
}

/** The file in `dir` where `runMoves` writes down what it does. Undo learns of moves only when all are done: should Pi end
 * before that, `putBackMoves` finds it at the next start. Whoever hands the moves on removes it. */
export function movesNote(dir: string): string {
	return join(dir, `.moves-${process.pid}-${randomUUID()}.jsonl`);
}

/** At once, so that the line is there when Pi ends with the next one. A full disk must not keep anybody from tidying up. */
function jot(note: string | undefined, line: object): void {
	if (note) try { appendFileSync(note, `${JSON.stringify(line)}\n`); } catch { /* then without a note */ }
}

/** Puts back the moves of a Pi that ended in the middle of them: only what she moved herself, as its note says line by
 * line, only while it is still where and what it was then, and nothing after a day. `movesPutBack` tells of it. */
export async function putBackMoves(dir: string, guard: Guard): Promise<void> {
	for (const name of await readdir(dir).catch(() => [] as string[])) {
		const pid = Number(/^\.moves-(\d+)-/.exec(name)?.[1]), note = join(dir, name);
		if (!pid) continue;
		try { process.kill(pid, 0); continue; } catch (error: any) { if (error.code !== "ESRCH") continue; }
		const moves = new Map<string, any>(), done: MovesDone = { moved: [], failed: [], created: [] }, back: string[] = [], left: string[] = [];
		const look = (path: string) => lstat(path).catch(() => undefined);
		for (const line of (await readFile(note, "utf8").catch(() => "")).split("\n")) {
			let read: any;
			try { read = JSON.parse(line); } catch { continue; /* the end, or cut off */ }
			if (read.from) moves.set(read.to, read);
			else if (read.to) Object.assign(moves.get(read.to) ?? {}, read);
			else {
				const info = await look(read.folder);
				if (info && identity(info).id === read.id && Date.now() - read.at < DAY) done.created.push(read.folder);
			}
		}
		for (const { from, to, id, content, at, state } of moves.values()) {
			if (state === "back") back.push(from);
			const info = state === "back" || state === "failed" ? undefined : await look(to);
			if (!info || identity(info).id !== id) continue;
			// The one under way when Pi ended: hers if it came there at once. Later it was the person.
			if (!state && (info.ctimeMs > at + 2_000 || ((await exists(from)) && !(await sameEntry(to, from))))) continue;
			if (Date.now() - at > DAY || identity(info).content !== content) left.push(to);
			else done.moved.push({ from, to });
		}
		const hers = done.moved.map(({ from }) => from);
		await takeBack(done, guard, note);
		await removeEmpty(done);
		const stuck = new Set(done.moved.map(({ from }) => from));
		back.push(...hers.filter((from) => !stuck.has(from)));
		left.push(...done.moved.map(({ to }) => to));
		const where = (paths: string[]) => {
			const counts = new Map<string, number>();
			for (const path of paths) counts.set(dirname(path), (counts.get(dirname(path)) ?? 0) + 1);
			return [...counts].slice(0, 5).map(([folder, count]) => `${count} in ${folderLabel(folder, folder)}`).join(", ") + (counts.size > 5 ? " and other folders" : "");
		};
		const told = [back.length ? `Put back where they were: ${where(back)}.` : "",
			left.length ? `Left where they are now (changed since, their old place is taken, or it was more than a day ago): ${where(left)}.` : ""].filter(Boolean).join(" ");
		if (told) await writeFile(join(dir, `${TOLD}${randomUUID()}.txt`), told).catch(() => {});
		await unlink(note).catch(() => {});
	}
}

const TOLD = ".moved-back-";

/** What `putBackMoves` did, for the next answer, once: the app shows nothing of what happens at Pi's start. Numbers and
 * folders, no file names: another AI may answer by now. */
export async function movesPutBack(dir: string): Promise<string | undefined> {
	const told: string[] = [];
	for (const name of await readdir(dir).catch(() => [] as string[])) {
		if (!name.startsWith(TOLD)) continue;
		told.push(await readFile(join(dir, name), "utf8").catch(() => ""));
		await unlink(join(dir, name)).catch(() => {});
	}
	const text = told.filter(Boolean).join(" ");
	return text ? `Pippa was cut off while she was moving files for the person. ${text} Say so first, in one or two short sentences, then answer.` : undefined;
}

/** After the failed line of a list, or an end in the middle: every move before it goes back, the last one first, and never
 * over anything. One that cannot stays in `moved`, so Undo knows it, and is told with the place it is at. */
async function takeBack(done: MovesDone, guard: Guard, note?: string): Promise<void> {
	const before = done.moved.length, stuck: { from: string; to: string; error: string }[] = [];
	for (const { from, to } of done.moved.reverse()) {
		try {
			guard(to);
			guard(from);
			if ((await exists(from)) && !(await sameEntry(to, from))) throw new Error(`'${basename(from)}' already exists there`);
			await rename(to, from);
			jot(note, { to, state: "back" });
		} catch (problem) { stuck.unshift({ from, to, error: String((problem as Error)?.message ?? problem) }); }
	}
	done.moved = stuck.map(({ from, to }) => ({ from, to }));
	const back = before - stuck.length, was = back === 1 ? "was" : "were";
	const which = !stuck.length ? (before === 1 ? "the move" : `the ${before} moves`) : `${back} of the ${before} moves`;
	if (before && done.failed.length) done.failed[0].error += `; the list stopped there and ${which} before it ${was} taken back`;
	for (const { from, to, error } of stuck.slice(0, 10)) done.failed.push({ name: from, error: `could not go back and is now ${to}: ${error}` });
	// Every one is named, however many: this is where the person's files are.
	if (stuck.length > 10) done.failed.push({ name: stuck.slice(10).map(({ to }) => to).join(", "), error: "there now, could not go back either" });
}

/** A file moved to another disk. The rename must not copy the target of a symlink entry. */
async function copyAcross(from: string, to: string, guard: Guard): Promise<void> {
	if ((await lstat(from)).isSymbolicLink()) throw new Error("a link cannot move to another disk");
	await copyFile(from, to, constants.COPYFILE_EXCL);
	guard(from);
	await unlink(from);
}

/** Short label of a target folder for results: relative to `folder` with a trailing slash, otherwise the path with ~. */
export function folderLabel(into: string, folder: string): string {
	if (into.startsWith(`${folder}/`)) return `${into.slice(folder.length + 1)}/`;
	const home = homedir();
	return into === home || into.startsWith(`${home}/`) ? `~${into.slice(home.length)}/` : `${into}/`;
}

/** What happened, counted by folder, for the AI. */
export function movesText({ moved, failed, created }: MovesDone, folder: string): string {
	const sources = new Set(moved.map(({ from }) => dirname(from)));
	if (sources.size === 1) [folder] = sources;
	const counts = new Map<string, number>();
	for (const { from, to } of moved) {
		const into = dirname(to), label = into !== dirname(from) ? `→ ${folderLabel(into, folder)}` : into === folder ? "renamed" : `renamed in ${folderLabel(into, folder)}`;
		counts.set(label, (counts.get(label) ?? 0) + 1);
	}
	const some = (parts: string[], separator = ", ") => parts.slice(0, 20).join(separator) + (parts.length > 20 ? ` and ${parts.length - 20} more` : "");
	return [
		moved.length && counts.get("renamed") === moved.length ? `${moved.length} renamed in ${folderLabel(folder, folder)}.`
			: moved.length ? `${moved.length} moved${sources.size === 1 ? ` in ${folderLabel(folder, folder)}` : ""}: ${some([...counts].map(([label, n]) => `${n} ${label}`))}.` : "",
		created.length ? `New: ${some(created.map((dir) => folderLabel(dir, folder)))}.` : "",
		failed.length ? `Not moved: ${some(failed.map((f) => `${f.name}: ${f.error}`), "; ")}.` : "",
	].filter(Boolean).join(" ");
}

/** One file or folder renamed or moved (`move_files` with `from`, `to`); validates both, never overwrites. `deep`: all
 * missing folders are made, as `write` would have done for a text it could not save (written.ts). */
export async function moveOne(rawFrom: string, rawTo: string, cwd: string, guard: Guard, deep = false, signal?: AbortSignal) {
	const from = resolvePath(rawFrom, cwd);
	if (!(await exists(from))) throw new Error(`Not found: ${from}`);
	const item: PlannedMove = { name: from, from, to: from };
	try {
		item.to = await moveTarget(from, String(rawTo).trim().replace(/^@/, ""), base(from, cwd));
		item.error = await obstacle(item, guard, true, deep);
		await refusePackages([item]);
	} catch (error) { item.error = (error as Error).message; }
	if (item.error) throw new Error(`Not moved to ${item.to === from ? rawTo : item.to}: ${item.error}. Nothing was changed.`);
	const { failed, created } = await runMoves([item], guard, "one", signal);
	if (failed.length) throw new Error(`Not moved to ${item.to}: ${failed[0].error}`);
	return { content: [{ type: "text", text: `Moved to ${item.to}.${created.length ? ` ${basename(created[0])} is a new folder.` : ""}` }], details: { from, to: item.to, created } };
}

/** `to: "trash"` in `move_files`: the macOS Trash, not a file named "trash". */
export function isTrash(to: unknown): boolean {
	return typeof to === "string" && to.trim().toLowerCase() === "trash";
}

let trashSeq = 0;

/** The Mac's trash via /usr/bin/trash (macOS 15+, FileManager.trashItem; no Finder automation, no system prompt).
 * For tests: `PIPPA_TRASH_DIR` instead of the real trash. Returns the location inside the trash. */
export async function moveToTrash(path: string, check?: Guard): Promise<string | undefined> {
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
export async function trashOne(rawFrom: string, cwd: string, check: (path: string) => void, signal?: AbortSignal) {
	const from = resolvePath(rawFrom, cwd);
	if (!(await exists(from))) throw new Error(`Not found: ${from}`);
	check(from);
	const item: PlannedMove = { name: from, from, to: from };
	await refusePackages([item]);
	if (signal?.aborted) item.error = "stopped";
	if (item.error) throw new Error(`Not moved to the Trash: ${item.error}. Nothing was changed.`);
	const to = await moveToTrash(from, check);
	return { content: [{ type: "text", text: `Moved ${from} to the Trash.` }], details: { from, trash: true, ...(to ? { to } : {}) } };
}
