// pippa-memory.ts inside a real Pi (`--mode rpc`) with a scripted stand-in model. Skipped unless a Pi CLI is named
// (scripts/bump-pi.sh passes the payload), so a Pi update that changes prompt sections shows up here:
//
//   PIPPA_PI_CLI=<release>/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js \
//   node --experimental-strip-types --test runtime/pippa-tools/real-pi-memory.test.mjs
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { factDigest } from "./pippa-memory.ts";

const payload = process.env.PIPPA_PI_PAYLOAD;
const cli = process.env.PIPPA_PI_CLI
	|| (payload ? join(payload, "release/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js") : undefined);
const node = process.env.PIPPA_PI_NODE || (payload && existsSync(join(payload, "bin/node")) ? join(payload, "bin/node") : process.execPath);
const here = fileURLToPath(new URL(".", import.meta.url));

/** OpenAI-compatible stand-in: "merk dir" → a remember call, anything else → "ok". */
function model(requests) {
	return createServer((req, res) => {
		let body = "";
		req.on("data", (chunk) => (body += chunk));
		req.on("end", () => {
			const json = JSON.parse(body || "{}");
			requests.push(json);
			const messages = json.messages ?? [];
			const last = messages.at(-1) ?? {};
			const text = typeof last.content === "string" ? last.content : JSON.stringify(last.content ?? "");
			const chunk = (delta, finish = null, usage) => `data: ${JSON.stringify({ id: "x", object: "chat.completion.chunk", created: 0, model: "m",
				choices: [{ index: 0, delta, finish_reason: finish }], ...(usage ? { usage } : {}) })}\n\n`;
			const usage = { prompt_tokens: 11000, completion_tokens: 20, total_tokens: 11020 };
			const send = (s) => res.end(s + "data: [DONE]\n\n");
			res.writeHead(200, { "Content-Type": "text/event-stream" });
			if (last.role === "user" && text.includes("merk dir")) {
				send(chunk({ role: "assistant", tool_calls: [{ index: 0, id: "c1", type: "function", function: { name: "remember", arguments: JSON.stringify({ add: "Lives in Köln" }) } }] }) + chunk({}, "tool_calls", usage));
			} else {
				send(chunk({ role: "assistant", content: "ok" }) + chunk({}, "stop", usage));
			}
		});
	});
}

test("real Pi: memory section and remember, the new fact in the next session", { skip: !cli && "PIPPA_PI_CLI not set", timeout: 120_000 }, async () => {
	mkdirSync(join(here, "../../.build"), { recursive: true });
	const root = mkdtempSync(join(here, "../../.build/pippa-memory-realpi-"));
	const home = join(root, "home"), agent = join(home, ".pi/agent"), sessions = join(root, "sessions"), work = join(root, "work");
	for (const dir of [agent, sessions, work]) mkdirSync(dir, { recursive: true });
	const requests = [];
	const server = model(requests).listen(0, "127.0.0.1");
	await new Promise((done) => server.once("listening", done));
	const { port } = server.address();
	writeFileSync(join(agent, "models.json"), JSON.stringify({ providers: { "pippa-local": { baseUrl: `http://127.0.0.1:${port}/v1`, api: "openai-completions",
		apiKey: "x", models: [{ id: "m", name: "M", contextWindow: 16384, maxTokens: 4096 }] } } }));
	const memoryFile = join(root, "memory.md");
	writeFileSync(memoryFile, "- Prefers short answers\n");

	const start = (id, extra = {}) => {
		const env = { ...extra, HOME: home, PATH: process.env.PATH, PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1", PI_TELEMETRY: "0",
			PIPPA_MEMORY_FILE: memoryFile };
		const child = spawn(node, [cli, "--mode", "rpc", "--extension", join(here, "pippa-memory.ts"),
			"--provider", "pippa-local", "--model", "m", "--no-context-files", "--no-approve", "--tools", "read,remember", "--system-prompt", "You are Pippa.",
			"--session-dir", sessions, "--session-id", id], { cwd: work, env, stdio: ["pipe", "pipe", "pipe"] });
		const events = [], waiters = [];
		let buffer = "", n = 0;
		child.stdout.on("data", (data) => {
			buffer += data;
			for (let i; (i = buffer.indexOf("\n")) >= 0;) {
				const line = buffer.slice(0, i); buffer = buffer.slice(i + 1);
				let event; try { event = JSON.parse(line); } catch { continue; }
				events.push(event);
				for (const w of [...waiters]) if (w.test(event)) { waiters.splice(waiters.indexOf(w), 1); w.done(event); }
			}
		});
		const until = (test, ms = 20_000) => events.find(test) ? Promise.resolve(events.find(test)) : new Promise((done, fail) => {
			const timer = setTimeout(() => fail(new Error(`timeout; events: ${events.map((e) => e.type).join(" ")}`)), ms);
			waiters.push({ test, done: (event) => { clearTimeout(timer); done(event); } });
		});
		const send = (command) => { const id = `r${++n}`; child.stdin.write(JSON.stringify({ ...command, id }) + "\n"); return until((e) => e.type === "response" && e.id === id); };
		const settled = (count) => until(() => events.filter((e) => e.type === "agent_settled").length >= count);
		const ask = async (message, count) => { assert.equal((await send({ type: "prompt", message })).success, true); await settled(count); };
		const stop = () => new Promise((done) => { child.once("exit", done); child.stdin.end(); });
		return { events, until, send, ask, stop };
	};

	try {
		const one = start("topic-one");
		await one.ask("merk dir: ich wohne in Köln", 1);
		assert.equal(readFileSync(memoryFile, "utf8"), "- Prefers short answers\n- Lives in Köln\n");
		await one.stop();
		const first = requests[0];
		assert.ok(JSON.stringify(first.messages[0]).includes("Prefers short answers"), "memory section in the system prompt");
		assert.ok((first.tools ?? []).some((t) => t.function?.name === "remember"));

		// A new session: the new fact in the memory section.
		const two = start("topic-two");
		await two.ask("hallo", 1);
		await two.stop();
		assert.ok(JSON.stringify(requests.at(-1).messages[0]).includes("Lives in Köln"));
		// What went along, by digest only.
		const reported = (run) => run.events.filter((e) => e.type === "entry_appended" && e.entry?.customType === "pippa-memory").map((e) => e.entry.data.facts);
		const all = ["Prefers short answers", "Lives in Köln"].map(factDigest);
		assert.deepEqual(reported(two), [all]);

		// The person leaves one fact out of a conversation that already had it: not one request after that holds it.
		const three = start("topic-two", { PIPPA_MEMORY_WITHOUT: factDigest("Lives in Köln") });
		await three.ask("noch etwas", 1);
		await three.ask("und noch etwas", 2);
		await three.stop();
		assert.deepEqual(reported(three), [[all[0]], [all[0]]]);
		for (const request of requests.slice(-2)) {
			const sent = JSON.stringify(request);
			assert.ok(sent.includes("hallo"), "the conversation goes on");
			assert.ok(sent.includes("Prefers short answers"));
			assert.ok(!sent.includes("Lives in Köln"), "a fact left out is not sent again");
		}
		assert.equal(readFileSync(memoryFile, "utf8"), "- Prefers short answers\n- Lives in Köln\n", "it stays saved");

		// Every fact left out: the section goes, too.
		const four = start("topic-two", { PIPPA_MEMORY_WITHOUT: all.join(",") });
		await four.ask("weiter", 1);
		await four.stop();
		assert.deepEqual(reported(four), [[]]);
		const last = JSON.stringify(requests.at(-1));
		assert.ok(!last.includes("Prefers short answers") && !last.includes("Lives in Köln"));
	} finally {
		server.close();
	}
});
