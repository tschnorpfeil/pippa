import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtemp, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { backUp } from "./pippa-assist.ts";

test("the kept copy carries Finder tags and other extended attributes", { skip: process.platform !== "darwin" }, async () => {
	const dir = await mkdtemp(join(tmpdir(), "pippa-backup-"));
	const file = join(dir, "Tagged.txt");
	await writeFile(file, "alt");
	execFileSync("/usr/bin/xattr", ["-w", "com.apple.metadata:_kMDItemUserTags", "Steuer", file]);
	execFileSync("/usr/bin/xattr", ["-w", "org.example.note", "behalten", file]);
	const copy = await backUp(file, join(dir, "Backups"));
	assert.equal(await readFile(copy, "utf8"), "alt");
	const names = execFileSync("/usr/bin/xattr", [copy], { encoding: "utf8" });
	assert.ok(names.includes("com.apple.metadata:_kMDItemUserTags") && names.includes("org.example.note"), names);
	// A second copy in the same second never replaces the first.
	const second = await backUp(file, join(dir, "Backups"), new Date());
	assert.notEqual(second, copy);
});
