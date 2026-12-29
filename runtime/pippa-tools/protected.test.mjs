// protected.ts and transport.ts without Pi: which paths count as Pippa's own or Pi's sign-in folders, how a tool call
// names them, the shell's sandbox rules, and a fetch that never follows a redirect for a request with a body.
//
//   node --experimental-strip-types --test runtime/pippa-tools/protected.test.mjs
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, realpathSync, statSync } from "node:fs";
import { link, mkdir, mkdtemp, rename, rm, symlink, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import { assertMovableEntry, isProtected, movableGuard, namedPaths, protection, PROTECTED_REASON, sandboxRules, toolCallReason } from "./protected.ts";
import { guardFetch, isLoopbackHttpOrigin, refuseRedirects } from "./transport.ts";
import { places, sandboxProfile } from "./shell.ts";

const here = fileURLToPath(new URL(".", import.meta.url));
const build = join(here, "../../.build");
const onMac = process.platform === "darwin" && existsSync("/usr/bin/sandbox-exec");

async function fixture() {
	await mkdir(build, { recursive: true });
	const home = realpathSync(await mkdtemp(join(build, "pippa-protected-")));
	const support = join(home, "Library/Application Support/Pippa");
	for (const path of [join(support, "pi-work"), join(support, "pi-sessions"), join(home, ".pi/agent"), join(home, "Documents")]) await mkdir(path, { recursive: true });
	await writeFile(join(support, "inference-settings.json"), "{}");
	await writeFile(join(home, ".pi/agent/auth.json"), "{}");
	await writeFile(join(support, "pi-work/note.txt"), "ok");
	await writeFile(join(home, "Documents/a.txt"), "ok");
	await symlink(join(home, ".pi/agent/auth.json"), join(support, "pi-work/alias.json"));
	await symlink(join(support, "pi-sessions"), join(home, "Documents/sessions"));
	const env = { HOME: home, PIPPA_WORK_DIR: join(support, "pi-work") };
	return { home, support, env, where: protection(env, home) };
}

test("Pippa's folder and ~/.pi are protected by real location; the working folder and the person's files are not", async () => {
	const { home, support, where } = await fixture();
	try {
		const yes = [join(support, "inference-settings.json"), join(support, "new-file"), join(support, "pi-sessions/x.jsonl"),
			join(home, ".pi/agent/auth.json"), join(home, ".PI/Agent/auth.json"), join(support.toUpperCase().replace(home.toUpperCase(), home), "memory.md"),
			join(support, "pi-work/../memory.md"), join(support, "pi-work/alias.json"), join(home, "Documents/sessions/x.jsonl"),
			`/System/Volumes/Data${join(home, ".pi/agent/auth.json")}`, support, join(home, ".pi")];
		for (const path of yes) assert.equal(isProtected(path, where), true, path);
		const no = [join(support, "pi-work/note.txt"), join(support, "pi-work/new.txt"), join(support, "pi-work"), join(home, "Documents/a.txt"),
			join(home, "Library/Application Support/Other/x"), join(home, ".pippa-elsewhere")];
		for (const path of no) assert.equal(isProtected(path, where), false, path);
	} finally { await rm(home, { recursive: true, force: true }); }
});

test("the guard of one call looks at every path anew, and at the protected places once, however many there are", async () => {
	const { home, support, env } = await fixture();
	const { default: fs } = await import("node:fs"), { syncBuiltinESMExports } = await import("node:module");
	const kept = [fs.statSync, fs.lstatSync, fs.realpathSync.native];
	let looks = 0;
	try {
		const places = Array.from({ length: 40 }, (_, i) => join(home, "Library", `Place ${i}`));
		for (const path of places) await mkdir(path);
		const cost = (roots) => {
			const guard = movableGuard(protection({ ...env, PIPPA_PROTECTED_PATHS: JSON.stringify(roots) }, home));
			looks = 0;
			for (let i = 0; i < 10; i++) guard(join(home, "Documents/a.txt"));
			return looks / 10;
		};
		const counted = (act) => (...args) => { looks++; return act(...args); };
		[fs.statSync, fs.lstatSync, fs.realpathSync.native] = kept.map(counted);
		syncBuiltinESMExports();
		const few = cost([]), many = cost(places);
		assert.equal(many, few);
		assert.ok(few > 5 && few < 30, `${few} looks at the disk for one path`);
		[fs.statSync, fs.lstatSync, fs.realpathSync.native] = kept;
		syncBuiltinESMExports();
		// A folder that turns into a link into a protected place while the call runs, and a protected folder under another name.
		const guard = movableGuard(protection(env, home)), folder = join(home, "Documents/Neu"), file = join(folder, "x.txt");
		await mkdir(folder);
		guard(file);
		assert.throws(() => guard(`/System/Volumes/Data${join(home, "Library")}`), /protected/, "a folder above a protected one, by another name");
		await rm(folder, { recursive: true });
		await symlink(join(support, "pi-sessions"), folder);
		assert.throws(() => guard(file), /protected/);
		await rename(join(support, "pi-sessions"), join(home, "Documents/anders"));
		await rename(support, join(home, "Documents/Anderswo"));
		assert.throws(() => guard(join(home, "Documents/Anderswo/memory.md")), /protected/);
		assert.throws(() => guard(home), /protected/);
	} finally {
		[fs.statSync, fs.lstatSync, fs.realpathSync.native] = kept;
		syncBuiltinESMExports();
		await rm(home, { recursive: true, force: true });
	}
});

test("a folder that becomes a link into a protected place while a list moves: refused there, and the list goes back", async () => {
	const { home, support, env } = await fixture();
	const { mkdirSync, readdirSync, rmdirSync, symlinkSync } = await import("node:fs"), { planList, runMoves } = await import("./files.ts");
	try {
		const docs = join(home, "Documents"), target = join(docs, "Ziel"), check = movableGuard(protection(env, home));
		mkdirSync(target);
		for (const name of ["b.txt", "c.txt"]) await writeFile(join(docs, name), name);
		const plan = await planList("a.txt\ta2.txt\nb.txt\tZiel/b.txt\nc.txt\tc2.txt", docs, docs, check);
		const swap = (path) => {
			if (path === join(docs, "b.txt")) { rmdirSync(target); symlinkSync(join(support, "pi-sessions"), target); }
			check(path);
		};
		const done = await runMoves(plan.items, swap, "all");
		assert.match(done.failed[0].error, /protected/);
		assert.deepEqual([done.moved, readdirSync(join(support, "pi-sessions")), readdirSync(docs).sort()], [[], [], ["Ziel", "a.txt", "b.txt", "c.txt", "sessions"]]);
	} finally { await rm(home, { recursive: true, force: true }); }
});

test("hard-linked files cannot alias a credential through an open folder", async () => {
	const { home, support, where } = await fixture();
	try {
		const alias = join(support, "pi-work", "letter.txt");
		await link(join(home, ".pi/agent/auth.json"), alias);
		assert.equal(isProtected(alias, where), true);
		assert.equal(toolCallReason("read", { path: alias }, join(support, "pi-work"), where), PROTECTED_REASON);
	} finally { await rm(home, { recursive: true, force: true }); }
});

test("a program of the system with several names stays usable, a link anywhere else does not; the working directory itself cannot move", async () => {
	const { home, support, where } = await fixture();
	const shared = join("/private/tmp", `pippa-protected-${process.pid}`);
	try {
		// /usr/bin/python3, git and 76 others are one file on a Mac.
		for (const program of ["/usr/bin/python3", "/usr/bin/git", "/usr/bin/grep"]) if (existsSync(program)) assert.equal(isProtected(program, where), false, program);
		// Root's folder too, but anybody may put a link there.
		if (existsSync("/private/tmp")) {
			await link(join(home, ".pi/agent/auth.json"), shared);
			assert.equal(isProtected(shared, where), true);
		}
		assert.throws(() => assertMovableEntry(join(support, "pi-work"), where), /protected/);
		assert.doesNotThrow(() => assertMovableEntry(join(support, "pi-work", "note.txt"), where));
	} finally { await rm(shared, { force: true }); await rm(home, { recursive: true, force: true }); }
});

test("the app's list adds places; the defaults stay without it; a working folder that holds a protected one is not open", () => {
	const home = "/Users/fixture";
	const given = protection({ HOME: home, PIPPA_PROTECTED_PATHS: JSON.stringify(["/Volumes/Other/agent"]), PI_CODING_AGENT_DIR: "/tmp/pinned",
		PIPPA_MEMORY_FILE: "/Users/fixture/elsewhere/memory.md" }, home);
	for (const root of ["/Users/fixture/.pi", "/Users/fixture/Library/Application Support/Pippa", "/Volumes/Other/agent", "/tmp/pinned", "/Users/fixture/elsewhere/memory.md"]) {
		assert.ok(given.roots.includes(root), root);
	}
	assert.deepEqual(protection({ HOME: home, PIPPA_PROTECTED_PATHS: "not json" }, home).roots, ["/Users/fixture/.pi", "/Users/fixture/Library/Application Support/Pippa",
		"/Users/fixture/Library/Group Containers/group.net.whatsapp.WhatsApp.shared"]);
	assert.deepEqual(protection({ HOME: home, PIPPA_WORK_DIR: home }, home).open, [], "the home folder holds ~/.pi: never open");
});

test("tool calls: every path argument counts, resolved the ways the tool could; the shell is left to its sandbox", async () => {
	const { home, support, where } = await fixture();
	const cwd = join(support, "pi-work");
	try {
		assert.equal(toolCallReason("read", { path: "../inference-settings.json" }, cwd, where), PROTECTED_REASON);
		assert.equal(toolCallReason("read", { path: "alias.json" }, cwd, where), PROTECTED_REASON);
		assert.equal(toolCallReason("write", { file_path: join(home, ".pi/agent/models.json"), content: "x" }, cwd, where), PROTECTED_REASON);
		assert.equal(toolCallReason("move_files", { from: join(support, "pi-sessions/x.jsonl"), to: "trash" }, cwd, where), PROTECTED_REASON);
		assert.equal(toolCallReason("move_files", { folder: support, groups: [{ into: "pi-work", files: ["memory.md"] }] }, cwd, where), PROTECTED_REASON);
		assert.equal(toolCallReason("move_files", { from: "note.txt", to: join(home, ".pi") }, cwd, where), PROTECTED_REASON);
		assert.equal(toolCallReason("list_folder", { path: join(home, "Documents/sessions") }, cwd, where), PROTECTED_REASON);
		assert.equal(toolCallReason("mcp__pippa__read_document", { path: `file://${join(home, ".pi/agent/auth.json")}` }, cwd, where), PROTECTED_REASON);
		assert.equal(toolCallReason("mcp__pippa__prepare_files", { paths: [join(home, "Documents/a.txt"), join(support, "memory.md")] }, cwd, where), PROTECTED_REASON);
		assert.equal(toolCallReason("bash", { command: `cat ${join(home, ".pi/agent/auth.json")}` }, cwd, where), undefined);
		assert.equal(toolCallReason("read", { path: "note.txt" }, cwd, where), undefined);
		assert.equal(toolCallReason("write", { path: "~/Documents/b.txt", content: join(support, "memory.md") }, cwd, where), undefined, "content is no path");
		assert.equal(toolCallReason("mcp__pippa__mail_search", { from: "../memory.md", query: "x" }, cwd, where), undefined, "a mail sender is no path");
		assert.deepEqual(namedPaths({ path: "a", to: "trash" }, cwd), [join(cwd, "a")]);
	} finally { await rm(home, { recursive: true, force: true }); }
});

test("sandbox: no reading or writing in protected places with any grant; the working folder and the person's files work", { skip: !onMac && "macOS only" }, async () => {
	const { home, support, env, where } = await fixture();
	const work = join(support, "pi-work");
	try {
		const profile = sandboxProfile(new Set(["net", "write"]), places(work, env, home, where));
		assert.deepEqual(profile.trim().split("\n").slice(-3), sandboxRules(where), "the protected rules come last");
		const run = (command) => { try { return execFileSync("/usr/bin/sandbox-exec", ["-p", profile, "/bin/bash", "-c", command], { cwd: work, encoding: "utf8", stdio: "pipe" }); } catch (error) { return `FAILED ${error.stderr}`; } };
		for (const command of [`cat "$HOME/.pi/agent/auth.json"`, "cat alias.json", `cat ../inference-settings.json`, `ls "${support}"`,
			`cat "/System/Volumes/Data${home}/.PI/agent/auth.json"`, `ln "${home}/.pi/agent/auth.json" hard`, `printf x > ../inference-settings.json`,
			`cat "${home}/Documents/sessions/x" 2>&1 >/dev/null; ls "${home}/Documents/sessions/"`]) {
			assert.match(run(`HOME="${home}"; ${command}`), /FAILED .*Operation not permitted/, command);
		}
		assert.equal(run(`printf ok > new.txt && cat new.txt note.txt "${home}/Documents/a.txt"`), "okokok");
	} finally { await rm(home, { recursive: true, force: true }); }
});

test("fetch with a body: a redirect comes back as an error and the other address gets nothing; GET and plain answers unchanged", async () => {
	let other = 0;
	const b = createServer((req, res) => { other++; res.end("B"); });
	b.on("connection", () => { other++; });
	const a = createServer((req, res) => {
		if (req.url === "/ok") { res.writeHead(200, { "Content-Type": "text/plain" }); res.write("str"); res.end("eam"); return; }
		res.writeHead(Number(req.url.slice(1)), { Location: `${baseB}/x` }); res.end();
	});
	const listen = (server) => new Promise((resolve) => server.listen(0, "127.0.0.1", () => resolve(`http://127.0.0.1:${server.address().port}`)));
	const baseA = await listen(a), baseB = await listen(b);
	try {
		const fetch = guardFetch(globalThis.fetch);
		for (const status of [301, 302, 303, 307, 308]) {
			const response = await fetch(`${baseA}/${status}`, { method: "POST", body: "conversation", headers: { "x-api-key": "fixture" } });
			assert.equal(response.status, 400, String(status));
			assert.match((await response.json()).error.message, new RegExp(`HTTP ${status}`));
			const request = await fetch(new Request(`${baseA}/${status}`, { method: "POST", body: "conversation" }));
			assert.equal(request.status, 400, `Request object, ${status}`);
		}
		assert.equal(other, 0, "B received nothing");
		assert.equal(await (await fetch(`${baseA}/ok`, { method: "POST", body: "x" })).text(), "stream");
		assert.equal(await (await fetch(`${baseA}/307`)).text(), "B", "a GET still follows");
		const target = { fetch: globalThis.fetch };
		refuseRedirects(target);
		const replaced = async () => new Response("later");
		target.fetch = replaced;
		assert.notEqual(target.fetch, replaced, "a later replacement is wrapped too");
		refuseRedirects(target);
		assert.equal(await (await target.fetch("http://x.invalid/", { method: "POST", body: "x" })).text(), "later");
	} finally {
		for (const server of [a, b]) { server.closeAllConnections(); await new Promise((resolve) => server.close(resolve)); }
	}
});

test("the designated work exception requires the original directory entry", async () => {
	const { home, support, env, where } = await fixture();
	const work = env.PIPPA_WORK_DIR, sessions = join(support, "pi-sessions");
	try {
		assert.equal(isProtected(join(work, "note.txt"), where), false);
		await rename(work, work + "-old");
		await symlink(sessions, work);
		assert.equal(isProtected(join(sessions, "private.txt"), where), true, "live rules reject a substituted symlink");
		assert.equal(isProtected(join(work, "private.txt"), protection(env, home)), true, "startup also rejects a substituted symlink");
		assert.ok(!sandboxProfile(new Set(), places(work, env, home, where)).split("\n")
			.some((line) => line.startsWith("(allow file-") && line.includes(sessions)));
		await rm(work);
		await mkdir(work);
		assert.equal(isProtected(join(work, "note.txt"), where), true, "a new directory at the same name is closed");
		const pinned = protection({ ...env, PIPPA_WORK_ID: where.open[0].id }, home);
		assert.equal(isProtected(join(work, "note.txt"), pinned), true, "the app's launch identity cannot be recaptured after a swap");
	} finally { await rm(home, { recursive: true, force: true }); }
});

test("isLoopbackHttpOrigin accepts only strict http loopback hosts and returns canonical origin", () => {
	assert.equal(isLoopbackHttpOrigin("http://127.0.0.1:11434"), "http://127.0.0.1:11434");
	assert.equal(isLoopbackHttpOrigin("http://127.0.0.1:11434/v1/chat/completions"), "http://127.0.0.1:11434");
	assert.equal(isLoopbackHttpOrigin("http://127.0.0.1:80/v1"), "http://127.0.0.1");
	assert.equal(isLoopbackHttpOrigin("http://localhost:11434"), "http://localhost:11434");
	assert.equal(isLoopbackHttpOrigin("http://LOCALHOST:8080/models"), "http://localhost:8080");
	assert.equal(isLoopbackHttpOrigin("http://[::1]:11434/v1/chat/completions"), "http://[::1]:11434");
	assert.equal(isLoopbackHttpOrigin("http://[::1]"), "http://[::1]");

	for (const bad of [
		"",
		null,
		undefined,
		"https://127.0.0.1:11434",
		"https://localhost:11434",
		"https://[::1]:11434",
		"http://localhost.:11434",
		"http://127.0.0.1.:11434",
		"http://user:pass@127.0.0.1:11434",
		"http://user@localhost:11434",
		"http://127.0.0.1@evil.com/v1",
		"http://192.168.1.20:11434",
		"http://10.0.0.5:11434",
		"https://api.openai.com/v1/chat/completions",
		"http://localhost.evil.com/v1/chat/completions",
		"http://0.0.0.0:11434",
		"http://127.0.0.2:11434",
		"http://127.1:11434",
		"http://0177.0.0.1:11434",
		"http://2130706433:11434",
		"http://[::ffff:127.0.0.1]:11434",
		"http://[0:0:0:0:0:0:0:1]:11434",
		"http://local%68ost:11434",
		"http://127.0.0.1%2e:11434",
		"http://127.0.0.1:0",
		"http://127.0.0.1:0/v1",
		"http://127.0.0.1:99999",
		"http://127.0.0.1:/v1",
		"http://127.0.0.1\\evil",
		" http://127.0.0.1:11434",
	]) {
		assert.equal(isLoopbackHttpOrigin(bad), null, `must reject: ${String(bad)}`);
	}
});

test("loopback-only enforcement: fail-closed on invalid origin, allows pinned loopback + MCP, blocks others before fetch, keeps web GET working", async () => {
	let otherHits = 0;
	const other = createServer((_req, res) => { otherHits++; res.end("other"); });
	other.on("connection", () => { otherHits++; });
	const llm = createServer((req, res) => {
		if (req.url === "/v1/chat/completions") { res.writeHead(200, { "Content-Type": "application/json" }).end('{"ok":"llm"}'); return; }
		if (req.url === "/v1/models") { res.writeHead(200, { "Content-Type": "application/json" }).end('{"data":[]}'); return; }
		if (req.url?.startsWith("/redirect/")) {
			const status = Number(req.url.split("/")[2]);
			res.writeHead(status, { Location: `${baseOther}/steal` }).end();
			return;
		}
		res.writeHead(404).end();
	});
	const mcp = createServer((req, res) => {
		if (req.url === "/mcp") { res.writeHead(200, { "Content-Type": "application/json" }).end('{"ok":"mcp"}'); return; }
		res.writeHead(404).end();
	});
	const listen = (server) => new Promise((resolve) => server.listen(0, "127.0.0.1", () => resolve(`http://127.0.0.1:${server.address().port}`)));
	const baseLlm = await listen(llm), baseMcp = await listen(mcp), baseOther = await listen(other);

	try {
		// 1. Invalid PIPPA_LOOPBACK_ORIGIN fails closed on every protected request (real fetch never called).
		let called = 0;
		const spyFetch = async (...args) => { called++; return globalThis.fetch(...args); };
		for (const invalid of ["", "https://127.0.0.1:11434", "http://192.168.1.20:11434", "http://127.1:11434", "http://127.0.0.1:0"]) {
			const failClosed = guardFetch(spyFetch, { PIPPA_LOOPBACK_ORIGIN: invalid, PIPPA_MCP_URL: `${baseMcp}/mcp` });
			const r1 = await failClosed(`${baseLlm}/v1/chat/completions`, { method: "POST", body: "{}", headers: { "Content-Type": "application/json" } });
			assert.equal(r1.status, 400, `invalid=${invalid}`);
			assert.equal((await r1.json()).error.type, "loopback_refused");
			const r2 = await failClosed(`${baseMcp}/mcp`, { method: "POST", body: "{}", headers: { "Content-Type": "application/json" } });
			assert.equal(r2.status, 400, `mcp also closed when primary invalid=${invalid}`);
			assert.equal((await r2.json()).error.type, "loopback_refused");
			const r3 = await failClosed(`${baseLlm}/v1/models`, { headers: { Authorization: "Bearer pippa-loopback" } });
			assert.equal(r3.status, 400);
			assert.equal((await r3.json()).error.type, "loopback_refused");
		}
		assert.equal(called, 0, "fail-closed never invokes real fetch");

		// 2. Pinning via refuseRedirects(target, env) survives later env deletion/mutation and fetch replacement.
		const env = { PIPPA_LOOPBACK_ORIGIN: baseLlm, PIPPA_MCP_URL: `${baseMcp}/mcp` };
		const target = { fetch: spyFetch };
		refuseRedirects(target, env);
		delete env.PIPPA_MCP_URL;
		env.PIPPA_LOOPBACK_ORIGIN = "http://192.168.1.20:11434";
		// Replace global fetch (simulates Pi installing bundled undici fetch): pinned policy must remain active.
		let replacedCalls = 0;
		target.fetch = async (...args) => { replacedCalls++; return globalThis.fetch(...args); };

		// Allowed requests to pinned PIPPA_LOOPBACK_ORIGIN and pinned PIPPA_MCP_URL succeed.
		const okLlm = await target.fetch(`${baseLlm}/v1/chat/completions`, {
			method: "POST", body: '{"messages":[]}', headers: { Authorization: "Bearer pippa-loopback", "Content-Type": "application/json" },
		});
		assert.equal(okLlm.status, 200);
		assert.deepEqual(await okLlm.json(), { ok: "llm" });

		const okMcp = await target.fetch(`${baseMcp}/mcp`, {
			method: "POST", body: '{"jsonrpc":"2.0"}', headers: { "Content-Type": "application/json" },
		});
		assert.equal(okMcp.status, 200);
		assert.deepEqual(await okMcp.json(), { ok: "mcp" });

		const okModels = await target.fetch(`${baseLlm}/v1/models`, { headers: { Authorization: "Bearer pippa-loopback" } });
		assert.equal(okModels.status, 200);

		// 3. Every body request and every Bearer pippa-loopback GET to a non-allowed or non-loopback target is blocked BEFORE real fetch.
		const callsBeforeBlocked = replacedCalls;
		const blockedCases = [
			["LAN IP chat/completions", "http://192.168.1.20:11434/v1/chat/completions", { method: "POST", body: "{}" }],
			["public HTTPS chat/completions", "https://api.openai.com/v1/chat/completions", { method: "POST", body: "{}", headers: { "Content-Type": "application/json" } }],
			["public HTTPS responses", "https://api.openai.com/v1/responses", { method: "POST", body: "{}" }],
			["public HTTPS messages", "https://api.anthropic.com/v1/messages", { method: "POST", body: "{}" }],
			["public POST without content-type", "https://example.com/v1/completions", { method: "POST", body: "plain" }],
			["other local port", `${baseOther}/v1/chat/completions`, { method: "POST", body: "{}", headers: { "Content-Type": "application/json" } }],
			["localhost.evil.com", "http://localhost.evil.com/v1/chat/completions", { method: "POST", body: "{}" }],
			["JSON body to public host", "https://example.com/api", { method: "POST", body: "{}", headers: { "Content-Type": "application/json; charset=utf-8" } }],
			["Bearer pippa-loopback POST", "https://example.com/custom", { method: "POST", body: "x", headers: { Authorization: "Bearer pippa-loopback" } }],
			["GET with Bearer pippa-loopback", "https://example.com/page", { headers: { Authorization: "Bearer pippa-loopback" } }],
			["GET /v1/models with Bearer pippa-loopback on other local port", `${baseOther}/v1/models`, { headers: { Authorization: "Bearer pippa-loopback" } }],
			["Request object to other port", new Request(`${baseOther}/v1/chat/completions`, { method: "POST", body: "{}", headers: { Authorization: "Bearer pippa-loopback" } }), undefined],
		];
		for (const [label, input, init] of blockedCases) {
			const res = await target.fetch(input, init);
			assert.equal(res.status, 400, label);
			assert.equal((await res.json()).error.type, "loopback_refused", label);
		}
		assert.equal(replacedCalls, callsBeforeBlocked, "blocked requests never reach underlying fetch");
		assert.equal(otherHits, 0, "other local server received nothing");

		// 4. Redirects (301/302/307/308) on body requests AND on Bearer pippa-loopback GET requests are refused.
		for (const status of [301, 302, 307, 308]) {
			const rPost = await target.fetch(`${baseLlm}/redirect/${status}`, { method: "POST", body: "{}", headers: { "Content-Type": "application/json" } });
			assert.equal(rPost.status, 400, `POST redirect ${status}`);
			assert.equal((await rPost.json()).error.type, "redirect_refused");

			const rAuthGet = await target.fetch(`${baseLlm}/redirect/${status}`, { headers: { Authorization: "Bearer pippa-loopback" } });
			assert.equal(rAuthGet.status, 400, `Bearer GET redirect ${status}`);
			assert.equal((await rAuthGet.json()).error.type, "redirect_refused");
		}
		assert.equal(otherHits, 0, "redirect target received nothing");

		// 5. Ordinary web GET requests (including pages whose path ends in /models) pass through unchanged,
		//    and without PIPPA_LOOPBACK_ORIGIN GET redirects are untouched as before.
		const seenWeb = [];
		const webGuard = guardFetch(async (u) => { seenWeb.push(String(u)); return new Response("ok"); }, { PIPPA_LOOPBACK_ORIGIN: baseLlm });
		assert.equal((await webGuard("https://html.duckduckgo.com/html/?q=pippa")).status, 200);
		assert.equal((await webGuard("https://huggingface.co/models")).status, 200);
		assert.deepEqual(seenWeb, ["https://html.duckduckgo.com/html/?q=pippa", "https://huggingface.co/models"]);

		const defaultGuard = guardFetch(async (_u, init) => {
			assert.equal(init?.redirect, undefined, "default mode leaves GET redirect policy untouched");
			return new Response(null, { status: 301, headers: { Location: "https://huggingface.co/models/" } });
		});
		const webRedirect = await defaultGuard("https://huggingface.co/models");
		assert.equal(webRedirect.status, 301);
	} finally {
		for (const server of [llm, mcp, other]) { server.closeAllConnections(); await new Promise((resolve) => server.close(resolve)); }
	}
});
