// Pippa's file tools (pippa-tools.ts) and what they keep small (budget.ts), without Pi and without a model.
//
//   node --experimental-strip-types --test runtime/pippa-tools/tools.test.mjs
import assert from "node:assert/strict";
import { chmod, mkdtemp, mkdir, readdir, readFile, symlink, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const here = fileURLToPath(new URL(".", import.meta.url));
await mkdir(join(here, "../../.build"), { recursive: true });
const root = await mkdtemp(join(here, "../../.build/pippa-tools-test-"));
const { exists, folderLabel, MAX_LIST_LINES, moveOne, movesText, planList, planMoves, readList, runMoves } = await import("./files.ts");
const free = () => {};
const { capResult, resultLimit, shortenParameters } = await import("./budget.ts");

test("move_files plan: grouped by subfolder, new folders, per-item errors, never overwrites; outside only as a whole path", async () => {
	const dir = join(root, "plan");
	await mkdir(join(dir, "PDFs"), { recursive: true });
	for (const f of ["a.pdf", "b.jpg", "c.txt", "d.txt"]) await writeFile(join(dir, f), f);
	await writeFile(join(dir, "PDFs", "c.txt"), "schon da");
	const plan = await planMoves(dir, [
		{ into: "PDFs", files: ["a.pdf", "c.txt"] }, { into: "Bilder/2026", files: ["b.jpg"] }, { into: "Texte", files: ["fehlt.doc"] },
		{ into: "PDFs/innen", files: ["PDFs"] }, { into: join(root, "plan-abs"), files: ["d.txt"] }, { into: "~/Irgendwo", files: ["d.txt"] },
		{ into: "../daneben", files: ["d.txt"] }, { into: join(dir, "Einzeln"), files: "d.txt" },
	], root);
	assert.deepEqual(plan.items.map((i) => [i.name, i.to.replace(`${root}/`, "").replace(`${homedir()}/`, "~/"), i.error]), [
		["a.pdf", "plan/PDFs/a.pdf", undefined],
		["c.txt", "plan/PDFs/c.txt", "'c.txt' already exists there"],
		["b.jpg", "plan/Bilder/2026/b.jpg", undefined],
		["fehlt.doc", "plan/Texte/fehlt.doc", "not found"],
		["PDFs", "plan/PDFs/innen/PDFs", "cannot move a folder into itself"],
		["d.txt", "plan-abs/d.txt", undefined],
		["d.txt", "~/Irgendwo/d.txt", undefined],
		["d.txt", "daneben/d.txt", "target must be a subfolder of folder or a whole path (/… or ~/…)"],
		["d.txt", "plan/Einzeln/d.txt", undefined],
	]);
	assert.equal(folderLabel(join(dir, "Bilder/2026"), dir), "Bilder/2026/");
	const twice = await planMoves(dir, [{ into: "X", files: ["a.pdf", "PDFs/../a.pdf"] }], root);
	assert.deepEqual(twice.items.map((i) => i.error), [undefined, "'a.pdf' already exists there"], "two items, same target");
	const map = await planMoves(dir, { X: ["a.pdf"] }, root);
	assert.deepEqual(map.items.map((i) => [i.to.replace(`${root}/`, ""), i.error]), [["plan/X/a.pdf", undefined]], "a map is accepted too");
	assert.deepEqual((await planMoves(dir, [{ name: "a.pdf", into: "X" }], root)).items, [], "the old item shape plans nothing");
});

test("move_files: a folder that is only named lies beside the person's files, never in Pippa's working folder", async () => {
	const theirs = await mkdtemp(join(root, "theirs-")), work = await mkdtemp(join(root, "work-"));
	for (const f of ["a.pdf", "b.pdf"]) await writeFile(join(theirs, f), f);
	const plan = await planMoves(undefined, [{ into: "Rechnungen", files: [join(theirs, "a.pdf"), join(theirs, "b.pdf")] }], work);
	assert.deepEqual([plan.folder, ...plan.items.map((i) => i.to), ...plan.items.map((i) => i.error)],
		[theirs, join(theirs, "Rechnungen/a.pdf"), join(theirs, "Rechnungen/b.pdf"), undefined, undefined]);
	for (const folder of ["Rechnungen", "Archiv"]) await mkdir(join(work, folder));
	await mkdir(join(theirs, "Rechnungen"));
	assert.equal((await moveOne(join(theirs, "a.pdf"), "Rechnungen/a.pdf", work, () => {})).details.to, join(theirs, "Rechnungen/a.pdf"));
	assert.equal((await moveOne(join(theirs, "b.pdf"), "Archiv", work, () => {})).details.to, join(theirs, "Archiv"), "a new name, not the folder in there");
	await writeFile(join(work, "c.pdf"), "c");
	assert.equal((await moveOne("c.pdf", "Archiv", work, () => {})).details.to, join(work, "Archiv/c.pdf"), "her own files stay in there");
	assert.equal((await planMoves(undefined, [{ into: "X", files: ["Archiv/c.pdf"] }], work)).folder, work);
});

test("move_files: the target named as folder is where the files belong, when they lie beside it", async () => {
	const { moveArguments } = await import("./files.ts");
	const theirs = await mkdtemp(join(root, "downloads-")), work = await mkdtemp(join(root, "work-"));
	const names = ["r1.pdf", "r2.pdf"], target = join(theirs, "Rechnungen");
	for (const f of names) await writeFile(join(theirs, f), f);
	const goals = async (raw) => {
		const { folder, groups } = moveArguments(raw), plan = await planMoves(folder, groups, work);
		return [plan.folder, ...plan.items.map((i) => i.error ?? i.to)];
	};
	const right = [theirs, join(target, "r1.pdf"), join(target, "r2.pdf")];
	// What Qwen 4 wrote for "put all invoices into a subfolder Rechnungen".
	assert.deepEqual(await goals({ files: JSON.stringify(names), folder: target }), right);
	assert.deepEqual(await goals({ folder: target, groups: [{ files: names, into: "Rechnungen" }] }), right);
	assert.deepEqual(await goals({ groups: [{ files: names, into: target }] }), right);
	await mkdir(target);
	assert.deepEqual(await goals({ folder: target, groups: [{ files: names, into: "Rechnungen" }] }), right, "also when it is there already");
	// Not clear: a file of that name in there, one that is nowhere, two targets. Nothing is guessed.
	await writeFile(join(target, "r1.pdf"), "another");
	assert.equal((await goals({ folder: target, groups: [{ files: names, into: "Rechnungen" }] }))[0], target);
	assert.equal((await goals({ folder: target, groups: [{ files: ["r2.pdf", "r3.pdf"], into: "Rechnungen" }] }))[0], target);
	assert.equal((await goals({ folder: target, groups: [{ files: ["r2.pdf"], into: "Rechnungen" }, { files: ["r2.pdf"], into: "Alt" }] }))[0], target);
	// A file of that name in the working folder is the one named, when nothing else says which: never the other one.
	await writeFile(join(work, "r2.pdf"), "a third");
	for (const raw of [{ files: ["r2.pdf"], folder: target }, { groups: [{ files: ["r2.pdf"], into: target }] }]) {
		const { folder, groups } = moveArguments(raw), plan = await planMoves(folder, groups, work);
		assert.ok(plan.items.every((i) => i.error), JSON.stringify(plan.items));
	}
	await writeFile(join(theirs, "r4.pdf"), "r4");
	for (const raw of [{ files: [join(theirs, "r4.pdf"), "r2.pdf"], to: target }, { groups: [{ files: [join(theirs, "r4.pdf")], into: "Neu" }, { files: ["r2.pdf"], into: "Alt" }] }]) {
		const { folder, groups } = moveArguments(raw), { items } = await planMoves(folder, groups, work);
		assert.deepEqual(items.map((i) => Boolean(i.error)), [false, true], "beside a whole path a bare name is no clearer");
	}
	assert.deepEqual(await goals({ files: [join(theirs, "r2.pdf")], folder: target }), [theirs, join(target, "r2.pdf")], "a whole path says which");
});

test("result cap follows the context window; bash keeps the end, MCP results stay whole, short ones untouched", () => {
	assert.deepEqual([resultLimit(16_384), resultLimit(32_768), resultLimit(8_192), resultLimit(undefined)], [12_288, 24_000, 6_144, 12_288]);
	const long = "x".repeat(20_000);
	const read = capResult("read", [{ type: "text", text: `Anfang${long}Ende` }], 12_288);
	assert.equal(read.length, 1);
	assert.ok(read[0].text.startsWith("Anfang") && !read[0].text.includes("Ende"));
	assert.match(read[0].text, /\[Shown: lines 1-1 of 1; .* Line 1 is too long and was cut\. .* offset 2 \(offset counts lines, not characters\)\.\]$/);
	const other = capResult("grep", [{ type: "text", text: long }], 12_288);
	assert.match(other[0].text, /\[Only the first 12288 of 20000 characters are shown; the rest did not fit the conversation\.\]$/);
	const bash = capResult("bash", [{ type: "text", text: `Anfang${long}Ende` }], 12_288);
	assert.ok(bash[0].text.endsWith("Ende") && !bash[0].text.includes("Anfang"));
	assert.match(bash[0].text, /^\[Only the last 12288 of 20010 characters/);
	const image = { type: "image", data: "AAAA", mimeType: "image/png" };
	assert.deepEqual(capResult("read", [image, { type: "text", text: long }], 12_288).map((p) => p.type), ["image", "text"]);
	assert.equal(capResult("mcp__pippa__read_document", [{ type: "text", text: long }], 12_288), undefined);
	assert.equal(capResult("read", [{ type: "text", text: "kurz" }], 12_288), undefined);
});

test("a cut read ends after a whole line and names the line offset to read on with, never a character count", () => {
	const doc = Array.from({ length: 1931 }, (_, i) => `Zeile ${i + 1} ` + "x".repeat(100)).join("\n");
	const first = capResult("read", [{ type: "text", text: doc }], 24_000, { path: "/a/Thesis.docx" });
	const shown = first[0].text.split("\n[Shown:")[0].split("\n");
	assert.equal(shown.at(-1), `Zeile ${shown.length} ` + "x".repeat(100), "the last line is whole");
	assert.match(first[0].text, new RegExp(`\\[Shown: lines 1-${shown.length} of 1931; .*offset ${shown.length + 1} \\(offset counts lines`));
	// Read on from that offset: Pi's read hands lines offset… onwards, and the note counts from there.
	const rest = doc.split("\n").slice(shown.length).join("\n");
	const second = capResult("read", [{ type: "text", text: rest }], 24_000, { path: "/a/Thesis.docx", offset: shown.length + 1 });
	assert.match(second[0].text, new RegExp(`\\[Shown: lines ${shown.length + 1}-\\d+ of 1931;`));
	const asked = capResult("read", [{ type: "text", text: rest.split("\n").slice(0, 400).join("\n") }], 24_000, { offset: 300, limit: 400 });
	assert.match(asked[0].text, /of the requested lines 300-699;/);
});

test("parameter texts of Pi's built-in tools get shorter in the request; schema, other tools and odd payloads stay", () => {
	const editSchema = { type: "object", required: ["path", "edits"], properties: {
		path: { type: "string", description: "Path to the file to edit (relative or absolute)" },
		edits: { type: "array", description: "One or more targeted replacements. Long text.", items: { type: "object", required: ["oldText", "newText"], properties: {
			oldText: { type: "string", description: "Exact text for one targeted replacement. Long text." }, newText: { type: "string", description: "Replacement text." } } } } } };
	const other = { type: "function", function: { name: "mcp__pippa__read_document", parameters: { type: "object", properties: { path: { type: "string", description: "keep" } } } } };
	const payload = { model: "m", tools: [{ type: "function", function: { name: "edit", description: "d", parameters: editSchema } }, other] };
	const out = shortenParameters(payload);
	const edit = out.tools[0].function.parameters;
	assert.equal(edit.properties.path.description, undefined, "a text the name already says is dropped");
	assert.equal(edit.properties.path.type, "string");
	assert.equal(edit.properties.edits.items.properties.oldText.description, "Exact text, unique in the file.");
	assert.deepEqual(edit.required, ["path", "edits"]);
	assert.deepEqual(edit.properties.edits.items.required, ["oldText", "newText"]);
	assert.equal(out.tools[1], other, "other tools unchanged");
	assert.equal(payload.tools[0].function.parameters.properties.path.description, "Path to the file to edit (relative or absolute)", "input not mutated");
	assert.equal(out.tools[0].function.description, "d");
	const anthropic = shortenParameters({ tools: [{ name: "read", input_schema: { type: "object", properties: { path: { type: "string", description: "Long" } } } }] });
	assert.equal(anthropic.tools[0].input_schema.properties.path.description, undefined);
	assert.equal(shortenParameters({ messages: [] }), undefined);
	assert.equal(shortenParameters(out), undefined, "already short: nothing to change");
});

test("move_files with from/to: rename or move one item, including case-only renames, never overwriting files or broken symlinks", async () => {
	const { existsSync, linkSync, mkdirSync, readdirSync, symlinkSync, writeFileSync } = await import("node:fs");
	const dir = await mkdtemp(join(root, "move-"));
	writeFileSync(join(dir, "brief.pdf"), "x");
	writeFileSync(join(dir, "da.pdf"), "y");
	mkdirSync(join(dir, "Ablage"));
	await moveOne("brief.pdf", "Mietvertrag.pdf", dir, () => {});
	assert.ok(existsSync(join(dir, "Mietvertrag.pdf")));
	// Case-only rename on case-insensitive APFS (or case-sensitive FS)
	writeFileSync(join(dir, "rechnung.pdf"), "r");
	await moveOne("rechnung.pdf", "Rechnung.pdf", dir, () => {});
	assert.ok(readdirSync(dir).includes("Rechnung.pdf"));
	linkSync(join(dir, "Rechnung.pdf"), join(dir, "hard-link.pdf"));
	await assert.rejects(moveOne("Rechnung.pdf", "hard-link.pdf", dir, () => {}), /already exists/);
	assert.ok(existsSync(join(dir, "Rechnung.pdf")));
	// Broken symlink at destination is detected and never silently overwritten
	symlinkSync(join(dir, "nowhere-target"), join(dir, "broken-link.pdf"));
	assert.equal(await exists(join(dir, "broken-link.pdf")), true);
	await assert.rejects(moveOne("Rechnung.pdf", "broken-link.pdf", dir, () => {}), /already exists/);
	await moveOne(join(dir, "Mietvertrag.pdf"), join(dir, "Ablage"), dir, () => {});
	assert.ok(existsSync(join(dir, "Ablage", "Mietvertrag.pdf")));
	writeFileSync(join(dir, "Mietvertrag.pdf"), "z");
	await assert.rejects(moveOne("Mietvertrag.pdf", "Ablage", dir, () => {}), /already exists/);
	await assert.rejects(moveOne("fehlt.pdf", "neu.pdf", dir, () => {}), /Not found/);
});

test("move_files groups: duplicates go to a new folder elsewhere; a German folder name and another disk are refused", async () => {
	const theirs = await mkdtemp(join(root, "photos-")), docs = await mkdtemp(join(root, "docs-")), home = await mkdtemp(join(root, "home-"));
	for (const f of ["a.jpg", "b.jpg", "c.jpg"]) await writeFile(join(theirs, f), f);
	const plan = await planMoves(theirs, [{ into: join(docs, "Doppelte"), files: ["a.jpg", "b.jpg"] }, { into: "Rest", files: ["fehlt.jpg"] }], root);
	const done = await runMoves(plan.items, free);
	assert.deepEqual((await readdir(join(docs, "Doppelte"))).sort(), ["a.jpg", "b.jpg"]);
	assert.deepEqual(done.created, [join(docs, "Doppelte")], "only the folder that was made, not one for what did not move");
	assert.equal(movesText(done, plan.folder), `2 moved in ${folderLabel(theirs, theirs)}: 2 → ${folderLabel(join(docs, "Doppelte"), theirs)}. New: ${folderLabel(join(docs, "Doppelte"), theirs)}. Not moved: fehlt.jpg: not found.`);
	const { HOME } = process.env;
	process.env.HOME = home;
	try {
		await mkdir(join(home, "Documents"));
		const goal = async (into) => (await planMoves(theirs, [{ into, files: ["c.jpg"] }], root)).items[0].error;
		assert.equal(await goal("~/Dokumente/Doppelte"), "there is no folder ~/Dokumente; its name on disk is ~/Documents");
		assert.equal(await goal("~/Documents/Doppelte/2026"), undefined);
		await assert.rejects(moveOne(join(theirs, "c.jpg"), "~/Schreibtisch/c.jpg", root, free), /its name on disk is ~\/Desktop\. Nothing was changed\./);
		await assert.rejects(moveOne(join(theirs, "c.jpg"), "~/Schreibtisch", root, free), /its name on disk is ~\/Desktop/);
		await mkdir(join(home, "Dokumente"));
		assert.equal(await goal("~/Dokumente/Doppelte"), undefined, "a folder that is there is that folder");
	} finally { process.env.HOME = HOME; }
	// /dev is a file system of its own on every Mac.
	if (process.platform === "darwin") assert.match((await planMoves(theirs, [{ into: "/dev", files: ["c.jpg"] }], root)).items[0].error, /is on another disk; use from and to/);
	// Without folder, a bare name that is beside the target and in the working folder means neither for sure.
	const work = await mkdtemp(join(root, "work-"));
	for (const dir of [work, docs]) await writeFile(join(dir, "c.jpg"), dir);
	assert.match((await planMoves(undefined, [{ into: join(docs, "Neu"), files: ["c.jpg"] }], work)).items[0].error, /two files of this name/);
});

test("move_files from/to: one missing folder is made, a deeper one is not, and a folder that is not there is no file name", async () => {
	const dir = await mkdtemp(join(root, "one-"));
	for (const f of ["a.jpg", "b.jpg", "c.jpg", "README"]) await writeFile(join(dir, f), f);
	const one = await moveOne("a.jpg", "Doppelte/a.jpg", dir, free);
	assert.deepEqual(one.details, { from: join(dir, "a.jpg"), to: join(dir, "Doppelte/a.jpg"), created: [join(dir, "Doppelte")] });
	assert.deepEqual((await moveOne("b.jpg", "Doppelte/", dir, free)).details.created, [], "it is there now");
	assert.equal((await moveOne("c.jpg", "Neu/", dir, free)).details.to, join(dir, "Neu/c.jpg"), "a slash at the end is a folder");
	await moveOne("Neu/c.jpg", join(dir, "c.jpg"), dir, free);
	await assert.rejects(moveOne("c.jpg", "Tief/Tiefer/c.jpg", dir, free), new RegExp(`there is no folder ${dir}/Tief; name one that is there\\. Nothing was changed\\.`));
	await assert.rejects(moveOne("c.jpg", join(dir, "Fotos"), dir, free), /there is no 'Fotos'; write '.*\/Fotos\/' for a new folder/);
	await assert.rejects(moveOne("c.jpg", "README/c.jpg", dir, free), /'README' is a file, not a folder/);
	await assert.rejects(moveOne("Doppelte", "Doppelte/innen", dir, free), /cannot move a folder into itself/);
	assert.deepEqual((await readdir(dir)).sort(), ["Doppelte", "Neu", "README", "c.jpg"], "nothing else was made");
	assert.equal((await moveOne("c.jpg", "Titel", dir, free)).details.to, join(dir, "Titel"), "only a new name: a rename, as before");
});

test("move_files list: 120 renames a script worked out, in one call; lines that change nothing do no harm", async () => {
	const dir = await mkdtemp(join(root, "list-")), work = await mkdtemp(join(root, "work-"));
	const names = Array.from({ length: 120 }, (_, i) => `Urlaub ${i + 1}.jpg`);
	for (const name of names) await writeFile(join(dir, name), name);
	await writeFile(join(dir, "2026-05-01 schon.jpg"), "x");
	const lines = names.map((name) => `${join(dir, name)}\t${join(dir, `2026-05-01 ${name}`)}`);
	await writeFile(join(work, "umbenennen.tsv"), `\uFEFF${[...lines, `${join(dir, "2026-05-01 schon.jpg")}\t2026-05-01 schon.jpg`].join("\r\n")}\r\n\n`);
	const plan = await planList(await readList("umbenennen.tsv", work, [], (path) => path), undefined, work);
	const done = await runMoves(plan.items, free);
	assert.equal(movesText(done, plan.folder), `120 renamed in ${folderLabel(dir, dir)}.`);
	assert.deepEqual([done.moved.length, done.failed, done.created], [120, [], []]);
	assert.equal(await readFile(join(dir, "2026-05-01 Urlaub 77.jpg"), "utf8"), "Urlaub 77.jpg");
	assert.equal((await readdir(dir)).length, 121);
	await assert.rejects(planList(`${join(dir, "2026-05-01 schon.jpg")}\t2026-05-01 schon.jpg`, undefined, work), /has its name and place already/);
	// Names in the folder that is named, new folders of any depth, only another case of a name.
	await writeFile(join(dir, "alt.txt"), "alt");
	await writeFile(join(dir, " Leer.txt"), "leer");
	const more = await planList("alt.txt\tAblage/2026/neu.txt\n./2026-05-01 schon.jpg\t2026-05-01 SCHON.jpg\n Leer.txt\tAblage/", dir, work);
	const second = await runMoves(more.items, free);
	assert.deepEqual(second.created, [join(dir, "Ablage"), join(dir, "Ablage/2026")]);
	assert.match(movesText(second, dir), /^3 moved in .*: 1 → Ablage\/2026\/, 1 renamed, 1 → Ablage\/\. New: Ablage\/, Ablage\/2026\/\.$/);
	assert.ok((await readdir(dir)).includes("2026-05-01 SCHON.jpg") && (await readdir(join(dir, "Ablage"))).includes(" Leer.txt"));
});

test("move_files list: one wrong line and nothing moves; the first few lines are named with the reason", async () => {
	const dir = await mkdtemp(join(root, "wrong-")), work = await mkdtemp(join(root, "work-"));
	await mkdir(join(dir, "Ordner/Tief"), { recursive: true });
	await mkdir(join(dir, "Voll"));
	await mkdir(join(dir, "geheim.d"));
	for (const f of ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "Ordner/x.jpg", "geheim.txt"]) await writeFile(join(dir, f), f);
	const before = (await readdir(dir, { recursive: true })).sort();
	const guard = (path) => { if (path.includes("geheim")) throw new Error("protected"); };
	const refused = async (list, folder = dir) => {
		let message = "";
		await planList(list, folder, work, guard).then(() => assert.fail(`accepted: ${JSON.stringify(list)}`), (error) => { message = error.message; });
		assert.match(message, /Nothing was (moved|changed)/, message);
		return message;
	};
	const good = "a.jpg\t1 a.jpg\n";
	for (const [list, reason] of [
		["fehlt.jpg\tx.jpg", /line 2 \(fehlt\.jpg\): not found/], ["b.jpg\tc.jpg", /line 2 \(b\.jpg\): 'c\.jpg' already exists there/],
		["b.jpg\t1 A.jpg", /the same target as line 1/], ["a.jpg\tz.jpg", /the same file as line 1/],
		["b.jpg\tgeheim.txt", /line 2 \(b\.jpg\): protected/], ["geheim.txt\tb2.txt", /protected/],
		// Nor whether anything is there, or what.
		["geheim-weg.txt\tb2.txt", /protected/], ["b.jpg\t./geheim.d/Fotos", /protected/], ["geheim.d\tVoll", /protected/],
		["b.jpg neu.jpg", /line 2 \(b\.jpg neu\.jpg\): not understood; write from, one real tab, to: printf '%s\\t%s\\n' "\$from" "\$to"/],
		["b.jpg\\tneu.jpg", /not understood/], ["b.jpg\tneu.jpg\tmehr", /not understood/], ["b.jpg\t", /not understood/],
		["b.jpg\ttrash", /the Trash takes one item per call/], ["Ordner/x.jpg\ty.jpg", /not clear in which folder; write '\.\/y\.jpg' or 'Ordner\/y\.jpg'/],
		["b.jpg\t./Fotos", /there is no 'Fotos'; write '\.\/Fotos\/' for a new folder/], ["Ordner\tVoll", /'Voll' already exists there/],
		["Ordner\tOrdner/Tief/", /cannot move a folder into itself/], ["b.jpg\tc.jpg/b.jpg", /'c\.jpg' is a file, not a folder/],
		// Chains and swaps, also through folders: refused before anything moves.
		["b.jpg\tc.jpg\nc.jpg\te.jpg", /line 2 \(b\.jpg\): depends on line 3; give one of them a list and a call of its own/],
		["b.jpg\tc.jpg\nc.jpg\tb.jpg", /depends on line 3.*depends on line 2/], ["Ordner\tNeu\nOrdner/x.jpg\tNeu2/x.jpg", /line 3 .*depends on line 2/],
		["Ordner\tNeu\nb.jpg\tOrdner/b.jpg", /line 3 .*depends on line 2/], ["Ordner\tNeu\nb.jpg\tNeu/b.jpg", /line 3 .*depends on line 2/],
	]) assert.match(await refused(good + list), reason, list);
	const groups = await planMoves(dir, [{ into: "geheim.d", files: ["b.jpg", "fehlt.jpg"] }, { into: "Voll", files: ["geheim.txt", "geheim-weg.txt"] }], work, guard);
	assert.deepEqual(groups.items.map((item) => item.error), Array(4).fill("protected"), "groups are told the same");
	const many = await refused(good + Array.from({ length: 9 }, (_, i) => `weg${i}.jpg\tx${i}.jpg`).join("\n"));
	assert.match(many, /^Nothing was moved: 9 of 10 lines cannot be done\. line 2 .* line 6 \(weg4\.jpg\): not found\. And 4 more\. Correct the list/);
	assert.doesNotMatch(many, /weg5/);
	assert.match(await refused("\n \n"), /The list is empty/);
	assert.match(await refused(good, join(dir, "nirgends")), /There is no folder at/);
	assert.match(await refused(Array.from({ length: MAX_LIST_LINES + 1 }, (_, i) => `${i}\tx${i}`).join("\n")), /has 1001 lines; one call takes 1000/);
	await chmod(join(dir, "Voll"), 0o555);
	assert.match(await refused(`${good}b.jpg\tVoll/b.jpg`), /EACCES/);
	await chmod(join(dir, "Voll"), 0o755);
	assert.deepEqual((await readdir(dir, { recursive: true })).sort(), before, "every name is where it was");
});

test("move_files list: the file must be one her script wrote; its lines are never those of another file", async () => {
	const work = await mkdtemp(join(root, "work-")), other = await mkdtemp(join(root, "other-")), tmp = await mkdtemp(join(root, "tmp-"));
	for (const dir of [work, other, tmp]) await writeFile(join(dir, "liste.tsv"), dir);
	const { realpathSync } = await import("node:fs");
	const open = (path) => { try { return realpathSync(path); } catch { return path; } };
	const read = (raw) => readList(raw, work, [tmp], open);
	assert.equal(await read("liste.tsv"), work);
	assert.equal(await read(join(tmp, "liste.tsv")), tmp, "the shell writes in temporary folders too");
	await symlink(join(other, "liste.tsv"), join(work, "link.tsv"));
	for (const raw of [join(other, "liste.tsv"), "../liste.tsv", "link.tsv"]) await assert.rejects(read(raw), /list must be a file in/);
	await assert.rejects(read("nichts.tsv"), /There is no file/);
	await writeFile(join(work, "riesig.tsv"), "x".repeat(2 * 1024 ** 2 + 1));
	await assert.rejects(read("riesig.tsv"), /The list is too long; one call takes 1000 lines/);
	await assert.rejects(readList("liste.tsv", work, [], () => { throw new Error("protected"); }), /protected/);
	assert.equal(await read("a.jpg\tb.jpg"), "a.jpg\tb.jpg", "the lines themselves are clear as well");
});

test("a move that fails on the way is told, never overwrites, and leaves no empty new folder behind", async () => {
	const dir = await mkdtemp(join(root, "late-"));
	for (const f of ["a.jpg", "b.jpg", "c.jpg"]) await writeFile(join(dir, f), f);
	const plan = await planList("a.jpg\t1 a.jpg\nb.jpg\tNeu/Tief/b.jpg\nc.jpg\tNeu/c.jpg", dir, dir);
	// Between the check and the move: another app writes a file of that name, and one is gone.
	await writeFile(join(dir, "1 a.jpg"), "theirs");
	const { unlink } = await import("node:fs/promises");
	await unlink(join(dir, "b.jpg"));
	const done = await runMoves(plan.items, free);
	assert.deepEqual([done.moved, done.created], [[{ from: join(dir, "c.jpg"), to: join(dir, "Neu/c.jpg") }], [join(dir, "Neu")]]);
	assert.match(movesText(done, dir), /Not moved: line 1 \(a\.jpg\): '1 a\.jpg' already exists there; line 2 \(b\.jpg\): ENOENT/);
	assert.deepEqual([await readFile(join(dir, "1 a.jpg"), "utf8"), await readFile(join(dir, "a.jpg"), "utf8"), await exists(join(dir, "Neu/Tief"))], ["theirs", "a.jpg", false]);
});

test("move_files to \"trash\": into the Trash (never deleted), with the place for undo; only that exact word", async () => {
	const { isTrash, trashOne } = await import("./files.ts");
	const { existsSync, mkdirSync, writeFileSync } = await import("node:fs");
	const dir = await mkdtemp(join(root, "trash-"));
	writeFileSync(join(dir, "alt.pdf"), "x");
	mkdirSync(join(dir, "sub"));
	writeFileSync(join(dir, "sub", "alt.pdf"), "y");
	process.env.PIPPA_TRASH_DIR = join(dir, ".Trash");
	try {
		const [result, second] = await Promise.all([trashOne("alt.pdf", dir, () => {}), trashOne("sub/alt.pdf", dir, () => {})]);
		assert.equal(existsSync(join(dir, "alt.pdf")), false);
		assert.equal(result.details.from, join(dir, "alt.pdf"));
		assert.equal(result.details.trash, true);
		assert.ok(existsSync(result.details.to), "the file is in the Trash, not gone");
		assert.ok(existsSync(second.details.to) && second.details.to !== result.details.to, "two files trashed in the same millisecond never collide");
		await assert.rejects(trashOne("alt.pdf", dir, () => {}), /Not found/);
	} finally { delete process.env.PIPPA_TRASH_DIR; }
	assert.ok(isTrash("trash") && isTrash(" Trash "));
	assert.ok(!isTrash("trash.txt") && !isTrash("~/trash") && !isTrash(undefined));
});
