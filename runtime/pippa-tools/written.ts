/**
 * What becomes of a text the AI writes (`write` and `edit`, pippa-tools.ts).
 *
 * `checkWritten`: right after a program was saved, one line that says whether it holds: the syntax of JavaScript, JSON
 * and shell scripts, without running anything; an HTML page is opened by the app where nobody sees it, alone and without
 * a network (app/Sources/PippaCore/Artifacts/PageCheck.swift). The line never claims more than was looked at, and
 * whatever it says, the file stays as it was saved.
 *
 * `keepText`: a long program that could not be saved waits in Pippa's working folder, so the AI moves it instead of writing
 * it a second time (9,000 characters take the AI on this Mac about two minutes). `withPath`: the same for one without a path.
 *
 * `goOnAfterCut`: an answer that reached its limit in the middle of a call goes on once by itself, shorter.
 */
import { execFile } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { constants, existsSync, mkdirSync, writeFileSync } from "node:fs";
import { access, open, readFile, rename, rm, stat, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, dirname, extname, join, parse } from "node:path";
import { serverConfig } from "./pippa-mcp.ts";
import { checkedFile, fileToolPath, isProtected, real, type Protection } from "./protected.ts";
import { places, sandboxedCommand } from "./shell.ts";
import { misplacedVault } from "./vault.ts";

/** Opens a page and says what came of it. */
export type PageLook = (html: string, signal?: AbortSignal) => Promise<string>;

/** The app's look at a page, over its own server for this Pi. Made while the extensions load: pippa-mcp.ts, the last of
 * them, takes the key out of the environment. */
export function pageLook(env: Record<string, string | undefined> = process.env): PageLook | undefined {
	const server = serverConfig(env);
	if (!server) return undefined;
	return async (html, signal) => {
		const body = JSON.stringify({ jsonrpc: "2.0", id: 1, method: "pippa/check_page", params: { html } });
		// The server takes a megabyte at most (PippaMCPServer.swift).
		if (Buffer.byteLength(body) > 990_000) return "Not checked: the page is too large for a look.";
		const limit = AbortSignal.timeout(20_000);
		const answer = await fetch(server.url, { method: "POST", headers: { ...server.headers, "content-type": "application/json" }, body,
			signal: signal ? AbortSignal.any([signal, limit]) : limit });
		const text = ((await answer.json()) as any)?.result?.text;
		if (typeof text !== "string") throw new Error("no answer");
		return text;
	};
}

/** The first complaint of a program that only reads the file; undefined when it has none. */
function complaint(program: string, args: string[], find: (said: string) => string | undefined): Promise<string | undefined> {
	return new Promise((resolve, reject) => {
		// A clean environment: neither NODE_OPTIONS nor BASH_ENV may bring a file that runs first.
		execFile(program, args, { env: { PATH: "/usr/bin:/bin" }, timeout: 10_000 }, (error, _out, said) => {
			if (!error) return resolve(undefined);
			const found = find(said);
			if (found) resolve(found); else reject(error);
		});
	});
}

/** One line for the AI about the file it just saved, or undefined for a kind nothing is known about. */
export async function checkWritten(file: string, look?: PageLook, signal?: AbortSignal): Promise<string | undefined> {
	const kind = extname(file).toLowerCase();
	try {
		if (kind === ".html" || kind === ".htm") {
			return look ? await look(await readFile(file, "utf8"), signal) : "Not checked: no page can be opened for a look here.";
		}
		let wrong: string | undefined;
		if ([".js", ".mjs", ".cjs"].includes(kind)) {
			wrong = await complaint(process.execPath, ["--check", file], (said) => {
				const what = /^SyntaxError: .*$/m.exec(said)?.[0], line = /^.*:(\d+)$/m.exec(said)?.[1];
				return what && (line ? `line ${line}: ${what}` : what);
			});
		} else if (kind === ".json") {
			try { JSON.parse(await readFile(file, "utf8")); } catch (error) { if (!(error instanceof SyntaxError)) throw error; wrong = error.message; }
		} else if (kind === ".sh") {
			const first = /^#!.*/.exec(await readFile(file, "utf8"))?.[0];
			if (first && !/\b(?:ba)?sh\b/.test(first)) return `Not checked: ${first.slice(0, 60)} is not bash.`;
			wrong = await complaint("/bin/bash", ["-n", file], (said) => /line \d+: .*/.exec(said)?.[0]);
		} else return undefined;
		if (wrong) return `Checked: the syntax is wrong, ${wrong.slice(0, 200)}. Correct it with edit.`;
		return kind === ".json" ? "Checked: valid JSON." : "Checked: the syntax is right; it was not run.";
	} catch { return "Not checked: the look at the file broke off."; }
}

/** Saves a text whole or not at all, so that a full disk costs nobody the old version: written into a copy beside the file,
 * which then takes its name. The copy brings mode, rules, tags and dates along. Where the copy or the change of names is
 * refused (a folder that is shut, a file that may be written but not replaced), or the file is somebody else's and a copy
 * would be ours, it is written in place, as Pi itself does. `check` runs right before the file changes. */
export async function saveText(file: string, text: string, check: () => void = () => {}): Promise<void> {
	if (!existsSync(file)) {
		const made = await open(file, "wx");
		try { await made.writeFile(text, "utf8"); } catch (error) { await rm(file, { force: true }); throw error; } finally { await made.close(); }
		return;
	}
	await access(file, constants.W_OK);
	const beside = join(dirname(file), `.pippa-${randomUUID()}`);
	if ((await stat(file)).uid === process.getuid?.()) try {
		await run("/bin/cp", ["-p", file, beside]);
		await writeFile(beside, text, "utf8");
		check();
		return await rename(beside, file);
	} catch (error: any) {
		// The rules of the file came along and may keep the copy from going, too. What went wrong first is what is told.
		await rm(beside, { force: true }).catch(async () => { await run("/bin/chmod", ["-N", beside]); await rm(beside); }).catch(() => {});
		if (!["EACCES", "EPERM", "ENOTSUP"].includes(error?.code)) throw error;
	}
	check();
	await writeFile(file, text, "utf8");
}

/** A system command; its error has the code its last words stand for. */
function run(program: string, args: string[]): Promise<void> {
	return new Promise((done, fail) => execFile(program, args, { env: { LC_ALL: "C" } }, (error, _out, said) => {
		if (!error) return done();
		const code = /denied\s*$/.test(said) ? "EACCES" : /not permitted\s*$/.test(said) ? "EPERM" : /not supported\s*$/.test(said) ? "ENOTSUP" : undefined;
		fail(Object.assign(new Error(said.trim() || error.message), { code }));
	}));
}

/** Where such texts wait, below the working folder: each in a folder of its own, named after the place it was meant for. */
export const UNSAVED = "unsaved";
const KEEP_DAYS = 7;
/** Only a page or a script waits there: no rule tells a letter from a list of passwords. */
const PROGRAM = /\.(?:html?|[mc]?js|css|svg|sh|py)$/i;
/** Nor one for a hidden folder, or with a word for a secret or a long run of letters and digits in it, as every key is. */
const HIDDEN = /(?:^|\/)\.[^./]/;
const SECRET = /passw|passphrase|kennwort|secret|token|credential|api.?key|private key|\b(?=\w*\d)(?=\w*[a-z])\w{20,}/i;

/** Texts that nobody asked for in a week go. Deleted from inside the shell's sandbox: a command may have put a link to the
 * person's own folder in this place, and nothing outside the working folder can be deleted from there. */
export function pruneUnsaved(where: Protection): Promise<void> {
	const work = where.open[0]?.path;
	if (!work) return Promise.resolve();
	const old = sandboxedCommand(`find ${UNSAVED} -mindepth 1 -mtime +${KEEP_DAYS} \\( -type f -o -type d -empty \\) -delete`, new Set(), places(work));
	return new Promise((done) => { execFile("/bin/bash", ["-c", old], { cwd: work, timeout: 10_000 }, () => done()); });
}

/** Whether a file is one of these. Moving it is the rest of its `write`, which makes the folder it belongs in. */
export function isUnsaved(path: string, where: Protection): boolean {
	return where.open.some(({ target }) => real(path).startsWith(join(target, UNSAVED) + "/"));
}

/** Keeps a text: where it lies now, and the place it was meant for. `key`: a newer text with the same one takes its place. */
function keep(path: unknown, text: unknown, where: Protection, cwd: string, key?: string): { file: string; meant: string } | undefined {
	const work = where.open[0]?.target;
	if (!work || typeof path !== "string" || typeof text !== "string" || text.length < 1_000 || text.length > 1_000_000) return undefined;
	if (!PROGRAM.test(path) || HIDDEN.test(path) || SECRET.test(text)) return undefined;
	try {
		const meant = fileToolPath(path, cwd), folder = join(work, UNSAVED, createHash("sha256").update(key ?? meant).digest("hex").slice(0, 8));
		const file = checkedFile(join(folder, basename(meant)), where);
		// A link in that place would lead to a file of the person's.
		if (dirname(file) !== folder) return undefined;
		mkdirSync(folder, { recursive: true });
		writeFileSync(file, text, "utf8");
		return { file, meant };
	} catch { return undefined; }
}

/** The path, or one beside it that is free: move_files replaces nothing either. */
function free(path: string): string {
	const { dir, name, ext } = parse(path);
	let now = path;
	for (let n = 2; existsSync(now); n++) now = join(dir, `${name}-${n}${ext}`);
	return now;
}

/** Keeps the text of a `write` that was refused; what to tell the AI about it, or "" when it was not kept. */
export function keepText(path: unknown, text: unknown, where: Protection, cwd = process.cwd(), state = "The file that is there stays as it is."): string {
	const kept = keep(path, text, where, cwd);
	if (!kept) return "";
	const said = `\nThe text is not lost: it is kept in ${kept.file}. Do not write it again`;
	if (!existsSync(kept.meant) || isProtected(kept.meant, where)) return `${said}; bring it to the right place with move_files (from: that file, to: the new file with its name).`;
	return `${said}. ${state} To save the text beside it, call move_files with from: ${kept.file}, to: ${free(kept.meant)}.`;
}

/** A name for a text without one of its own, after what it most likely is. A letter, a list, a README with code in it and
 * a program in another language get none: a script begins with code or a comment, and Python has blocks after a colon. */
function nameFor(written: string): string | undefined {
	const text = written.replace(/\r\n?/g, "\n");
	const first = text.trimStart().split("\n", 1)[0], has = (sign: RegExp) => sign.test(text);
	if (/^(?:<\?xml[^>]*>\s*)?<svg\b/i.test(text.trimStart())) return "drawing.svg";
	if (/^<[!a-z]/i.test(first)) {
		const title = /<title>([^<]+)/i.exec(text)?.[1].replace(/&#?\w+;/g, " ").replace(/[^\p{L}\p{N}_-]+/gu, " ").trim().slice(0, 60).trim();
		return title ? `${title}.html` : "page.html";
	}
	// The program itself, not a folder on the way to it: "#!/opt/sh/bin/python3", "#!/usr/bin/env -S node --test".
	const run = /^#!\s*(?:\S*\/env\s+(?:-\S+\s+)*)?(?:\S*\/)?(python|node|(?:ba|z|da|k)?sh)[\d.]*(?:\s|$)/.exec(first)?.[1];
	if (run) return run === "python" ? "script.py" : run === "node" ? "script.js" : "script.sh";
	if (text.includes("```")) return undefined;
	if (/^(?:#|"""|import |from |def |class |\w+ = )/.test(first) && has(/^(?:import [\w.]+(?: as \w+)?$|from [\w.]+ import |def \w+\()/m)
		&& has(/^\s*(?:def|class|if|for|while|with|try)\b.*:\s*(?:#.*)?$/m)) return "script.py";
	if (/^(?:\/[/*]|["']use strict|import .*["']|(?:const|let|var) .+=|(?:async )?function\b)/.test(first)
		&& has(/^(?:(?:const|let|var) .+=|(?:async )?function\b.*\(|import .*["'])/m) && !has(/^(?:import [\w.]+$|func |#include|package )/m)) return "script.js";
	return undefined;
}

/** The arguments of `write` before Pi checks them. One without a path cannot run, and Pi's own error would cost the whole
 * text: it is kept, and the error is the way to its place. That is the path under another name, else Downloads. */
export function withPath(args: any, where: Protection): any {
	const text = args?.content, downloads = join(homedir(), "Downloads");
	if (typeof text !== "string" || String(args.path ?? "").trim() || misplacedVault(args)) return args;
	const named = Object.entries(args).find(([key, value]) => key !== "content" && typeof value === "string" && PROGRAM.test(value))?.[1];
	const kept = keep(named ?? nameFor(text), text, where, downloads, text);
	if (!kept) return args;
	const place = isProtected(kept.meant, where) ? join(downloads, basename(kept.meant)) : kept.meant;
	throw new Error(`Not saved, because path was missing, but the text is kept: do not write it again, ${named ? "" : "and unless the person named another place, "}call move_files with from: ${kept.file}, to: ${free(place)}.`);
}

/**
 * An answer that reached its limit in the middle of a call. Half a call never runs. A server that passes it on (Pi then
 * asks for the same call again and again) is told apart by the call; Pippa's own keeps it back, so that far less arrives
 * than the tokens say: under one character of words each, and under three with the thoughts. Once for each message of the
 * person the AI goes on by itself, told how much fits. Entry `pippa-cut-off` tells the app (`again`: it goes on). Below
 * the model's own limit the conversation was too long, not the text: Pi shortens it and tries again.
 */
export function goOnAfterCut(pi: any): void {
	let cut = false, again = true;
	pi.on("before_agent_start", (event: any) => { if (event?.messageType !== "custom") again = true; });
	pi.on("message_end", ({ message }: any) => {
		if (message?.role !== "assistant") return undefined;
		cut = false;
		if (message.stopReason !== "length" || !Array.isArray(message.content)) return undefined;
		const content = message.content.filter((part: any) => part?.type !== "toolCall"), tokens = message.usage?.output ?? 0;
		const length = (kind: string) => content.reduce((sum: number, part: any) => sum + (part?.type === kind ? String(part[kind] ?? "").length : 0), 0);
		cut = content.length < message.content.length || (length("text") < tokens && length("text") + length("thinking") < 3 * tokens);
		return content.length < message.content.length ? { message: { ...message, content } } : undefined;
	});
	pi.on("turn_end", (event: any, ctx: any) => {
		const limit = ctx?.model?.maxTokens;
		if (!cut || !event.messageEntryId || !(event.message?.usage?.output >= limit)) return undefined;
		const entries = [...(event.entries ?? []), { type: "custom", customType: "pippa-cut-off", data: { v: 1, again } }];
		if (!again) return { entries };
		again = false;
		// HTML has about two characters to a token; the rest is for thoughts.
		const fits = Math.max(500, Math.floor(limit * 1.5 / 500) * 500);
		const content = `[Your last answer was cut off at its limit of ${limit} tokens, in the middle of a tool call. Nothing of that call was saved or run. Make the call again now with a shorter text: about ${fits} characters fit. Leave out what is not needed, and do not repeat what you already said.]`;
		// The cut answer goes from the conversation: it would take its room from the next one.
		return { continue: true, entries: [...entries, { type: "context_edit", targetId: event.messageEntryId, replacement: null },
			{ type: "custom_message", customType: "pippa-cut-off", content, display: false }] };
	});
}
