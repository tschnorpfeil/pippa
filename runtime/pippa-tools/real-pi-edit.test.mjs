// Pi's own `edit` and `write` behind Pippa's guard, with the real Pi: a file that is not UTF-8 stays byte for byte, an
// ordinary one changes and keeps a copy. And `move_files` with the arguments models really write. A private agent folder and made-up files only.
//
//   PIPPA_PI_CLI=<release>/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js \
//   node --experimental-strip-types --test runtime/pippa-tools/real-pi-edit.test.mjs
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, readdir, readFile, realpath, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const payload = process.env.PIPPA_PI_PAYLOAD;
const cli = process.env.PIPPA_PI_CLI || (payload && join(payload, "release/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"));
const node = process.env.PIPPA_PI_NODE || (payload && existsSync(join(payload, "bin/node")) ? join(payload, "bin/node") : process.execPath);
const here = fileURLToPath(new URL(".", import.meta.url));

/** The real Pi makes exactly these tool calls. What came of each, and what Pippa noted for Undo. */
async function run(root, work, tools, calls, imports = []) {
	const agent = join(root, "agent");
	await mkdir(agent, { recursive: true });
	let requests = 0;
	const server = createServer((req, res) => {
		req.on("data", () => {});
		req.on("end", () => {
			res.writeHead(200, { "Content-Type": "text/event-stream" });
			const chunk = (delta, finish_reason) => `data: ${JSON.stringify({ id: "x", object: "chat.completion.chunk", created: 0, model: "m",
				choices: [{ index: 0, delta, finish_reason }] })}\n\n`;
			if (++requests === 1) {
				res.write(chunk({ role: "assistant", tool_calls: calls.map(([name, args], index) =>
					({ index, id: `call_${index}`, type: "function", function: { name, arguments: JSON.stringify(args) } })) }, null));
				res.write(chunk({}, "tool_calls"));
			} else res.write(chunk({ role: "assistant", content: "done" }, "stop"));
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
			PI_TELEMETRY: "0", PIPPA_BACKUP_DIR: join(root, "backups") }, stdio: ["pipe", "pipe", "pipe"],
	});
	try {
		const ended = new Map(), changes = [];
		let buffer = "", stderr = "";
		child.stderr.on("data", (data) => { stderr += data; });
		await new Promise((resolve, reject) => {
			const timer = setTimeout(() => reject(new Error(`No answer: ${stderr.slice(-1500)}`)), 60_000);
			child.stdout.on("data", (data) => {
				buffer += data;
				for (let end; (end = buffer.indexOf("\n")) >= 0;) {
					let event; try { event = JSON.parse(buffer.slice(0, end)); } catch { event = undefined; }
					buffer = buffer.slice(end + 1);
					if (event?.type === "tool_execution_end") ended.set(event.toolCallId, event);
					if (event?.type === "entry_appended" && event.entry.customType === "pippa-change") changes.push(...event.entry.data.changes);
					if (event?.type === "agent_settled") { clearTimeout(timer); resolve(); }
				}
			});
			child.stdin.write(JSON.stringify({ id: "1", type: "prompt", message: "Go." }) + "\n");
		});
		return { ended, changes };
	} finally {
		child.kill();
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
	// A disk that fills up halfway: half of the new text lands, then the write fails.
	const failing = join(root, "failing.mjs");
	await writeFile(failing, `import fs from "node:fs/promises"; import { syncBuiltinESMExports } from "node:module";
const write = fs.writeFile;
fs.writeFile = async (path, data, ...rest) => {
	if (!String(path).endsWith("Halb.txt")) return write(path, data, ...rest);
	await write(path, String(data).slice(0, String(data).length / 2), ...rest);
	throw new Error("ENOSPC: no space left on device");
};
syncBuiltinESMExports();
`);
	const calls = [
		["edit", { path: latin, edits: [{ oldText: "Preis 10", newText: "Preis 12" }] }],
		["write", { path: other, content: "Preis 12\n" }],
		["edit", { path: good, edits: [{ oldText: "Preis 10", newText: "Preis 12" }] }],
		["write", { path: half, content: "neu neu neu neu\n" }],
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
		const noted = (path) => changes.find((change) => change.file.endsWith(path)).sha256;
		assert.equal(noted("Halb.txt"), createHash("sha256").update(await readFile(half)).digest("hex"), "what is on disk, not what was meant to be");
		assert.match(noted("Gut.txt"), /^[0-9a-f]{64}$/, "what Pippa wrote is named, so a later edit can tell the person's save apart");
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
	try {
		const { ended, changes } = await run(root, work, "bash,move_files", [
			["bash", { command: `cd ${photos} && for f in *.jpg; do printf '%s\\t%s\\n' "$PWD/$f" "2026-05-01 $f"; done > ${work}/namen.tsv` }],
			["move_files", { list: "namen.tsv" }],
			["move_files", { list: join(agent, "secret.tsv") }],
			["move_files", { list: `${photos}/2026-05-01 IMG_1.jpg\t${agent}/models.json` }],
			["move_files", { list: "namen.tsv", from: photos }],
			["move_files", { folder: photos, groups: [{ into: join(root, "Doppelte"), files: ["2026-05-01 IMG_1.jpg", "2026-05-01 IMG_2.jpg"] }] }],
		]);
		const said = (index) => JSON.stringify(ended.get(`call_${index}`).result);
		assert.equal((await readdir(photos)).filter((name) => /^2026-05-01 IMG_\d+\.jpg$/.test(name)).length, 118, said(1));
		assert.match(said(1), /120 renamed in /);
		assert.deepEqual((await readdir(join(root, "Doppelte"))).sort(), ["2026-05-01 IMG_1.jpg", "2026-05-01 IMG_2.jpg"], said(5));
		assert.deepEqual([0, 1, 2, 3, 4, 5].map((index) => ended.get(`call_${index}`).isError), [false, false, true, true, true, false]);
		assert.match(said(2), /this path is protected/);
		assert.match(said(3), /this path is protected/);
		assert.doesNotMatch(said(2) + said(3), /KEY-12345/, "no line of a protected file comes back in an error");
		assert.deepEqual([changes.length, changes.filter((change) => change.kind === "move").length], [123, 122]);
		assert.deepEqual(changes[120], { kind: "folder", file: join(root, "Doppelte") });
	} finally {
		await rm(root, { recursive: true, force: true });
	}
});
