// With the real Pi and two loopback servers, an AI and a stand-in for the app: a file with a complete number of the Vault is
// read, a second question follows, and the conversation is summarized. No request to the AI has the number in it.
//
//   PIPPA_PI_PAYLOAD=<payload> node --experimental-strip-types --test runtime/pippa-tools/real-pi-vault.test.mjs
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";

const payload = process.env.PIPPA_PI_PAYLOAD;
const cli = process.env.PIPPA_PI_CLI || (payload && join(payload, "release/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"));
const node = process.env.PIPPA_PI_NODE || (payload && existsSync(join(payload, "bin/node")) ? join(payload, "bin/node") : process.execPath);
const here = process.env.PIPPA_TOOLS_DIR || fileURLToPath(new URL(".", import.meta.url));
const build = join(fileURLToPath(new URL(".", import.meta.url)), "../../.build");
const NUMBER = "DE89370400440532013000";

const listen = (server) => new Promise((resolve) => server.listen(0, "127.0.0.1", () => resolve(`http://127.0.0.1:${server.address().port}`)));
const body = (req) => new Promise((resolve) => { let text = ""; req.on("data", (chunk) => { text += chunk; }); req.on("end", () => resolve(text)); });

test("real Pi: a number of the Vault is in no request to the AI: not the file it read, not the next question, not the summary", {
	skip: !cli && "PIPPA_PI_PAYLOAD or PIPPA_PI_CLI not set", timeout: 60_000,
}, async () => {
	await mkdir(build, { recursive: true });
	const root = await mkdtemp(join(build, "pippa-vault-realpi-"));
	await mkdir(join(root, "agent"), { recursive: true });
	await writeFile(join(root, "konto.txt"), `Konto ${NUMBER}\n` + "Eine Zeile Text dazu.\n".repeat(40));
	const seen = [], asked = [];
	const app = createServer(async (req, res) => {
		const { params } = JSON.parse(await body(req));
		asked.push(params.texts.length);
		res.end(JSON.stringify({ jsonrpc: "2.0", id: 1, result: { active: true, texts: params.texts.map((text) => text.replaceAll(NUMBER, "[Vault IBAN]")) } }));
	});
	const ai = createServer(async (req, res) => {
		const text = await body(req);
		seen.push(text);
		res.writeHead(200, { "Content-Type": "text/event-stream" });
		const chunk = (delta, finish_reason) => res.write(`data: ${JSON.stringify({ id: "f", object: "chat.completion.chunk", created: 0, model: "test", choices: [{ index: 0, delta, finish_reason }] })}\n\n`);
		if (seen.length === 1) {
			chunk({ role: "assistant", tool_calls: [{ index: 0, id: "call_1", type: "function", function: { name: "read", arguments: JSON.stringify({ path: join(root, "konto.txt") }) } }] }, null);
			chunk({}, "tool_calls");
		} else { chunk({ role: "assistant", content: "Fertig." }, null); chunk({}, "stop"); }
		res.end("data: [DONE]\n\n");
	});
	let child;
	try {
		const model = [{ id: "test", name: "Test", contextWindow: 16384, maxTokens: 1024 }];
		await writeFile(join(root, "agent/models.json"), JSON.stringify({ providers: { compatible: { baseUrl: `${await listen(ai)}/v1`, api: "openai-completions", apiKey: "fixture-key", models: model } } }));
		await writeFile(join(root, "agent/settings.json"), JSON.stringify({ compaction: { enabled: true, keepRecentTokens: 1, reserveTokens: 1000 } }));
		child = spawn(node, [cli, "--mode", "rpc", "--no-context-files", "--no-approve", "--no-extensions", "--no-skills", "--extension", join(here, "pippa-tools.ts"),
			"--tools", "read", "--system-prompt", "You are a scripted test.", "--no-session", "--provider", "compatible", "--model", "test"], {
			cwd: root, stdio: ["pipe", "pipe", "pipe"],
			env: { HOME: root, PATH: process.env.PATH, PI_CODING_AGENT_DIR: join(root, "agent"), PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1", PI_TELEMETRY: "0",
				PIPPA_MCP_URL: `${await listen(app)}/mcp`, PIPPA_MCP_TOKEN: "ab".repeat(32) },
		});
		let stderr = "", buffer = "", waiting = () => {};
		child.stderr.on("data", (data) => { stderr += data; });
		child.stdout.on("data", (data) => {
			buffer += data;
			for (let end; (end = buffer.indexOf("\n")) >= 0;) { const line = buffer.slice(0, end); buffer = buffer.slice(end + 1); try { waiting(JSON.parse(line)); } catch { /* not an event */ } }
		});
		const step = (command, isDone) => new Promise((resolve, reject) => {
			const timer = setTimeout(() => reject(new Error(`No end of ${command.type}: ${stderr.slice(-1500)}`)), 20_000);
			waiting = (event) => { if (isDone(event)) { clearTimeout(timer); resolve(event); } };
			child.stdin.write(JSON.stringify({ id: "q", ...command }) + "\n");
		});
		await step({ type: "prompt", message: `Was steht in der Datei? Ich meine ${NUMBER}.` }, (event) => event.type === "agent_settled");
		await step({ type: "prompt", message: "Und noch einmal?" }, (event) => event.type === "agent_settled");
		const turns = seen.length;
		const summary = await step({ type: "compact" }, (event) => event.type === "response" && event.command === "compact");
		assert.equal(summary.success, true, JSON.stringify(summary));
		assert.equal(turns, 3);
		assert.ok(seen.length > turns, "the summary is a request of its own");
		for (const [index, text] of seen.entries()) assert.ok(!text.includes(NUMBER), `request ${index} of ${seen.length} carries the number`);
		assert.ok(seen[1].includes("Konto [Vault IBAN]") && seen.slice(turns).some((text) => text.includes("Konto [Vault IBAN]")));
		assert.ok(asked.length > 0);
	} finally {
		if (child && child.exitCode === null) { child.kill("SIGKILL"); await new Promise((resolve) => child.once("exit", resolve)); }
		for (const server of [app, ai]) { server.closeAllConnections(); await new Promise((resolve) => server.close(resolve)); }
		await rm(root, { recursive: true, force: true });
	}
});
