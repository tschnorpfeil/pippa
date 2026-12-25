/**
 * What becomes of a text the AI writes (`write` and `edit`, pippa-tools.ts).
 *
 * `checkWritten`: right after a program was saved, one line that says whether it holds: the syntax of JavaScript, JSON
 * and shell scripts, without running anything; an HTML page is opened by the app where nobody sees it, alone and without
 * a network (app/Sources/PippaCore/Artifacts/PageCheck.swift). The line never claims more than was looked at, and
 * whatever it says, the file stays as it was saved.
 *
 * `keepText`: a long text that could not be saved waits in Pippa's working folder, so the AI moves it instead of writing
 * it a second time (9,000 characters take the AI on this Mac about two minutes).
 */
import { execFile } from "node:child_process";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { basename, dirname, extname, join } from "node:path";
import { serverConfig } from "./pippa-mcp.ts";
import { checkedFile, type Protection } from "./protected.ts";
import { places, sandboxedCommand } from "./shell.ts";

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

/** Where such texts wait, below the working folder. */
export const UNSAVED = "unsaved";
const KEEP_DAYS = 7;
/** A hidden folder or file, a key, or a text with one in it: nothing of that gets a second place. */
const SECRET_PATH = /(?:^|\/)\.[^./]|\.(?:pem|key|p12|pfx|keychain(?:-db)?)$/i;
const SECRET_TEXT = /-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:sk|pk|rk)[-_][\w-]{20,}|\bgh[pousr]_\w{30,}|\bAKIA[0-9A-Z]{16}\b|\beyJ[\w-]{10,}\.eyJ[\w-]{10,}/;
/** In a protected place only a program can be a mistake about the folder; anything else may be a file of Pippa's own. */
const PROGRAM = /\.(?:html?|[mc]?js|css|svg|sh|py)$/i;

/** Texts that nobody asked for in a week go. Deleted from inside the shell's sandbox: a command may have put a link to the
 * person's own folder in this place, and nothing outside the working folder can be deleted from there. */
export function pruneUnsaved(where: Protection): Promise<void> {
	const work = where.open[0]?.path;
	if (!work) return Promise.resolve();
	const old = sandboxedCommand(`find ${UNSAVED} -type f -mtime +${KEEP_DAYS} -delete`, new Set(), places(work));
	return new Promise((done) => { execFile("/bin/bash", ["-c", old], { cwd: work, timeout: 10_000 }, () => done()); });
}

/** Keeps the text of a `write` that was refused; what to tell the AI about it, or "" when it was not kept. `isClosed`:
 * the path lies in a protected place. */
export async function keepText(path: unknown, text: unknown, where: Protection, isClosed = false): Promise<string> {
	const work = where.open[0]?.target;
	if (!work || typeof path !== "string" || typeof text !== "string" || text.length < 1_000 || text.length > 1_000_000) return "";
	if (SECRET_PATH.test(path) || SECRET_TEXT.test(text) || (isClosed && !PROGRAM.test(path))) return "";
	try {
		const file = checkedFile(join(work, UNSAVED, basename(path)), where);
		// A link in that place would lead to a file of the person's.
		if (dirname(file) !== join(work, UNSAVED)) return "";
		await mkdir(join(work, UNSAVED), { recursive: true });
		await writeFile(file, text, "utf8");
		return `\nThe text is not lost: it is kept in ${file}. Do not write it again; bring it to the right place with move_files (from, to).`;
	} catch { return ""; }
}
