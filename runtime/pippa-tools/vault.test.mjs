// The Vault's numbers never leave this Mac in a request to an AI (vault.ts, transport.ts), with a stand-in for the app and
// no model. What counts as a complete number is the app's to say (VaultFilter.swift, PippaChecks).
//
//   node --experimental-strip-types --test runtime/pippa-tools/vault.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";

const { vaultFilter, misplacedVault, WITHHELD } = await import("./vault.ts");
const { guardFetch } = await import("./transport.ts");

const NUMBER = "DE89370400440532013000", token = "ab".repeat(32), url = "http://127.0.0.1:5123/mcp";
const env = { PIPPA_MCP_URL: url, PIPPA_MCP_TOKEN: token };

/** The app: takes the number out as VaultFilter would, for the one spelling these tests use. */
function app({ active = true, broken = false } = {}) {
	const calls = [];
	return { calls, async send(to, init) {
		const { method, params } = JSON.parse(init.body);
		calls.push({ to, method, texts: params.texts, key: init.headers.Authorization });
		if (broken) throw new Error("gone");
		return new Response(JSON.stringify({ jsonrpc: "2.0", id: 1, result: { active, texts: params.texts.map((text) => active ? text.replaceAll(NUMBER, "[Vault IBAN]") : text) } }));
	} };
}

const picture = "iVBOR" + NUMBER + "abc";
const payload = () => ({
	model: "m", max_tokens: 9000, system: [{ type: "text", text: `Notes: ${NUMBER}` }],
	messages: [
		{ role: "user", content: `My file says ${NUMBER}` },
		{ role: "assistant", tool_calls: [{ id: "call_1", function: { name: "bash", arguments: JSON.stringify({ command: `echo ${NUMBER}` }) } }] },
		{ role: "tool", tool_call_id: "call_1", content: [{ type: "text", text: `${NUMBER}\nfertig` }] },
		{ role: "user", content: [{ type: "image", source: { type: "base64", media_type: "image/png", data: picture } }, { type: "image_url", image_url: { url: `data:image/png;base64,${picture}` } }] },
	],
});

test("every text of a request is cleaned: system prompt, earlier turns, tool calls and results; pictures and numbers stay", async () => {
	const pippa = app(), filter = vaultFilter(env, pippa.send);
	const sent = await filter.cleanPayload(payload());
	assert.equal(JSON.stringify(sent).split(NUMBER).length - 1, 2, "only the two pictures");
	assert.equal(sent.messages[3].content[0].source.data, picture);
	assert.equal(sent.messages[2].content[0].text, "[Vault IBAN]\nfertig");
	assert.equal(sent.max_tokens, 9000);
	assert.equal(sent.messages[1].tool_calls[0].id, "call_1");
	assert.ok(pippa.calls.every((call) => call.to === url && call.method === "pippa/clean" && call.key === `Bearer ${token}`));
	assert.ok(pippa.calls.every((call) => call.texts.every((text) => /\p{N}/u.test(text))), "a text without a digit stays here");
});

test("nothing in the Vault: the request stays as it is, and its texts are not sent around", async () => {
	const pippa = app({ active: false });
	assert.deepEqual(await vaultFilter(env, pippa.send).cleanPayload(payload()), payload());
	assert.deepEqual(pippa.calls.map((call) => call.texts), [[]]);
});

test("the app does not answer: no text that could hold a number goes out", async () => {
	const sent = await vaultFilter(env, app({ broken: true }).send).cleanPayload(payload());
	assert.equal(sent.messages[0].content, WITHHELD);
	assert.equal(sent.messages[2].content[0].text, WITHHELD);
	assert.equal(sent.messages[1].tool_calls[0].id, "call_1", "short names keep the request whole");
});

test("a request that Pi makes without its event is cleaned in fetch; the app's own address is left alone", async () => {
	const sent = [], filter = vaultFilter(env, app().send);
	const fetch = guardFetch(async (to, init) => { sent.push([String(to), init.body]); return new Response("ok"); }, filter.cleanBody);
	await fetch("https://ai.example/v1/chat/completions", { method: "POST", body: JSON.stringify(payload()) });
	await fetch("https://search.example/q", { method: "POST", body: `q=${NUMBER}` });
	await fetch(url, { method: "POST", body: JSON.stringify({ text: NUMBER }) });
	assert.doesNotMatch(JSON.parse(sent[0][1]).messages[0].content, /DE89/);
	assert.equal(sent[1][1], "q=[Vault IBAN]");
	assert.match(sent[2][1], /DE89/);
	const closed = [];
	const shut = guardFetch(async (_to, init) => { closed.push(init.body); return new Response("ok"); }, vaultFilter(env, app({ broken: true }).send).cleanBody);
	await shut("https://ai.example/v1/chat/completions", { method: "POST", body: JSON.stringify(payload()) });
	assert.equal(JSON.parse(closed[0]).messages[0].content, WITHHELD);
});

test("without the app (trial runs) there is no filter", () => { assert.equal(vaultFilter({}), undefined); });

test("a placeholder in a file, a command or a search is refused; in browse the app decides", () => {
	assert.match(misplacedVault({ command: "echo '{{vault:IBAN}}' > a.txt" }), /only work as the text of a field/);
	assert.match(misplacedVault({ content: "IBAN: {{ Vault : IBAN }}" }), /only work/);
	assert.equal(misplacedVault({ command: "ls" }), undefined);
	assert.equal(misplacedVault(undefined), undefined);
});

test("Pippa's tools install both doors before Pi's first request, also for an online AI, and refuse the placeholder", async () => {
	const before = { ...process.env }, own = globalThis.fetch;
	try {
		for (const extra of [{}, { PIPPA_EGRESS: "online", PIPPA_EGRESS_TOOLS: "ask" }, { PIPPA_READ_ONLY: "1" }]) {
			const pippa = app();
			Object.defineProperty(globalThis, "fetch", { value: pippa.send, writable: true, configurable: true });
			Object.assign(process.env, env, extra);
			let load;
			try { load = (await import("./pippa-tools.ts")).default; }
			catch (error) { if (String(error).includes("pi-coding-agent")) return; throw error; }
			const handlers = {};
			load({ on: (name, handler) => { (handlers[name] ??= []).push(handler); }, registerTool() {}, registerCommand() {}, appendEntry() {} });
			let sent = payload();
			for (const handler of handlers.before_provider_request) sent = (await handler({ payload: sent })) ?? sent;
			assert.doesNotMatch(sent.messages[0].content, /DE89/, JSON.stringify(extra));
			const block = handlers.tool_call.map((handler) => handler({ toolName: "write", input: { path: "a", content: "{{vault:IBAN}}" } }, {})).find(Boolean);
			assert.equal(block?.block, true);
			for (const name of Object.keys(extra)) delete process.env[name];
		}
	} finally {
		Object.defineProperty(globalThis, "fetch", { value: own, writable: true, configurable: true });
		for (const name of Object.keys(process.env)) if (!(name in before)) delete process.env[name];
	}
});
