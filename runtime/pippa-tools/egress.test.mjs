// The online AI's guard (egress.ts) and its native readiness (pippa-mcp.ts), without Pi and without a model.
//
//   node --experimental-strip-types --test runtime/pippa-tools/egress.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";

const { egress, blockReason, onlyAllowedTools, hideWorkingFolder, HIDDEN_FOLDER } = await import("./egress.ts");
const { requiredTools, discoverNativeTools, REQUIRED_TOOLS, READ_ONLY_TOOLS, serverConfig, withCodemode } = await import("./pippa-mcp.ts");

const online = { PIPPA_EGRESS: "online", PIPPA_EGRESS_TOOLS: "ask,web_search,mcp__pippa__calendar_add" };

test("egress: off without the variable; an unknown value allows nothing", () => {
	assert.equal(egress({}), undefined);
	assert.deepEqual([...egress(online).tools], ["ask", "web_search", "mcp__pippa__calendar_add"]);
	assert.deepEqual([...egress({ PIPPA_EGRESS: "cloud", PIPPA_EGRESS_TOOLS: "read,bash" }).tools], []);
});

test("egress: every tool outside the list is blocked with a sentence for the person", () => {
	const guard = egress(online);
	for (const tool of ["read", "bash", "edit", "write", "search_files", "list_folder", "move_files", "remember", "mcp__pippa__mail_read", "mcp__pippa__front_read"]) {
		assert.match(blockReason(guard, tool), /stays_on_mac/, tool);
	}
	const guidance = JSON.parse(blockReason(guard, "mcp__pippa__mail_read")).next;
	assert.doesNotMatch(guidance, /Settings/);
	assert.match(guidance, /\+/);
	assert.match(guidance, /Mac access/);
	assert.equal(blockReason(guard, "ask"), undefined);
	assert.equal(blockReason(guard, "mcp__pippa__calendar_add"), undefined);
});

test("egress: provider requests carry only listed tools, in every request shape", () => {
	const guard = egress(online);
	const chat = { tools: [{ type: "function", function: { name: "read" } }, { type: "function", function: { name: "ask" } }] };
	const anthropic = { tools: [{ name: "bash", input_schema: {} }], tool_choice: { type: "auto" } };
	assert.deepEqual(onlyAllowedTools(guard, chat).tools.map((t) => t.function.name), ["ask"]);
	const none = onlyAllowedTools(guard, anthropic);
	assert.equal(none.tools, undefined); assert.equal(none.tool_choice, undefined);
	assert.equal(onlyAllowedTools(guard, { tools: [{ name: "ask" }] }), undefined, "unchanged requests stay as they are");
});

test("egress: a forced tool_choice naming a removed tool goes with it, in every request shape", () => {
	const guard = egress(online);
	const chat = { tools: [{ type: "function", function: { name: "read" } }, { type: "function", function: { name: "ask" } }],
		tool_choice: { type: "function", function: { name: "read" } } };
	const responses = { tools: [{ type: "function", name: "bash" }, { type: "function", name: "ask" }], tool_choice: { type: "function", name: "bash" } };
	const anthropic = { tools: [{ name: "write", input_schema: {} }, { name: "ask", input_schema: {} }], tool_choice: { type: "tool", name: "write" } };
	for (const payload of [chat, responses, anthropic]) {
		const next = onlyAllowedTools(guard, payload);
		assert.equal(next.tools.length, 1);
		assert.equal("tool_choice" in next, false, JSON.stringify(payload.tool_choice));
	}
	const kept = onlyAllowedTools(guard, { ...anthropic, tool_choice: { type: "tool", name: "ask" } });
	assert.deepEqual(kept.tool_choice, { type: "tool", name: "ask" }, "a choice naming a kept tool stays");
	assert.deepEqual(onlyAllowedTools(guard, { ...chat, tool_choice: "auto" }).tool_choice, "auto", "a choice naming no tool stays");
	const allowedOnly = onlyAllowedTools(guard, { tools: [{ name: "ask" }], tool_choice: { type: "tool", name: "bash" } });
	assert.equal("tool_choice" in allowedOnly, false, "a disallowed tool_choice is dropped even when tools needed no filtering");
});

test("egress: Pi's working-folder section is replaced", () => {
	const event = { systemPromptOptions: { sections: { memory: "x" } } };
	hideWorkingFolder(event);
	assert.equal(event.systemPromptOptions.sections.cwd, HIDDEN_FOLDER);
});

// pippa-tools.ts itself needs Pi's packages; real-pi-online.test.mjs runs it in the real Pi.

test("readiness online: exactly the allowed Pippa tools, and any other one registered is a mismatch", async () => {
	assert.deepEqual(requiredTools({}).required, REQUIRED_TOOLS);
	const expected = requiredTools(online);
	assert.deepEqual(expected.required, ["mcp__pippa__calendar_add"]);
	assert.equal(expected.forbidden.length, REQUIRED_TOOLS.length + 5);
	assert.ok(expected.forbidden.includes("mcp__pippa__app_use") && expected.forbidden.includes("mcp__pippa__whatsapp_search"));
	const config = serverConfig({ PIPPA_MCP_URL: "http://127.0.0.1:1/mcp", PIPPA_MCP_TOKEN: "ab".repeat(32) });
	const fake = (names) => ({
		getMcpServers: () => [{ name: "pippa", config: { ...config } }],
		getAllTools: () => names.map((name) => ({ name })), getActiveTools: () => names,
	});
	assert.equal((await discoverNativeTools(fake(["mcp__pippa__calendar_add"]), config, 0, undefined, expected)).status, "ready");
	assert.equal((await discoverNativeTools(fake(["mcp__pippa__calendar_add", "mcp__pippa__mail_read"]), config, 0, undefined, expected)).status,
		"registrationMismatch");
});

test("a task's run has task_done, the browser only where the app says so, no way to make more tasks, and only readers unless it may change things", () => {
	const name = (tool) => `mcp__pippa__${tool}`;
	const reads = requiredTools({ PIPPA_TASK: "reads", PIPPA_TASKS: "1", PIPPA_APP_USE: "1" }), changes = requiredTools({ PIPPA_TASK: "changes" });
	assert.deepEqual(reads.required, [...READ_ONLY_TOOLS, name("task_done"), name("task_news"), name("task_wait")]);
	for (const tool of ["calendar_add", "mail_send", "browse", "tasks", "app_use"]) assert.ok(reads.forbidden.includes(name(tool)), tool);
	assert.ok(changes.required.includes(name("mail_send")) && changes.required.includes(name("task_done")));
	for (const tool of ["browse", "tasks", "app_use"]) assert.ok(changes.forbidden.includes(name(tool)), tool);
	assert.deepEqual(requiredTools({ PIPPA_TASK: "anything" }).required, reads.required, "an unknown value never means more");
	assert.deepEqual(requiredTools({ ...online, PIPPA_TASK: "changes" }).required, [], "never with a restricted online AI");
	for (const rights of ["reads", "changes"]) {
		const browses = requiredTools({ PIPPA_TASK: rights, PIPPA_TASK_BROWSER: "1" });
		assert.ok(browses.required.includes(name("browse")) && !browses.forbidden.includes(name("browse")), `${rights}: the browser where the app says so`);
	}
	for (const less of [{ PIPPA_TASK: "changes", PIPPA_TASK_BROWSER: "yes" }, { PIPPA_TASK: "anything", PIPPA_TASK_BROWSER: "1" }, { ...online, PIPPA_TASK: "changes", PIPPA_TASK_BROWSER: "1" }]) {
		const tools = requiredTools(less);
		assert.ok(!tools.required.includes(name("browse")) && tools.forbidden.includes(name("browse")), JSON.stringify(less));
	}
	const chat = requiredTools({ PIPPA_TASKS: "1" });
	assert.ok(chat.required.includes(name("tasks")) && chat.forbidden.includes(name("task_done")));
});

test("app_use: required with the person's switch, a mismatch without it, for a task and for a restricted online AI", async () => {
	const appUse = "mcp__pippa__app_use";
	const config = serverConfig({ PIPPA_MCP_URL: "http://127.0.0.1:1/mcp", PIPPA_MCP_TOKEN: "ab".repeat(32) });
	const fake = (names) => ({
		getMcpServers: () => [{ name: "pippa", config: { ...config } }],
		getAllTools: () => names.map((name) => ({ name })), getActiveTools: () => names,
	});
	const state = async (env, names) => (await discoverNativeTools(fake(names), config, 0, undefined, requiredTools(env))).status;
	const all = [...REQUIRED_TOOLS, appUse];
	assert.equal(await state({ PIPPA_APP_USE: "1" }, all), "ready");
	assert.equal(await state({ PIPPA_APP_USE: "1" }, REQUIRED_TOOLS), "toolsUnavailable");
	assert.equal(await state({}, REQUIRED_TOOLS), "ready");
	assert.equal(await state({}, all), "registrationMismatch");
	assert.equal(await state({ PIPPA_TASK: "reads", PIPPA_APP_USE: "1" }, [...READ_ONLY_TOOLS, appUse]), "registrationMismatch");
	assert.equal(await state({ ...online, PIPPA_APP_USE: "1" }, ["mcp__pippa__calendar_add", appUse]), "registrationMismatch");
	assert.equal(await state({ PIPPA_EGRESS: "online", PIPPA_EGRESS_TOOLS: `ask,${appUse}`, PIPPA_APP_USE: "1" }, [appUse]), "registrationMismatch",
		"not even when the app's own list named it");
});

test("whatsapp_search: required once the person chose the folder, a mismatch otherwise and for a restricted online AI", async () => {
	const chats = "mcp__pippa__whatsapp_search";
	const config = serverConfig({ PIPPA_MCP_URL: "http://127.0.0.1:1/mcp", PIPPA_MCP_TOKEN: "ab".repeat(32) });
	const fake = (names) => ({
		getMcpServers: () => [{ name: "pippa", config: { ...config } }],
		getAllTools: () => names.map((name) => ({ name })), getActiveTools: () => names,
	});
	const state = async (env, names) => (await discoverNativeTools(fake(names), config, 0, undefined, requiredTools(env))).status;
	const all = [...REQUIRED_TOOLS, chats];
	assert.equal(await state({ PIPPA_WHATSAPP: "1" }, all), "ready");
	assert.equal(await state({ PIPPA_WHATSAPP: "1" }, REQUIRED_TOOLS), "toolsUnavailable");
	assert.equal(await state({}, all), "registrationMismatch");
	assert.equal(await state({ PIPPA_EGRESS: "online", PIPPA_EGRESS_TOOLS: `ask,${chats}`, PIPPA_WHATSAPP: "1" }, [chats]), "registrationMismatch",
		"not even when the app's own list named it");
});
