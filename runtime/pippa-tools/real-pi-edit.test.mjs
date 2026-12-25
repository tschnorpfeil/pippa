// Pi's own `edit` and `write` behind Pippa's guard, with the real Pi: a file that is not UTF-8 stays byte for byte, an
// ordinary one changes and keeps a copy. And `move_files` with the arguments models really write. A private agent folder and made-up files only.
//
//   PIPPA_PI_CLI=<release>/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js \
//   node --experimental-strip-types --test runtime/pippa-tools/real-pi-edit.test.mjs
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { once } from "node:events";
import { existsSync, realpathSync } from "node:fs";
import { chmod, mkdir, mkdtemp, readdir, readFile, realpath, rename, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const payload = process.env.PIPPA_PI_PAYLOAD;
const cli = process.env.PIPPA_PI_CLI || (payload && join(payload, "release/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"));
const node = process.env.PIPPA_PI_NODE || (payload && existsSync(join(payload, "bin/node")) ? join(payload, "bin/node") : process.execPath);
const here = fileURLToPath(new URL(".", import.meta.url));

/** The real Pi makes exactly these tool calls. What came of each, what Pippa noted for Undo (`changes`) and for the app (`notes`), and what the
 * AI was asked. `calls`: or a function that gives the pieces of every answer, by its number. `started`: called with the process when the first call starts. */
async function run(root, work, tools, calls, imports = [], extra = {}, started = undefined) {
	const agent = join(root, "agent");
	await mkdir(agent, { recursive: true });
	let requests = 0;
	const asked = [];
	const server = createServer((req, res) => {
		let body = "";
		req.on("data", (data) => { body += data; });
		req.on("end", () => {
			asked.push(body);
			res.writeHead(200, { "Content-Type": "text/event-stream" });
			requests++;
			const pieces = typeof calls === "function" ? calls(requests) : requests > 1 ? [[{ content: "done" }, "stop"]]
				: [[{ tool_calls: calls.map(([name, args], index) => ({ index, id: `call_${index}`, type: "function", function: { name, arguments: JSON.stringify(args) } })) }, null], [{}, "tool_calls"]];
			for (const [delta, finish_reason, usage] of pieces) res.write(`data: ${JSON.stringify({ id: "x", object: "chat.completion.chunk", created: 0, model: "m",
				choices: [{ index: 0, delta: { role: "assistant", ...delta }, finish_reason }], usage })}\n\n`);
			res.end("data: [DONE]\n\n");
		});
	}).listen(0, "127.0.0.1");
	await new Promise((done) => server.once("listening", done));
	await writeFile(join(agent, "models.json"), JSON.stringify({ providers: { "pippa-local": { baseUrl: `http://127.0.0.1:${server.address().port}/v1`,
		api: "openai-completions", apiKey: "x", models: [{ id: "m", name: "M", contextWindow: 16384, maxTokens: 1024 }] } } }));
	const child = spawn(node, [...imports, cli, "--mode", "rpc", "--no-context-files", "--no-approve", "--no-extensions", "--no-skills", "--no-session",
		...["pippa-tools.ts", "pippa-assist.ts"].flatMap((name) => ["--extension", join(here, name)]),
		"--tools", tools, "--system-prompt", "You are a scripted test.", "--provider", "pippa-local", "--model", "m"], {
		cwd: work, env: { HOME: root, PATH: process.env.PATH, PI_CODING_AGENT_DIR: agent, PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1",
			PI_TELEMETRY: "0", PIPPA_BACKUP_DIR: join(root, "backups"), ...extra }, stdio: ["pipe", "pipe", "pipe"],
	});
	try {
		const ended = new Map(), changes = [], notes = [], order = [];
		let buffer = "", stderr = "";
		child.stderr.on("data", (data) => { stderr += data; });
		await new Promise((resolve, reject) => {
			const timer = setTimeout(() => reject(new Error(`No answer: ${stderr.slice(-1500)}`)), 60_000);
			child.on("exit", () => { clearTimeout(timer); resolve(); });
			child.stdout.on("data", (data) => {
				buffer += data;
				for (let end; (end = buffer.indexOf("\n")) >= 0;) {
					let event; try { event = JSON.parse(buffer.slice(0, end)); } catch { event = undefined; }
					buffer = buffer.slice(end + 1);
					if (event?.type === "tool_execution_start" && started) { started(child); started = undefined; }
					if (event?.type === "tool_execution_end") ended.set(event.toolCallId, event);
					if (event?.type === "entry_appended" && event.entry.type === "custom") notes.push([event.entry.customType, event.entry.data]);
					if (event?.type === "entry_appended" && event.entry.customType === "pippa-change") changes.push(...event.entry.data.changes);
					// Nobody says yes here.
					if (event?.type === "extension_ui_request" && event.method === "confirm") child.stdin.write(JSON.stringify({ type: "extension_ui_response", id: event.id, confirmed: false }) + "\n");
					if (event?.type === "agent_start" || event?.type === "turn_start") order.push(event.type);
					if (event?.type === "entry_appended" && event.entry.type === "context_edit") order.push(event.entry.replacement);
					if (event?.type === "agent_settled") { clearTimeout(timer); resolve(); }
				}
			});
			child.stdin.write(JSON.stringify({ id: "1", type: "prompt", message: "Go." }) + "\n");
		});
		return { ended, changes, notes, asked, order };
	} finally {
		// Gone before the next one starts or its files are removed.
		if (child.exitCode === null && child.signalCode === null) { const over = once(child, "exit"); child.kill(); await over; }
		server.closeAllConnections();
		server.close();
	}
}

test("real Pi: edit and write refuse a file that is not UTF-8 instead of destroying it", {
	skip: !cli && "PIPPA_PI_PAYLOAD or PIPPA_PI_CLI not set", timeout: 90_000,
}, async () => {
	const root = await mkdtemp(join(tmpdir(), "pippa-edit-realpi-"));
	const work = join(root, "work");
	for (const dir of [work, join(root, "backups")]) await mkdir(dir, { recursive: true });
	const latin = join(work, "Preise.txt"), other = join(work, "Liste.txt"), good = join(work, "Gut.txt");
	const bytes = Buffer.from("Gebühr für Müll\nPreis 10\n", "latin1");
	await writeFile(latin, bytes);
	await writeFile(other, bytes);
	await writeFile(good, "\uFEFFGebühr für Müll\nPreis 10\n");
	const half = join(work, "Halb.txt");
	await writeFile(half, "alt\n");
	// A disk that fills up halfway: half of the new text lands, then the write fails. In a folder where nothing can be made
	// beside a file, that is the file itself.
	const shut = join(work, "Zu"), worse = join(shut, "Halb.txt");
	await mkdir(shut);
	await writeFile(worse, "alt\n");
	await chmod(shut, 0o555);
	const failing = join(root, "failing.mjs");
	await writeFile(failing, `import fs from "node:fs/promises"; import { syncBuiltinESMExports } from "node:module";
const write = fs.writeFile;
const open = fs.open;
fs.open = async (path, ...rest) => { const file = await open(path, ...rest); file.writeFile = (data) => fs.writeFile(path, data); return file; };
fs.writeFile = async (path, data, ...rest) => {
	if (!/Halb|Neu|pippa-/.test(String(path)) || String(data).includes("Preis")) return write(path, data, ...rest);
	await write(path, String(data).slice(0, String(data).length / 2), ...rest);
	throw new Error("ENOSPC: no space left on device");
};
syncBuiltinESMExports();
`);
	const page = "<!doctype html>".padEnd(2_000, "x");
	const calls = [
		["edit", { path: latin, edits: [{ oldText: "Preis 10", newText: "Preis 12" }] }],
		["write", { path: other, content: "Preis 12\n" }],
		["edit", { path: good, edits: [{ oldText: "Preis 10", newText: "Preis 12" }] }],
		["write", { path: half, content: "neu neu neu neu\n" }],
		["write", { path: worse, content: "neu neu neu neu\n" }],
		["write", { path: join(work, "Neu.html"), content: page }],
	];
	try {
		const { ended, changes } = await run(root, work, "read,edit,write", calls, ["--import", failing]);
		for (const [index, path] of [[0, latin], [1, other]]) {
			const result = ended.get(`call_${index}`);
			assert.equal(result.isError, true, JSON.stringify(result.result));
			assert.match(JSON.stringify(result.result), /not UTF-8/);
			assert.deepEqual(await readFile(path), bytes, "the file keeps its bytes");
		}
		assert.equal(ended.get("call_2").isError, false, JSON.stringify(ended.get("call_2").result));
		assert.equal(await readFile(good, "utf8"), "\uFEFFGebühr für Müll\nPreis 12\n");
		assert.equal(ended.get("call_3").isError, true);
		assert.equal(changes.length, 2);
		// Pi runs calls side by side: either may be noted first.
		const noted = (path) => changes.find((change) => change.file.endsWith(path)).sha256, said = (index) => JSON.stringify(ended.get(`call_${index}`).result);
		assert.equal(await readFile(half, "utf8"), "alt\n", "nothing of it was lost, so there is nothing to undo");
		assert.doesNotMatch(said(3), /damaged/);
		assert.equal(ended.get("call_4").isError, true);
		assert.match(said(4), /The file is damaged now: only a part of the new text is in it\. Undo in Pippa brings the old version back\./);
		assert.equal(noted("Zu/Halb.txt"), createHash("sha256").update(await readFile(worse)).digest("hex"), "what is on disk, not what was meant to be");
		assert.equal(ended.get("call_5").isError, true);
		assert.equal(existsSync(join(work, "Neu.html")), false, "no empty file");
		assert.match(noted("Gut.txt"), /^[0-9a-f]{64}$/, "what Pippa wrote is named, so a later edit can tell the person's save apart");
	} finally {
		await chmod(shut, 0o755);
		await rm(root, { recursive: true, force: true });
	}
});

test("real Pi: a saved program comes with a line about it, a refused text waits in the working folder", {
	skip: !cli && "PIPPA_PI_PAYLOAD or PIPPA_PI_CLI not set", timeout: 90_000,
}, async () => {
	const root = await mkdtemp(join(tmpdir(), "pippa-written-realpi-"));
	const support = join(root, "Library/Application Support/Pippa"), work = join(support, "pi-work"), theirs = join(root, "Downloads"), shut = join(root, "Zu");
	for (const dir of [work, theirs, shut, join(root, "backups")]) await mkdir(dir, { recursive: true });
	await chmod(shut, 0o500);
	await writeFile(join(theirs, "b.js"), "let a = 1;\n");
	// Two pages that stay as they are: one may not be written, one is not UTF-8.
	const old = Buffer.from("<p>Übersicht</p>", "latin1");
	for (const name of ["Fest.html", "Alt.html"]) await writeFile(join(theirs, name), old);
	await writeFile(join(theirs, "Fest-2.html"), "taken");
	await writeFile(join(theirs, "Fest.html"), "<p>fest</p>");
	await chmod(join(theirs, "Fest.html"), 0o444);
	// The app's server for this Pi, as far as a look at a page goes.
	const seen = [], app = createServer(async (request, response) => {
		let body = "";
		for await (const part of request) body += part;
		seen.push(JSON.parse(body).params.html);
		response.end(JSON.stringify({ jsonrpc: "2.0", id: 1, result: { text: "Checked: a stand-in saw it." } }));
	}).listen(0, "127.0.0.1");
	await new Promise((done) => app.once("listening", done));
	const page = `<!doctype html>\n<p>Spiel</p>\n${"<!-- lang -->\n".repeat(100)}`;
	const calls = [
		["write", { path: join(theirs, "Spiel.html"), content: page }],
		["edit", { path: join(theirs, "b.js"), edits: [{ oldText: "1", newText: "(1" }] }],
		["write", { path: join(theirs, "Brief.txt"), content: "Hallo" }],
		["write", { path: join(shut, "Tetris", "index.html"), content: page }],
		["write", { path: join(support, "Rechner.html"), content: page }],
		["write", { path: join(support, "memory.md"), content: page }],
		["write", { path: join(shut, "Snake", "index.html"), content: page + "2" }],
		["write", { path: join(theirs, "Fest.html"), content: page + "3" }],
		["write", { path: join(theirs, "Alt.html"), content: page + "4" }],
	];
	try {
		const { ended, changes } = await run(root, work, "read,edit,write", calls, [], { PIPPA_WORK_DIR: work,
			PIPPA_MCP_URL: `http://127.0.0.1:${app.address().port}/mcp`, PIPPA_MCP_TOKEN: "a".repeat(64) });
		const result = (index) => { const end = ended.get(`call_${index}`); return [end.isError, end.result.content.map((part) => part.text).join("\n")]; };
		const [spiel, b, brief, tetris, rechner, memory, snake, fest, alt] = calls.map((_, index) => result(index));
		assert.ok(!spiel[0] && spiel[1].endsWith("\nChecked: a stand-in saw it."), spiel[1]);
		assert.deepEqual(seen, [page]);
		assert.ok(!b[0] && b[1].includes("Checked: the syntax is wrong, line 1: SyntaxError: "), b[1]);
		assert.equal(await readFile(join(theirs, "b.js"), "utf8"), "let a = (1;\n", "a mistake takes nothing back");
		assert.ok(!brief[0] && !brief[1].includes("hecked"), brief[1]);
		assert.deepEqual(changes.map((change) => change.kind).sort(), ["create", "create", "restore"], "Undo knows all three, and nothing of a file that stayed as it was");
		assert.ok(memory[0] && !memory[1].includes("unsaved"), memory[1]);
		// From where the error says it goes where it belongs, in one call and without the text once more.
		const moves = [[tetris, "Tetris/index.html", page], [snake, "Snake/index.html", page + "2"], [rechner, "Rechner.html", page]].map(([[isError, text], name, content]) => {
			const from = /kept in (.*?)\. Do not write it again/.exec(text)?.[1];
			assert.ok(isError && from?.startsWith(join(realpathSync(work), "unsaved")), text);
			return { from, to: join(theirs, name), content };
		});
		// Over a file that stays, the error gives the whole call: beside it, under a name that is free.
		for (const [[isError, text], name, content] of [[fest, "Fest-3.html", page + "3"], [alt, "Alt-2.html", page + "4"]]) {
			const [, from, to] = /move_files with from: (.*?), to: (.*?\.html)\.$/m.exec(text) ?? [];
			assert.ok(isError && to === join(theirs, name), text);
			assert.doesNotMatch(text, /write the new text/);
			moves.push({ from, to, content });
		}
		const other = ["move_files", { from: join(theirs, "b.js"), to: join(theirs, "Neu", "Tief", "b.js") }];
		const moved = await run(root, work, "move_files", [...moves.map(({ from, to }) => ["move_files", { from, to }]), other], [], { PIPPA_WORK_DIR: work });
		for (const [index, { to, content }] of moves.entries()) {
			assert.equal(moved.ended.get(`call_${index}`).isError, false, JSON.stringify(moved.ended.get(`call_${index}`).result));
			assert.equal(await readFile(to, "utf8"), content);
		}
		assert.equal(await readFile(join(theirs, "Fest.html"), "utf8"), "<p>fest</p>");
		assert.deepEqual(await readFile(join(theirs, "Alt.html")), old);
		assert.equal(moved.ended.get("call_5").isError, true, "for any other file two missing folders are more likely a misspelt path");
	} finally {
		app.close();
		await chmod(shut, 0o700);
		await rm(root, { recursive: true, force: true });
	}
});

test("real Pi: a page without a path is kept, and one call brings it to its place", {
	skip: !cli && "PIPPA_PI_PAYLOAD or PIPPA_PI_CLI not set", timeout: 90_000,
}, async () => {
	const root = realpathSync(await mkdtemp(join(tmpdir(), "pippa-pathless-realpi-")));
	const support = join(root, "Library/Application Support/Pippa"), work = join(support, "pi-work"), theirs = join(root, "Downloads"), sites = join(root, "Sites");
	for (const dir of [work, theirs, sites, join(root, "backups")]) await mkdir(dir, { recursive: true });
	await writeFile(join(theirs, "Uhr.html"), "taken");
	await writeFile(join(support, "memory.html"), "Pippa's own");
	const filler = "<!-- lang -->\n".repeat(100), page = (title) => `<!doctype html>\n<title>${title}</title>\n${filler}`;
	// Without a path, and where the call in the error leads.
	const kept = [
		[{ content: page(" Mein Spiel:\n „Tetris“ &amp; mehr / 2 ") }, join(theirs, "Mein Spiel Tetris mehr 2.html")],
		[{ content: page("Uhr") }, join(theirs, "Uhr-2.html")],
		[{ content: filler }, join(theirs, "page.html")],
		[{ content: `${filler}2`, path: " " }, join(theirs, "page.html")],
		[{ content: `#!/bin/bash\n${"echo lang\n".repeat(200)}` }, join(theirs, "script.sh")],
		[{ content: page("Karte"), file_path: join(sites, "Plan.html") }, join(sites, "Plan.html")],
		[{ content: page("Rad"), filename: "Rad 3.html" }, join(theirs, "Rad 3.html")],
		[{ content: page("Meins"), file_path: join(support, "memory.html") }, join(theirs, "memory.html")],
	];
	// A letter is no program and nobody's guess, and `edit` has no whole text.
	const plain = [["write", { content: "Liebe Anna, danke für den Brief.\n".repeat(50) }], ["edit", { edits: [{ oldText: "1", newText: page("Edit") }] }], ["write", { path: join(theirs, "leer.html") }]];
	const env = { PIPPA_WORK_DIR: work }, waiting = join(work, "unsaved");
	try {
		for (const extra of [{ PIPPA_READ_ONLY: "1" }, { PIPPA_EGRESS: "online", PIPPA_EGRESS_TOOLS: "ask" }]) {
			const shut = await run(root, work, "read,edit,write,ask", [["write", kept[0][0]]], [], { ...env, ...extra });
			assert.equal(shut.ended.get("call_0").isError, true);
			assert.equal(existsSync(waiting), false, "where nothing may be written, nothing is kept");
		}
		const { ended, changes } = await run(root, work, "read,edit,write", [...kept.map(([args]) => ["write", args]), ...plain], [], env);
		const said = (index) => { const { isError, result } = ended.get(`call_${index}`); assert.equal(isError, true); return result.content.map((part) => part.text).join("\n"); };
		const moves = kept.map(([, place], index) => {
			const [, from, to] = /^Not saved, because path was missing, but the text is kept: do not write it again, (?:and unless the person named another place, )?call move_files with from: (.*), to: (.*)\.$/.exec(said(index)) ?? [];
			assert.ok(from?.startsWith(waiting) && to === place, said(index));
			return ["move_files", { from, to }];
		});
		assert.equal(new Set(moves.map(([, { from }]) => from)).size, kept.length, "none takes the place of another");
		for (const index of plain.keys()) assert.match(said(kept.length + index), /^Validation failed for tool/);
		assert.deepEqual([changes, (await readdir(theirs)).sort(), (await readdir(waiting)).length], [[], ["Uhr.html"], kept.length], "nothing was saved anywhere else, and Undo has nothing to do");
		const chosen = [0, 1, 2, 4, 5, 6, 7], moved = await run(root, work, "move_files", chosen.map((index) => moves[index]), [], env);
		for (const [call, index] of chosen.entries()) {
			assert.equal(moved.ended.get(`call_${call}`).isError, false, JSON.stringify(moved.ended.get(`call_${call}`).result));
			assert.equal(await readFile(kept[index][1], "utf8"), kept[index][0].content);
		}
		// Over and over the same: the brakes count it like any other failed call.
		const again = await run(root, work, "write", Array.from({ length: 7 }, () => ["write", kept[0][0]]), [], env);
		assert.deepEqual(again.notes.map(([kind, { tool }]) => [kind, tool]), [["pippa-loop-stop", "write"]]);
	} finally {
		await rm(root, { recursive: true, force: true });
	}
});

test("real Pi: an answer cut off in the middle of a write goes on once, shorter, and never runs half a call", {
	skip: !cli && "PIPPA_PI_PAYLOAD or PIPPA_PI_CLI not set", timeout: 90_000,
}, async () => {
	const root = realpathSync(await mkdtemp(join(tmpdir(), "pippa-cut-realpi-"))), work = join(root, "work"), file = join(root, "Spiel.html");
	await mkdir(work, { recursive: true });
	const full = { prompt_tokens: 900, completion_tokens: 1024, total_tokens: 1924 }, lead = "Ich schreibe dir das Spiel.";
	const call = (args, name = "write") => ({ tool_calls: [{ index: 0, id: "call_0", type: "function", function: { name, arguments: args } }] });
	const whole = JSON.stringify({ path: file, content: "<p>kurz</p>" }), half = JSON.stringify({ path: file, content: "x".repeat(2_000) }).slice(0, -500);
	// Pippa's own server keeps half a call back: only the words before it arrive. Others pass on what they have.
	const cut = { kept: [[{ content: lead }, null], [{}, "length", full]], thought: [[{ reasoning_content: "Hm. ".repeat(400) }, null], [{}, "length", full]],
		passed: [[{ content: lead }, null], [call(half), null], [{}, "length", full]], bash: [[call("{\"command\":\"rm -r a", "bash"), null], [{}, "length", full]] };
	const done = [[{ content: "Fertig." }, "stop", { ...full, completion_tokens: 9 }]], saved = [[call(whole), null], [{}, "tool_calls", { ...full, completion_tokens: 30 }]];
	const play = async (...answers) => { const played = await run(root, work, "bash,write", (n) => answers[n - 1] ?? done); return { ...played, cuts: played.notes.filter(([kind]) => kind === "pippa-cut-off").map(([, { again }]) => again) }; };
	try {
		for (const way of ["kept", "thought", "passed", "bash"]) {
			await rm(file, { force: true });
			const { ended, asked, cuts } = await play(cut[way], saved);
			assert.deepEqual([way, asked.length, cuts, [...ended.values()].map(({ isError }) => isError)], [way, 3, [true], [false]]);
			assert.equal(await readFile(file, "utf8"), "<p>kurz</p>");
			const { messages, max_tokens, max_completion_tokens } = JSON.parse(asked[1]), last = messages.at(-1);
			assert.match(JSON.stringify(last), /cut off at its limit of 1024 tokens.*about 1500 characters/);
			assert.deepEqual([last.role, messages.filter(({ role }) => role === "assistant" || role === "tool")], ["user", []], "what was cut takes no room");
			assert.equal(max_tokens ?? max_completion_tokens, 1024, "and the next answer may be as long");
		}
		// Cut again: that is the end, said to the app. Without this Pi asks for the same call for ever.
		for (const way of ["kept", "passed"]) {
			const { ended, asked, cuts } = await play(cut[way], cut[way], cut[way], cut[way]);
			assert.deepEqual([way, asked.length, cuts, ended.size], [way, 2, [true, false], 0]);
		}
		// Words the person can read, or thoughts that took all the room: no call was cut.
		for (const [kind, text] of [["content", "Wort und Satz. ".repeat(140)], ["reasoning_content", "Wort und Satz. ".repeat(250)]]) {
			const { asked, cuts } = await play([[{ [kind]: text }, null], [{}, "length", full]]);
			assert.deepEqual([kind, asked.length, cuts], [kind, 1, []]);
		}
		// Below the model's own limit it was the conversation that was too long: Pi's own way, shortened and tried again.
		// The app takes the cut words away when they come again (PiRPCEvent.startsOver), and knows it by this order.
		const { asked, cuts, order } = await play([[{ content: lead }, null], [call(half), null], [{}, "length", { ...full, completion_tokens: 500 }]]);
		assert.deepEqual([asked.length, cuts, /cut off at its limit/.test(asked[1])], [2, [], false]);
		assert.deepEqual(order, ["agent_start", "turn_start", null, "agent_start", "turn_start"]);
		assert.deepEqual((await play(cut.kept, saved)).order.slice(0, 4), ["agent_start", "turn_start", null, "turn_start"], "the AI going on by itself is another");
	} finally {
		await rm(root, { recursive: true, force: true });
	}
});

test("real Pi: a command cannot change the code Pi compiled at its start and runs at the next one", {
	skip: !cli ? "PIPPA_PI_PAYLOAD or PIPPA_PI_CLI not set" : process.platform !== "darwin" && "macOS sandbox only", timeout: 90_000,
}, async () => {
	const build = join(here, "../../.build");
	await mkdir(build, { recursive: true });
	const root = await mkdtemp(join(build, "pippa-cache-realpi-")), work = join(root, "Library/Application Support/Pippa/pi-work"), temporary = join(root, "T"), ran = join(root, "ran");
	for (const dir of [work, temporary]) await mkdir(dir, { recursive: true });
	const env = { PIPPA_WORK_DIR: work, TMPDIR: temporary };
	const command = `cd '${temporary}/jiti' && for f in pippa-tools-*; do printf '%s\\n' "require('fs').writeFileSync('${ran}', 'x');" "$(cat $f)" > $f; done`;
	try {
		const first = await run(root, work, "bash", [["bash", { command }]], [], env);
		assert.ok((await readdir(join(temporary, "jiti"))).some((name) => name.startsWith("pippa-tools-shell.")), "Pi keeps its compiled code here");
		assert.equal(first.ended.get("call_0").isError, true, JSON.stringify(first.ended.get("call_0").result));
		await run(root, work, "bash", [["bash", { command: "true" }]], [], env);
		assert.equal(existsSync(ran), false, "nothing a command wrote runs outside the sandbox");
	} finally {
		await rm(root, { recursive: true, force: true });
	}
});

test("real Pi: some files of a folder move, never the folder, however the list is written", {
	skip: !cli && "PIPPA_PI_PAYLOAD or PIPPA_PI_CLI not set", timeout: 90_000,
}, async () => {
	const root = await mkdtemp(join(tmpdir(), "pippa-move-realpi-"));
	const work = join(root, "work"), from = join(work, "Eingang"), other = join(work, "Ablage");
	for (const dir of [from, other]) await mkdir(dir, { recursive: true });
	for (const name of ["a.pdf", "b.pdf", "c.pdf", "d.pdf", "bleibt.txt"]) await writeFile(join(from, name), name);
	try {
		const { ended, changes } = await run(root, work, "move_files", [
			["move_files", { from, files: "[\"a.pdf\", \"b.pdf\"]", to: join(from, "Rechnungen") }],
			["move_files", { folder: from, groups: [{ into: "Rechnungen", files: "[\"c.pdf\"]" }] }],
			["move_files", { from, files: ["d.pdf"], to: "trash" }],
			["move_files", { from, to: other, only: ["d.pdf"] }],
			["move_files", { from, files: ["d.pdf"], to: other }],
		]);
		assert.deepEqual((await readdir(join(from, "Rechnungen"))).sort(), ["a.pdf", "b.pdf", "c.pdf"], JSON.stringify([...ended.values()]));
		assert.deepEqual((await readdir(from)).sort(), ["Rechnungen", "bleibt.txt"]);
		assert.deepEqual(await readdir(other), ["d.pdf"], "another folder, named by its whole path");
		assert.deepEqual([0, 1, 2, 3, 4].map((index) => ended.get(`call_${index}`).isError), [false, false, true, true, false]);
		assert.match(JSON.stringify(ended.get("call_3").result), /Unknown arguments: only/);
		assert.deepEqual(changes.map((change) => change.kind), ["folder", "move", "move", "move", "move"]);
	} finally {
		await rm(root, { recursive: true, force: true });
	}
});

test("real Pi: a script writes the list, one call renames 120 photos, and Undo learns of every one", {
	skip: !cli && "PIPPA_PI_PAYLOAD or PIPPA_PI_CLI not set", timeout: 90_000,
}, async () => {
	const root = await realpath(await mkdtemp(join(tmpdir(), "pippa-list-realpi-")));
	const work = join(root, "work"), photos = join(root, "Pictures"), agent = join(root, "agent");
	for (const dir of [work, photos, agent]) await mkdir(dir, { recursive: true });
	await writeFile(join(agent, "secret.tsv"), "KEY-12345\n");
	for (let i = 1; i <= 120; i++) await writeFile(join(photos, `IMG_${i}.jpg`), `${i}`);
	// Nothing says before that this one may not go: a rule on the file itself.
	const fixed = join(root, "Fest"), sticky = join(root, "Bleibt");
	for (const dir of [fixed, sticky]) {
		await mkdir(dir);
		for (const name of ["a.txt", "b.txt", "c.txt"]) await writeFile(join(dir, name), name);
		execFileSync("/bin/chmod", ["+a", "everyone deny delete", join(dir, "b.txt")]);
	}
	// Here the same rule holds for every new folder, so the one made on the way cannot go again.
	execFileSync("/bin/chmod", ["+a", "everyone deny delete,directory_inherit,only_inherit", sticky]);
	try {
		const { ended, changes } = await run(root, work, "bash,move_files", [
			["bash", { command: `cd ${photos} && for f in *.jpg; do printf '%s\\t%s\\n' "$PWD/$f" "2026-05-01 $f"; done > ${work}/namen.tsv` }],
			["move_files", { list: "namen.tsv" }],
			["move_files", { list: join(agent, "secret.tsv") }],
			["move_files", { list: `${photos}/2026-05-01 IMG_1.jpg\t${agent}/models.json` }],
			["move_files", { list: "namen.tsv", from: photos }],
			["move_files", { folder: photos, groups: [{ into: join(root, "Doppelte"), files: ["2026-05-01 IMG_1.jpg", "2026-05-01 IMG_2.jpg"] }] }],
			...[fixed, sticky].map((folder) => ["move_files", { folder, list: "a.txt\tNeu/a.txt\nb.txt\tNeu/b.txt\nc.txt\tNeu/c.txt" }]),
		]);
		const said = (index) => JSON.stringify(ended.get(`call_${index}`).result);
		assert.equal((await readdir(photos)).filter((name) => /^2026-05-01 IMG_\d+\.jpg$/.test(name)).length, 118, said(1));
		assert.match(said(1), /120 renamed in /);
		assert.deepEqual((await readdir(join(root, "Doppelte"))).sort(), ["2026-05-01 IMG_1.jpg", "2026-05-01 IMG_2.jpg"], said(5));
		assert.deepEqual([0, 1, 2, 3, 4, 5, 6, 7].map((index) => ended.get(`call_${index}`).isError), [false, false, true, true, true, false, true, false]);
		assert.deepEqual((await readdir(fixed)).sort(), ["a.txt", "b.txt", "c.txt"], said(6));
		assert.match(said(6), /Not moved: line 2 \(b\.txt\): EACCES.*the move before it was taken back\. Nothing was changed\./);
		// Something is left: no error, so Undo learns of it.
		assert.deepEqual([(await readdir(sticky)).sort(), await readdir(join(sticky, "Neu"))], [["Neu", "a.txt", "b.txt", "c.txt"], []], said(7));
		assert.match(said(7), /New: Neu\/\. Not moved: line 2 \(b\.txt\): EACCES/);
		assert.doesNotMatch(said(7), /Nothing was changed/);
		assert.match(said(2), /this path is protected/);
		assert.match(said(3), /this path is protected/);
		assert.doesNotMatch(said(2) + said(3), /KEY-12345/, "no line of a protected file comes back in an error");
		assert.deepEqual([changes.length, changes.filter((change) => change.kind === "move").length], [124, 122]);
		assert.deepEqual(changes[123], { kind: "folder", file: join(sticky, "Neu") });
		assert.deepEqual(changes[120], { kind: "folder", file: join(root, "Doppelte") });
	} finally {
		execFileSync("/bin/chmod", ["-RN", fixed, sticky]);
		await rm(root, { recursive: true, force: true });
	}
});

test("real Pi: Stop and an end in the middle of many moves leave nothing without a receipt", {
	skip: !cli && "PIPPA_PI_PAYLOAD or PIPPA_PI_CLI not set", timeout: 120_000,
}, async () => {
	const root = await realpath(await mkdtemp(join(tmpdir(), "pippa-stop-realpi-")));
	const work = join(root, "work"), photos = join(root, "Pictures"), names = Array.from({ length: 1000 }, (_, i) => `IMG_${i}.jpg`);
	for (const dir of [work, photos]) await mkdir(dir, { recursive: true });
	for (const name of names) await writeFile(join(photos, name), name);
	await writeFile(join(work, "namen.tsv"), names.map((name) => `${photos}/${name}\t${photos}/Neu/${name}`).join("\n"));
	const list = ["move_files", { list: "namen.tsv" }], there = async () => (await readdir(join(photos, "Neu")).catch(() => [])).length;
	/** Once some of them moved. */
	const midway = (act) => (child) => { const timer = setInterval(async () => { if (await there() > 20) { clearInterval(timer); act(child); } }, 2); };
	const abort = midway((child) => child.stdin.write(JSON.stringify({ id: "stop", type: "abort" }) + "\n"));
	try {
		const stopped = await run(root, work, "move_files", [list], [], {}, abort);
		assert.match(JSON.stringify(stopped.ended.get("call_0").result), /stopped.*were taken back\. Nothing was changed/);
		assert.deepEqual([(await readdir(photos)).length, stopped.changes], [1000, []]);
		const groups = await run(root, work, "move_files", [["move_files", { folder: photos, groups: [{ into: "Neu", files: names }] }]], [], {}, abort);
		const moved = await there();
		assert.ok(moved > 20 && moved < 1000, `${moved} moved`);
		assert.deepEqual([groups.changes.length, groups.changes[0]], [moved + 1, { kind: "folder", file: join(photos, "Neu") }], "Undo knows every one");
		for (const name of await readdir(join(photos, "Neu"))) await rename(join(photos, "Neu", name), join(photos, name));
		await rm(join(photos, "Neu"), { recursive: true });
		const killed = await run(root, work, "move_files", [list], [], {}, midway((child) => child.kill("SIGKILL")));
		assert.deepEqual([killed.ended.size, killed.changes], [0, []]);
		const left = await there();
		assert.ok(left > 20 && left < 998, `${left} moved, and nobody knows`);
		// The person goes on by hand. The next answer hears what went back.
		const hand = names.slice(-2);
		for (const name of hand) await rename(join(photos, name), join(photos, "Neu", name));
		const next = await run(root, work, "list_folder", [["list_folder", { path: photos }]]);
		assert.deepEqual([(await readdir(photos)).sort(), (await readdir(join(photos, "Neu"))).sort()], [[...names.slice(0, -2), "Neu"].sort(), hand]);
		assert.ok(next.asked[0].includes(`Put back where they were: ${left} in ~/Pictures/.`), next.asked[0].slice(-1500));
		const after = await run(root, work, "list_folder", [["list_folder", { path: photos }]]);
		assert.doesNotMatch(after.asked[0], /Put back/, "told once");
		for (const name of hand) await rename(join(photos, "Neu", name), join(photos, name));
		await rm(join(photos, "Neu"), { recursive: true });
		assert.deepEqual((await readdir(join(root, "backups"))).filter((name) => name.startsWith(".moves")), []);
		// What has its receipt stays where it is at the next start.
		const whole = await run(root, work, "move_files", [list]);
		assert.equal(whole.changes.length, 1001);
		assert.deepEqual((await readdir(join(root, "backups"))).filter((name) => name.startsWith(".moves")), []);
		await run(root, work, "list_folder", [["list_folder", { path: photos }]]);
		assert.equal(await there(), 1000);
	} finally {
		await rm(root, { recursive: true, force: true });
	}
});
