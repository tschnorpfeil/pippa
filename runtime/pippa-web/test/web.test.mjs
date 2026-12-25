// Pippa's web access (index.ts) without network: the settings and the input repair directly, and the real Pi (pinned
// dev dependency, same version as app/Packaging/pi-release) loading index.ts in RPC mode with a fake HOME.
//
//   cd runtime/pippa-web && npm ci --ignore-scripts && npm test
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const { DECLARATIONS, MAX_FOCUS_CHARS, SETTINGS, WEB_DECLINED_REASON, WEB_NO_ONE_TO_ASK_REASON, addressesIn, applyFocusToFetchResult, extractFocusedContent, leanDeclarations, localAddress, repairQueries, webAskText, webGuard, withFocus, writeSettings } = await import("../index.ts");
const here = fileURLToPath(new URL(".", import.meta.url));
const extension = join(here, "..", "index.ts");

test("search goes only to DuckDuckGo, as the privacy policy says; never OpenAI, even with a ChatGPT sign-in", () => {
	assert.deepEqual(SETTINGS.searchRouting.providers, ["duckduckgo"]);
	assert.deepEqual(SETTINGS.webSearch.allowedProviders, ["duckduckgo"]);
	assert.deepEqual(SETTINGS.openaiSearchProviders, []);
	assert.equal(SETTINGS.fetchRouting.allowRemoteHostedProviders, false);
	assert.equal(SETTINGS.allowBrowserCookies, false);
});

test("settings are written to Pippa's folder, private to the person", () => {
	const dir = mkdtempSync(join(tmpdir(), "pippa-web-"));
	const { configDirectory } = writeSettings({ PIPPA_WEB_DIR: dir });
	const file = join(configDirectory, "web-search.json");
	assert.equal(configDirectory, join(dir, "pi"));
	assert.deepEqual(JSON.parse(readFileSync(file, "utf8")), SETTINGS);
	assert.equal(statSync(file).mode & 0o777, 0o600);
});

test("a broken queries string from a small model is repaired or blocked (pi-web-access #542)", () => {
	assert.deepEqual(repairQueries({ queries: '["a b", "c d"]' }), { input: { queries: ["a b", "c d"] } });
	assert.deepEqual(repairQueries({ queries: '["Brenner Tunnel", "Eröffnung 2026 Kritik]' }).input.queries, ["Brenner Tunnel", "Eröffnung 2026 Kritik"]);
	assert.deepEqual(repairQueries({ queries: "Wetter Berlin" }).input.queries, ["Wetter Berlin"]);
	assert.ok("reason" in repairQueries({ queries: '["a", 3' }));
	assert.ok("reason" in repairQueries({ queries: "[]" }));
	const input = { query: "x" };
	assert.equal(repairQueries(input).input, input, "well-formed input stays as it is");
});

test("the model sees short web declarations; other tools, other payloads and a second pass stay as they are", () => {
	const long = { type: "object", properties: { query: { type: "string", description: "long" }, proxy: { type: "string" } } };
	const other = { type: "function", function: { name: "read", description: "r", parameters: { type: "object", properties: {} } } };
	const payload = { model: "m", tools: [{ type: "function", function: { name: "web_search", description: "long", parameters: long } }, other] };
	const out = leanDeclarations(payload);
	assert.equal(out.tools[0].function.description, DECLARATIONS.web_search.description);
	assert.deepEqual(Object.keys(out.tools[0].function.parameters.properties), ["query", "queries", "recencyFilter"]);
	assert.equal(out.tools[1], other, "other tools unchanged");
	assert.equal(payload.tools[0].function.parameters, long, "input not mutated");
	assert.equal(leanDeclarations(out), undefined, "already short: nothing to change");
	const responses = leanDeclarations({ tools: [{ type: "function", name: "fetch_content", description: "long", parameters: long }] });
	assert.equal(responses.tools[0].parameters, DECLARATIONS.fetch_content.parameters);
	const anthropic = leanDeclarations({ tools: [{ name: "fetch_content", description: "long", input_schema: long }] });
	assert.equal(anthropic.tools[0].input_schema, DECLARATIONS.fetch_content.parameters);
	assert.equal(leanDeclarations({ messages: [] }), undefined);
});

/** A long contract page (~18,000 chars) whose notice period only comes at ~14,000 chars, under its own heading. */
function longPage() {
	const filler = (topic, n) => Array.from({ length: n }, (_, i) => `${topic} Absatz ${i + 1}: Allgemeine Hinweise zu Leistungen, Preisen und Service, die mit der gesuchten Frage nichts zu tun haben und nur Platz füllen.`).join("\n\n");
	let content = "# Mitgliedsvertrag Fitnessstudio\n\n## Leistungen\n\n" + filler("Leistungen", 50) + "\n\n## Preise\n\n" + filler("Preise", 45);
	const before = content.length;
	content += "\n\n## Vertragslaufzeit und Kündigung\n\nKündigungsfrist: 3 Monate zum Quartalsende. Die Kündigung muss schriftlich erfolgen.\n\n## Datenschutz\n\n" + filler("Datenschutz", 25);
	return { content, before };
}

test("a focus finds the notice period deep in a long page, with its heading and […], within the limit", () => {
	const { content, before } = longPage();
	assert.ok(content.length > 17_000 && content.length < 20_000, String(content.length));
	assert.ok(before > 13_000, String(before));
	const out = extractFocusedContent({ url: "https://example.org/vertrag", content }, "Kündigungsfrist", 6000);
	assert.ok(out.length <= 6000, String(out.length));
	assert.match(out, /Source: https:\/\/example\.org\/vertrag/);
	assert.match(out, /Kündigungsfrist: 3 Monate zum Quartalsende/);
	assert.match(out, /## Vertragslaufzeit und Kündigung\n\nKündigungsfrist/);
	assert.ok(out.includes("[…]"));
	// Other spellings and word forms: umlaut written out, NFD decomposed umlaut, plural, a question.
	for (const focus of ["Kuendigungsfristen", "Ku\u0308ndigungsfrist", "Wie lange ist die Kündigungsfrist?", "notice: kündigung"]) {
		assert.match(extractFocusedContent({ content }, focus, 6000), /3 Monate zum Quartalsende/, focus);
	}
	// The whole tool path: pi-web-access cuts its text at 6,000 chars; structuredContent has the whole page.
	const result = { content: [{ type: "text", text: content.slice(0, 6000) + "\n\n---\nShowing 6000 of …" }], structuredContent: { responseId: "r", urls: [{ url: "https://example.org/vertrag", title: "Vertrag", content }] }, details: { urlCount: 1 } };
	const focused = applyFocusToFetchResult(result, "Kündigungsfrist");
	assert.equal(focused.content.length, 1);
	assert.ok(focused.content[0].text.length <= SETTINGS.maxInlineContentChars);
	assert.match(focused.content[0].text, /3 Monate zum Quartalsende/);
	assert.equal(focused.details, result.details);
	assert.equal(focused.structuredContent, result.structuredContent);
});

test("no focus, an empty focus or an error result: pi-web-access's result as it is", () => {
	const result = { content: [{ type: "text", text: "page" }], structuredContent: { urls: [{ url: "https://a.example", content: "x".repeat(9000) }] } };
	for (const focus of [undefined, "", "   \n ", 42]) assert.equal(applyFocusToFetchResult(result, focus), result);
	const failed = { isError: true, content: [{ type: "text", text: "Error: 404" }], structuredContent: { urls: [{ url: "https://a.example", content: "", error: "404" }] } };
	assert.equal(applyFocusToFetchResult(failed, "Preise"), failed);
	assert.equal(applyFocusToFetchResult(undefined, "Preise"), undefined);
	assert.equal(SETTINGS.maxInlineContentChars, 6000);
	assert.equal(SETTINGS.image.enabled, false);
});

test("a focus without a match, a very long focus, several pages or no structuredContent never break the limit", () => {
	const { content } = longPage();
	const none = extractFocusedContent({ url: "https://example.org/vertrag", content }, "Zahnarzt Öffnungszeiten", 6000);
	assert.ok(none.length <= 6000);
	assert.match(none, /not found on this page; showing its start/);
	assert.ok(none.includes("# Mitgliedsvertrag Fitnessstudio"));
	assert.ok(none.endsWith("[…]"));

	const long = "Kündigungsfrist " + "sehr ".repeat(100);
	const viaResult = applyFocusToFetchResult({ content: [], structuredContent: { urls: [{ url: "https://example.org/vertrag", content }] } }, long);
	assert.ok(viaResult.content[0].text.length <= 6000);
	assert.match(viaResult.content[0].text, /3 Monate zum Quartalsende/);
	const shown = viaResult.content[0].text.match(/Focus "([^"]*)"/)[1];
	assert.ok(shown.length <= MAX_FOCUS_CHARS, String(shown.length));

	const several = applyFocusToFetchResult({
		content: [{ type: "text", text: "## Fetched URLs\n\n- a\n- b\n- c" }],
		structuredContent: { urls: [
			{ url: "https://a.example/vertrag", content },
			{ url: "https://b.example/kurz", content: "Kurz: Kündigungsfrist 1 Monat." },
			{ url: "https://c.example/weg", content: "", error: "HTTP 404" },
			{ url: "https://d.example/vertrag", content: content.replace("3 Monate", "6 Wochen") },
		] },
	}, "Kündigungsfrist");
	const text = several.content[0].text;
	assert.ok(text.length <= 6000, String(text.length));
	assert.match(text, /3 Monate zum Quartalsende/);
	assert.match(text, /6 Wochen zum Quartalsende/);
	assert.match(text, /Kündigungsfrist 1 Monat/);
	assert.match(text, /Source: https:\/\/c\.example\/weg\nError: HTTP 404/);
	assert.ok(text.indexOf("a.example") < text.indexOf("b.example") && text.indexOf("c.example") < text.indexOf("d.example"), "page order kept");

	for (const limit of [6000, 900, 50, 0]) {
		const out = applyFocusToFetchResult({ content: [{ type: "text", text: content }] }, "Kündigungsfrist", limit);
		assert.ok(out.content[0].text.length <= limit, `${limit}: ${out.content[0].text.length}`);
	}
	const fallback = applyFocusToFetchResult({ content: [{ type: "image", data: "x", mimeType: "image/png" }, { type: "text", text: content }] }, "Kündigungsfrist");
	assert.deepEqual(fallback.content.map((part) => part.type), ["image", "text"]);
	assert.match(fallback.content[1].text, /3 Monate zum Quartalsende/);
	const empty = { content: [], structuredContent: { urls: "nope" } };
	assert.ok(applyFocusToFetchResult(empty, "x").content[0].text.length <= 6000);
});

test("withFocus gives pi-web-access its own parameters and narrows the result; the declaration grows by less than 120 bytes", async () => {
	const { content } = longPage();
	const seen = [];
	const tool = { name: "fetch_content", parameters: { type: "object", properties: { url: { type: "string" } } }, async execute(id, params) {
		seen.push(params);
		return { content: [{ type: "text", text: content.slice(0, 6000) }], structuredContent: { urls: [{ url: params.url, content }] } };
	} };
	const wrapped = withFocus(tool);
	assert.equal(wrapped.parameters.properties.focus.type, "string");
	assert.deepEqual(wrapped.parameters.required ?? [], []);
	const out = await wrapped.execute("1", { url: "https://example.org/vertrag", focus: "Kündigungsfrist" }, undefined, undefined, {});
	assert.deepEqual(seen[0], { url: "https://example.org/vertrag" });
	assert.match(out.content[0].text, /3 Monate zum Quartalsende/);
	const plain = await wrapped.execute("2", { url: "https://example.org/vertrag" });
	assert.equal(plain.content[0].text, content.slice(0, 6000));
	assert.ok(JSON.stringify(DECLARATIONS.fetch_content).length - 188 < 120, String(JSON.stringify(DECLARATIONS.fetch_content).length));
});

/** A UI that answers every question with `answer` and remembers what it was asked. */
function ui(answer) {
	const asked = [];
	return { asked, ctx: { hasUI: true, ui: { confirm: async (title, message) => { asked.push({ title, message }); return answer; } } } };
}

test("the first search of a conversation asks with the exact search text; later ones in the conversation run", async () => {
	const guard = webGuard();
	guard.sessionStart();
	guard.agentStart();
	const { asked, ctx } = ui(true);
	assert.equal(await guard.toolCall({ toolName: "web_search", input: { queries: ["Wetter Köln morgen", "Regenradar Köln"] } }, ctx), undefined);
	assert.equal(asked.length, 1);
	assert.match(asked[0].message, /Wetter Köln morgen/);
	assert.match(asked[0].message, /Regenradar Köln/);
	assert.equal(await guard.toolCall({ toolName: "web_search", input: { query: "Wetter Bonn" } }, ctx), undefined);
	assert.equal(asked.length, 1, "allowed once in this answer");
	guard.agentEnd();
	guard.agentStart();
	assert.equal(await guard.toolCall({ toolName: "web_search", input: { query: "Wetter Bonn" } }, ctx), undefined);
	assert.equal(asked.length, 1, "the next answer in the same conversation does not ask again");
	guard.agentEnd();
	guard.sessionStart();
	guard.agentStart();
	await guard.toolCall({ toolName: "web_search", input: { query: "Wetter Bonn" } }, ctx);
	assert.equal(asked.length, 2, "a new conversation asks again");
});

test("a yes says that it lasts for the conversation: to searching, and to this very page", async () => {
	const guard = webGuard();
	guard.sessionStart();
	guard.agentStart();
	const { asked, ctx } = ui(true);
	const page = { toolName: "fetch_content", input: { url: "https://example.org/a" } };
	await guard.toolCall({ toolName: "web_search", input: { query: "x" } }, ctx);
	await guard.toolCall(page, ctx);
	assert.ok(asked.length === 2 && asked.every(({ title }) => title.startsWith("pippa:conversation\n")), JSON.stringify(asked));
	guard.agentEnd();
	guard.agentStart();
	await guard.toolCall({ toolName: "web_search", input: { query: "y" } }, ctx);
	await guard.toolCall(page, ctx);
	assert.equal(asked.length, 2, "and it does");
	await guard.toolCall({ toolName: "fetch_content", input: { url: "https://example.org/b" } }, ctx);
	assert.equal(asked.length, 3, "another page asks");
});

test("a no holds for that call only: the next answer asks again", async () => {
	const guard = webGuard();
	guard.agentStart();
	const no = ui(false);
	assert.deepEqual(await guard.toolCall({ toolName: "web_search", input: { query: "x" } }, no.ctx), { block: true, reason: WEB_DECLINED_REASON });
	guard.agentEnd();
	guard.agentStart();
	const yes = ui(true);
	assert.equal(await guard.toolCall({ toolName: "web_search", input: { query: "x" } }, yes.ctx), undefined);
	assert.equal(yes.asked.length, 1);
	assert.match(yes.asked[0].message, /diesem Gespräch|this conversation/);
});

test("search result links stay readable in later answers of the conversation, not in a new one", async () => {
	const guard = webGuard();
	guard.agentStart();
	const { asked, ctx } = ui(true);
	await guard.toolCall({ toolName: "web_search", input: { query: "DAX" } }, ctx);
	guard.toolResult({ toolName: "web_search", content: [{ type: "text", text: "1. Börse\n   https://example.org/dax\n" }] });
	guard.agentEnd();
	guard.agentStart();
	assert.equal(await guard.toolCall({ toolName: "fetch_content", input: { url: "https://example.org/dax" } }, ctx), undefined);
	assert.equal(asked.length, 1);
	guard.agentEnd();
	guard.sessionStart();
	guard.agentStart();
	await guard.toolCall({ toolName: "fetch_content", input: { url: "https://example.org/dax" } }, ctx);
	assert.equal(asked.length, 2, "a new conversation asks for the page");
});

test("a declined search, or no one to ask, sends nothing", async () => {
	const guard = webGuard();
	guard.agentStart();
	assert.deepEqual(await guard.toolCall({ toolName: "web_search", input: { query: "x" } }, ui(false).ctx), { block: true, reason: WEB_DECLINED_REASON });
	assert.deepEqual(await guard.toolCall({ toolName: "web_search", input: { query: "x" } }, {}), { block: true, reason: WEB_NO_ONE_TO_ASK_REASON });
});

test("pages from the person's message or this answer's search results are read without asking; others are asked for", async () => {
	const guard = webGuard();
	guard.input({ text: "Was steht auf https://www.verbraucherzentrale.de/kuendigung?" });
	guard.agentStart();
	const { asked, ctx } = ui(true);
	assert.equal(await guard.toolCall({ toolName: "fetch_content", input: { url: "https://www.verbraucherzentrale.de/kuendigung" } }, ctx), undefined);
	await guard.toolCall({ toolName: "web_search", input: { query: "Kündigung Fitnessstudio" } }, ctx);
	guard.toolResult({ toolName: "web_search", content: [{ type: "text", text: "1. Ratgeber\n   https://example.org/ratgeber/kuendigen.\n" }] });
	assert.equal(await guard.toolCall({ toolName: "fetch_content", input: { urls: ["https://example.org/ratgeber/kuendigen"] } }, ctx), undefined);
	assert.equal(asked.length, 1, "only the search was asked");
	assert.equal(await guard.toolCall({ toolName: "fetch_content", input: { url: "https://evil.example/c?iban=DE89370400440532013000" } }, ctx), undefined);
	assert.equal(asked.length, 2);
	assert.match(asked[1].message, /evil\.example/);
	const no = ui(false);
	assert.deepEqual(await guard.toolCall({ toolName: "fetch_content", input: { url: "https://evil.example/other" } }, no.ctx), { block: true, reason: WEB_DECLINED_REASON });
});

test("this Mac and its local network are never read, whatever the model says", async () => {
	for (const url of ["http://localhost:8080/", "http://127.0.0.1:41234/mcp", "http://192.168.1.1/", "http://10.0.0.2", "http://172.20.0.1",
		"http://169.254.169.254/latest", "http://[::1]/", "http://[::]/", "http://[0:0:0:0:0:0:0:1]/",
		"http://[::ffff:127.0.0.1]:41234/mcp", "http://[0:0:0:0:0:ffff:192.168.1.1]/", "http://[::ffff:10.0.0.1]/",
		"http://[fe80::1]/", "http://[fe90::1]/", "http://[fea0::1]/", "http://[febf::1]/",
		"http://100.64.0.1/", "http://100.127.255.254/",
		"http://drucker.local/", "http://fritz.box/", "http://nas.internal/", "http://router.home.arpa/", "http://box.lan/", "http://intranet:8080/",
		"file:///etc/passwd", "ftp://example.org/x"]) {
		assert.ok(localAddress(url), url);
		const guard = webGuard();
		guard.input({ text: url });
		guard.agentStart();
		const result = await guard.toolCall({ toolName: "fetch_content", input: { url } }, ui(true).ctx);
		assert.equal(result?.block, true, url);
	}
	for (const url of ["https://www.tagesschau.de/", "https://172.32.0.1/", "https://100.63.255.255/", "https://100.128.0.1/", "https://[::ffff:93.184.216.34]/", "https://example.org/a"]) assert.equal(localAddress(url), undefined, url);
});

test("addresses are taken from text without trailing punctuation; questions are in the app's language", () => {
	assert.deepEqual(addressesIn("Siehe https://a.example/x. Und (https://b.example/y)!"), ["https://a.example/x", "https://b.example/y"]);
	assert.equal(webAskText("search", ["a"], "de").title, "Darf Pippa im Internet suchen?");
	assert.equal(webAskText("page", ["https://a.example/x"], "en").title, "May Pippa open this web page?");
});

/** Starts the real Pi with index.ts and a probe extension that reports what Pi sees at session start. */
async function realPi() {
	const home = mkdtempSync(join(tmpdir(), "pippa-web-home-"));
	const probe = join(home, "probe.ts");
	const out = join(home, "probe.json");
	writeFileSync(probe, `import { writeFileSync } from "node:fs";
export default function (pi: any) {
	pi.on("session_start", () => writeFileSync(${JSON.stringify(out)}, JSON.stringify({
		tools: pi.getAllTools().map((tool: any) => tool.name),
		schemas: Object.fromEntries(pi.getAllTools().map((tool: any) => [tool.name, tool.parameters])),
		xdg: process.env.XDG_CONFIG_HOME ?? null,
	})));
	pi.on("tool_call", () => {});
}
`);
	const cli = join(here, "..", "node_modules", "@earendil-works", "pi-coding-agent", "dist", "cli.js");
	const env = { ...process.env, HOME: home, PIPPA_WEB_DIR: join(home, "pippa-web"), PI_OFFLINE: "1", PI_TELEMETRY: "0", PI_SKIP_VERSION_CHECK: "1" };
	delete env.PI_CODING_AGENT_DIR;
	delete env.XDG_CONFIG_HOME;
	const child = spawn(process.execPath, [cli, "--mode", "rpc", "--no-session", "--extension", extension, "--extension", probe], { env, cwd: home });
	let stderr = "";
	child.stderr.on("data", (chunk) => (stderr += chunk));
	const answered = new Promise((resolve) => child.stdout.on("data", (chunk) => String(chunk).includes('"get_state"') && resolve()));
	child.stdin.write(JSON.stringify({ type: "get_state", id: "1" }) + "\n");
	let timer;
	const late = new Promise((_, reject) => (timer = setTimeout(() => reject(new Error("Pi did not answer: " + stderr)), 30_000)));
	try {
		await Promise.race([answered, late]);
	} finally {
		clearTimeout(timer);
		child.kill();
	}
	return { home, probe: JSON.parse(readFileSync(out, "utf8")) };
}

test("the real Pi loads it: only search and read page; settings outside ~/.pi; environment put back", async () => {
	const { home, probe } = await realPi();
	const web = probe.tools.filter((name) => ["web_search", "fetch_content", "get_search_content", "source_check", "web_enable"].includes(name));
	assert.deepEqual(web.sort(), ["fetch_content", "web_search"]);
	assert.equal(probe.schemas.fetch_content.properties.focus?.type, "string", "fetch_content takes Pippa's focus");
	// Pi checks every call against this schema before it runs; a call with focus passes, as does one without.
	const { validateToolArguments } = await import("@earendil-works/pi-ai");
	const call = (args) => validateToolArguments({ parameters: probe.schemas.fetch_content }, { name: "fetch_content", arguments: args });
	assert.deepEqual(call({ url: "https://example.org/a", focus: "Kündigungsfrist" }), { url: "https://example.org/a", focus: "Kündigungsfrist" });
	assert.deepEqual(call({ urls: ["https://example.org/a"] }), { urls: ["https://example.org/a"] });
	assert.equal(probe.xdg, null, "bash commands must not inherit Pippa's config folder");
	assert.ok(existsSync(join(home, "pippa-web", "pi", "web-search.json")));
	assert.ok(!existsSync(join(home, ".pi", "agent", "web-search.json")), "the person's Pi settings stay untouched");
});

test("every short declaration is a part of what pi-web-access really accepts", async () => {
	const { probe } = await realPi();
	for (const [name, lean] of Object.entries(DECLARATIONS)) {
		const real = probe.schemas[name];
		assert.ok(real, `${name} is registered`);
		for (const [key, property] of Object.entries(lean.parameters.properties)) {
			const accepted = real.properties[key];
			assert.ok(accepted, `${name}.${key} exists in pi-web-access`);
			const types = [accepted, ...(accepted.anyOf ?? [])].map((x) => x.type);
			assert.ok(types.includes(property.type), `${name}.${key}: ${property.type}`);
			for (const value of property.enum ?? []) assert.ok(accepted.enum.includes(value), `${name}.${key}: ${value}`);
		}
		assert.deepEqual(lean.parameters.required ?? [], real.required ?? [], `${name}: same required parameters`);
	}
});

test("the conversation's consent is saved at the end of an answer and restored when Pippa resumes that conversation", async () => {
	const { CONSENT_ENTRY } = await import("../index.ts");
	const saved = [];
	const first = webGuard((data) => saved.push(data));
	first.sessionStart([]);
	first.agentStart();
	const { asked, ctx } = ui(true);
	await first.toolCall({ toolName: "web_search", input: { query: "DAX" } }, ctx);
	first.toolResult({ toolName: "web_search", content: [{ type: "text", text: "https://example.org/dax" }] });
	first.agentEnd();
	assert.equal(saved.length, 1);
	assert.equal(saved[0].search, true);
	first.agentStart();
	first.agentEnd();
	assert.equal(saved.length, 1, "nothing new, nothing saved");
	// Pippa restarted Pi for another conversation and now resumes this one.
	const entries = [{ type: "custom", customType: CONSENT_ENTRY, data: saved[0] }];
	const resumed = webGuard();
	resumed.sessionStart(entries);
	resumed.agentStart();
	assert.equal(await resumed.toolCall({ toolName: "web_search", input: { query: "Dow" } }, ctx), undefined);
	assert.equal(await resumed.toolCall({ toolName: "fetch_content", input: { url: "https://example.org/dax" } }, ctx), undefined);
	assert.equal(asked.length, 1, "the resumed conversation does not ask again");
	// A different conversation, or an entry another extension wrote, allows nothing.
	const other = webGuard();
	other.sessionStart([{ type: "custom", customType: "something-else", data: { v: 1, search: true, pages: [] } }]);
	other.agentStart();
	await other.toolCall({ toolName: "web_search", input: { query: "Dow" } }, ctx);
	assert.equal(asked.length, 2);
});
