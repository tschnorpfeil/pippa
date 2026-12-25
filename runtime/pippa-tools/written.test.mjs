// What becomes of a text the AI writes (written.ts): the line about a program right after it was saved, and the text that
// waits in the working folder when it could not be saved. The look at a page is the app's (PageCheck.swift, PippaChecks);
// here a stand-in answers for it. With PIPPA_PI_PAYLOAD the same through the real Pi.
//
//   node --experimental-strip-types --test runtime/pippa-tools/written.test.mjs
import assert from "node:assert/strict";
import { existsSync, realpathSync } from "node:fs";
import { mkdir, mkdtemp, readdir, readFile, rm, symlink, utimes, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const here = fileURLToPath(new URL(".", import.meta.url));
await mkdir(join(here, "../../.build"), { recursive: true });
const root = await mkdtemp(join(here, "../../.build/pippa-written-test-"));
const { checkWritten, keepText, pageLook, pruneUnsaved } = await import("./written.ts");
const { protection } = await import("./protected.ts");

test("a saved program: its syntax with the line of the mistake, and nothing of it runs", async () => {
	const ran = join(root, "ran"), touch = `require('fs').writeFileSync(${JSON.stringify(ran)}, 'x')`;
	// What a check must not load either.
	await writeFile(join(root, "preload.js"), touch);
	await writeFile(join(root, "bash-env"), `touch '${ran}'`);
	process.env.NODE_OPTIONS = `--require ${join(root, "preload.js")}`;
	process.env.BASH_ENV = join(root, "bash-env");
	const right = "Checked: the syntax is right; it was not run.", wrong = (what) => `Checked: the syntax is wrong, ${what}. Correct it with edit.`;
	const files = [
		["a.js", `${touch};\nconst a = 1;\n`, right],
		["module.js", `import { x } from './nowhere.js';\nimport fs from 'fs';\nfs.writeFileSync(${JSON.stringify(ran)}, 'x');\nexport const y = await x();\n`, right],
		["b.mjs", "const a = 1;\n\nfunction b( { return }\n", wrong("line 3: SyntaxError: Unexpected token 'return'")],
		["c.js", "const a = [1, 2;\n", wrong("line 1: SyntaxError: Unexpected token ';'")],
		["d.json", "{ \"a\": [1, 2] }", "Checked: valid JSON."],
		["e.json", "{\n  \"a\": 1,\n}", /^Checked: the syntax is wrong, .*\(line 3 column 1\)\. Correct it with edit\.$/],
		["f.sh", `touch '${ran}'\nif true; then echo hi; fi\n`, right],
		["G.SH", "if true; then\n  echo hi\n", /^Checked: the syntax is wrong, line \d: syntax error: unexpected end of file\. Correct/],
		["h.sh", "#!/bin/zsh\nfor f (*.txt) echo $f\n", "Not checked: #!/bin/zsh is not bash."],
		["Brief.txt", "Hallo", undefined], ["Liste.md", "- {", undefined],
	];
	try {
		for (const [name, text, line] of files) {
			await writeFile(join(root, name), text);
			const said = await checkWritten(join(root, name));
			if (line instanceof RegExp) assert.match(said, line, name); else assert.equal(said, line, name);
		}
	} finally { delete process.env.NODE_OPTIONS; delete process.env.BASH_ENV; }
	assert.equal(existsSync(ran), false, "nothing ran");
	assert.match(await checkWritten(join(root, "gone.js")), /^Not checked: /);
	assert.match(await checkWritten(join(root, "gone.json")), /^Not checked: /);
});

test("a saved page goes to the app's look with its text and the key; no app, too long, no answer: not checked, and it says so", async () => {
	const file = join(root, "Spiel.html"), seen = [];
	await writeFile(file, "<p>Größe</p>");
	let answer = { result: { text: "Checked: fine." } };
	const server = createServer(async (request, response) => {
		let body = "";
		for await (const part of request) body += part;
		seen.push([request.method, request.url, request.headers.authorization, JSON.parse(body)]);
		response.end(JSON.stringify(answer));
	}).listen(0, "127.0.0.1");
	await new Promise((done) => server.once("listening", done));
	const key = "a".repeat(64), look = pageLook({ PIPPA_MCP_URL: `http://127.0.0.1:${server.address().port}/mcp`, PIPPA_MCP_TOKEN: key });
	try {
		assert.equal(await checkWritten(file, look), "Checked: fine.");
		assert.deepEqual(seen, [["POST", "/mcp", `Bearer ${key}`, { jsonrpc: "2.0", id: 1, method: "pippa/check_page", params: { html: "<p>Größe</p>" } }]]);
		answer = { error: { code: -32601, message: "Method not found" } };
		assert.match(await checkWritten(file, look), /^Not checked: /);
		assert.match(await checkWritten(file, look, AbortSignal.abort()), /^Not checked: /);
		await writeFile(file, "ä".repeat(600_000));
		assert.match(await checkWritten(file, look), /^Not checked: the page is too large/);
		assert.equal(seen.length, 2);
	} finally { server.close(); }
	await writeFile(file, "<p>x</p>");
	assert.match(await checkWritten(file, look), /^Not checked: /, "the app is gone");
	assert.equal(pageLook({}), undefined);
	assert.match(await checkWritten(file, pageLook({})), /^Not checked: /);
});

test("a program that could not be saved waits in the working folder: long ones only, each in its own place, nothing that may be secret, and not for ever", async () => {
	// Not below the worktree: a hidden folder may be on the way to it.
	const home = realpathSync(await mkdtemp(join(tmpdir(), "pippa-written-home-"))), support = join(home, "Library/Application Support/Pippa"), work = join(support, "pi-work");
	await mkdir(work, { recursive: true });
	const where = protection({ HOME: home, PIPPA_WORK_DIR: work }), long = "Zeile\n".repeat(400), waiting = join(work, "unsaved");
	const keep = async (path, text) => { const said = await keepText(path, text, where, "/Users/nobody"); return /kept in (.*?)\. Do not write it again; .*move_files/.exec(said)?.[1]; };
	const tetris = await keep("/Users/nobody/Tetris/index.html", `${long}Tetris`), snake = await keep("Snake/index.html", `${long}Snake`);
	assert.ok(tetris.startsWith(waiting) && tetris.endsWith("/index.html"), tetris);
	assert.equal(await readFile(tetris, "utf8"), `${long}Tetris`, "the second of that name does not take its place");
	assert.equal(await readFile(snake, "utf8"), `${long}Snake`);
	assert.equal(await keep("/Users/nobody/Snake/index.html", `${long}Snake 2`), snake, "the same place again: the newer text");
	assert.equal(await readFile(snake, "utf8"), `${long}Snake 2`);
	assert.ok(await keep(join(support, "Uhr.html"), long), "the wrong folder of Pippa's own");
	// Made up, every one.
	const secret = ["-----BEGIN PGP PRIVATE KEY BLOCK-----", `github_pat_11${"Ab3".repeat(20)}`, `AIza${"Sy4b".repeat(9)}`, `xoxb-123456789012-1234567890123-${"aB3d".repeat(6)}`, `sk-proj-${"a1".repeat(20)}`,
		`AKIA${"3EXAMPLE".repeat(2)}`, "const PASSWORD = 'x'", "let passwort = 1", "Kennwort: x", "client_secret: x", "access_token=x", "API-Key: x", "f3".repeat(16)];
	for (const text of secret) assert.equal(await keep("/x/a.html", `${long}${text}\n${long}`), undefined, text);
	const no = [[join(support, "memory.md"), long], ["/x/Passwörter.txt", `${long}Bank: Blume`], ["/x/Liste.csv", long], ["/x/server.pem", long], [join(home, ".pi/agent/extension.js"), long], ["~/.ssh/a.sh", long], [".b.js", long],
		["/x/kurz.html", "kurz"], ["/x/riesig.html", "x ".repeat(500_001)], [undefined, long], ["/x/a.html", undefined]];
	for (const [path, text] of no) assert.equal(await keep(path, text), undefined, String(path));
	const game = `<!doctype html><script>const board = document.getElementById("board"), W = 320; const colors = ["#ff0044", "rgba(0,0,0,.5)"]; requestAnimationFrame(function draw() { board.getContext("2d").fillRect(0, 0, W, 480); });</script>\n`;
	assert.ok(await keep("/x/game.html", game.repeat(6)), "an ordinary game is kept");
	const old = new Date(Date.now() - 9 * 86_400_000), theirs = join(home, "Documents"), letter = join(theirs, "Brief.html");
	await mkdir(theirs);
	await writeFile(letter, "Hallo");
	for (const file of [letter, tetris]) await utimes(file, old, old);
	if (process.platform === "darwin") {
		// As in the app: the working folder lies in the person's home, where a command deletes nothing else.
		const before = process.env.HOME;
		process.env.HOME = home;
		try {
			await pruneUnsaved(where);
			assert.deepEqual([existsSync(tetris), existsSync(snake)], [false, true]);
			await utimes(dirname(tetris), old, old);
			await pruneUnsaved(where);
			assert.deepEqual([existsSync(dirname(tetris)), existsSync(snake)], [false, true], "and its empty folder");
			// A command put a link to the person's folder in its place: nothing there is touched.
			await rm(waiting, { recursive: true });
			await symlink(theirs, waiting);
			await pruneUnsaved(where);
			assert.equal(await keep("/x/Brief.html", long), undefined);
			assert.equal(await readFile(letter, "utf8"), "Hallo");
			assert.deepEqual(await readdir(theirs), ["Brief.html"]);
		} finally { process.env.HOME = before; }
	}
	// No working folder that is surely Pippa's: nothing is kept, and nothing deleted.
	const elsewhere = protection({ HOME: home, PIPPA_WORK_DIR: join(home, "nowhere") });
	assert.equal(await keepText("/x/a.html", long, elsewhere), "");
	await pruneUnsaved(elsewhere);
	await rm(home, { recursive: true });
});
