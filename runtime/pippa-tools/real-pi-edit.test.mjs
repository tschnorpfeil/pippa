// Pi's own `edit` and `write` behind Pippa's guard, with the real Pi: a file that is not UTF-8 stays byte for byte, an
// ordinary one changes and keeps a copy. A private agent folder and made-up files only.
//
//   PIPPA_PI_CLI=<release>/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js \
//   node --experimental-strip-types --test runtime/pippa-tools/real-pi-edit.test.mjs
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const payload = process.env.PIPPA_PI_PAYLOAD;
const cli = process.env.PIPPA_PI_CLI || (payload && join(payload, "release/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"));
const node = process.env.PIPPA_PI_NODE || (payload && existsSync(join(payload, "bin/node")) ? join(payload, "bin/node") : process.execPath);
const here = fileURLToPath(new URL(".", import.meta.url));

test("real Pi: edit and write refuse a file that is not UTF-8 instead of destroying it", {
	skip: !cli && "PIPPA_PI_PAYLOAD or PIPPA_PI_CLI not set", timeout: 90_000,
}, async () => {
	const root = await mkdtemp(join(tmpdir(), "pippa-edit-realpi-"));
	const agent = join(root, "agent"), work = join(root, "work");
	for (const dir of [agent, work, join(root, "backups")]) await mkdir(dir, { recursive: true });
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
	const child = spawn(node, ["--import", failing, cli, "--mode", "rpc", "--no-context-files", "--no-approve", "--no-extensions", "--no-skills", "--no-session",
		...["pippa-tools.ts", "pippa-assist.ts"].flatMap((name) => ["--extension", join(here, name)]),
		"--tools", "read,edit,write", "--system-prompt", "You are a scripted test.", "--provider", "pippa-local", "--model", "m"], {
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
		assert.equal(changes[1].sha256, createHash("sha256").update(await readFile(half)).digest("hex"), "what is on disk, not what was meant to be");
		assert.match(changes[0].sha256, /^[0-9a-f]{64}$/, "what Pippa wrote is named, so a later edit can tell the person's save apart");
	} finally {
		child.kill();
		server.closeAllConnections();
		server.close();
		await rm(root, { recursive: true, force: true });
	}
});
