// Loop brake, date line and safety net (pippa-assist.ts) without Pi and without a model: a stand-in `pi` takes the handlers, the
// tests call `tool_call` and `tool_result` like Pi itself.
//
//   node --experimental-strip-types --test runtime/pippa-tools/assist.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";

const { default: assist } = await import("./pippa-assist.ts");
const builtin = (name) => ({ name, sourceInfo: { path: `builtin:${name}`, source: "builtin" } });
const tools = ["read", "write", "edit", "bash"].map(builtin);

test("loop brake: an identical call stops after two failures or four runs; other arguments still run", async () => {
	const { loopBrake } = await import("./pippa-assist.ts");
	const counts = new Map(), keys = new Map();
	const input = { time: "18:00", title: "Müll" };
	// A change that worked once is not done twice.
	const c0 = new Map(), k0 = new Map();
	assert.equal(loopBrake(c0, k0, "a1", "mcp__pippa__reminder_add", { title: "Müll" }, true), undefined);
	c0.get(k0.get("a1")).successes++;
	assert.match(loopBrake(c0, k0, "a2", "mcp__pippa__reminder_add", { title: "Müll" }, true), /would make a duplicate/);
	const ran = [];
	for (let i = 0; i < 4; i++) {
		const stop = loopBrake(counts, keys, `f${i}`, "mcp__pippa__reminder_add", input);
		ran.push(!stop);
		if (!stop) counts.get(keys.get(`f${i}`)).failures++;
	}
	assert.deepEqual(ran, [true, true, false, false]);
	assert.match(loopBrake(counts, keys, "f9", "mcp__pippa__reminder_add", input), /already failed 2 times/);
	const c2 = new Map(), k2 = new Map();
	const reads = Array.from({ length: 6 }, (_, i) => !loopBrake(c2, k2, `r${i}`, "read", { path: "a.txt" }));
	assert.deepEqual(reads, [true, true, true, true, false, false]);
	assert.equal(loopBrake(c2, k2, "r9", "read", { path: "b.txt" }), undefined);
});

test("duplicate changes ignore object field order, preserve array order, and wait for pending calls", async () => {
	const { loopBrake } = await import("./pippa-assist.ts");
	const counts = new Map(), keys = new Map();
	const first = { folder: "/fake", groups: [{ into: "Letters", files: ["a.txt", "b.txt"] }] };
	const reordered = { groups: [{ files: ["a.txt", "b.txt"], into: "Letters" }], folder: "/fake" };
	assert.equal(loopBrake(counts, keys, "first", "move_files", first, true), undefined);
	assert.match(loopBrake(counts, keys, "pending", "move_files", reordered, true), /already running/);
	counts.get(keys.get("first")).failures++;
	assert.equal(loopBrake(counts, keys, "retry", "move_files", reordered, true), undefined, "a failed change can be retried");
	counts.get(keys.get("retry")).successes++;
	assert.match(loopBrake(counts, keys, "duplicate", "move_files", first, true), /would make a duplicate/);
	assert.equal(loopBrake(counts, keys, "different", "move_files", {
		folder: "/fake", groups: [{ into: "Letters", files: ["b.txt", "a.txt"] }],
	}, true), undefined, "arrays can carry meaningful order and are not sorted");
});

function loopHarness() {
	const handlers = {}, entries = [];
	let aborted = 0;
	assist({ registerTool: () => {},  on: (name, fn) => handlers[name] = fn, appendEntry: (type, data) => entries.push({ type, data }) });
	const ctx = { abort: () => aborted++ };
	return { handlers, entries, get aborted() { return aborted; },
		/** What Pi sends for a message of the person. */
		async answer() { await handlers.before_agent_start?.({ messageType: "user", prompt: "x" }); await handlers.agent_start?.({}); },
		async call(id, tool, input, { validates = true, isError = false, content = [] } = {}) {
		const event = { toolName: tool, toolCallId: id, input };
		await handlers.tool_execution_start({ ...event, args: input }, ctx);
		const blocked = validates ? await handlers.tool_call(event, ctx) : undefined;
		const failed = isError || !validates || Boolean(blocked);
		// Pi does not emit tool_result for unknown tools, invalid arguments or extension-blocked calls.
		if (validates && !blocked) await handlers.tool_result({ ...event, isError: failed, content }, ctx);
		await handlers.tool_execution_end({ ...event, isError: failed, result: { content } }, ctx);
		return blocked;
	} };
}

test("uncertain native writes are terminal for this answer and never reported as successful duplicates", async () => {
	for (const tool of ["mcp__pippa__calendar_add", "mcp__pippa__reminder_add", "mcp__pippa__mail_draft", "mcp__pippa__mail_move",
		"mcp__pippa__calendar_update", "mcp__pippa__reminder_update", "mcp__pippa__prepare_files", "mcp__pippa__mail_send"]) {
		for (const isError of [false, true]) {
			const run = loopHarness();
			const input = { title: "Fixture", date: "2026-10-22" };
			// Actual Pippa MCP payload: an unconfirmed native write is not an MCP error, but was not confirmed done.
			const content = [{ type: "text", text: JSON.stringify({ done: false, state: "unclear", sent: false,
				tell: "Please check the app before trying again.", next: "Do not retry this action automatically." }) }];
			assert.equal(await run.call("first", tool, input, { content, isError }), undefined);
			const blocked = await run.call("retry", tool, { date: input.date, title: input.title });
			assert.match(blocked.reason, /an unclear outcome/);
			assert.match(blocked.reason, /Check the native app before trying again/);
			assert.doesNotMatch(blocked.reason, /It is done|already worked|already running/);
			assert.equal(await run.call("different", tool, { ...input, title: "Another fixture" }), undefined);
			await run.answer();
			assert.equal(await run.call("new-answer", tool, input), undefined, "uncertainty does not persist across answers");
		}
	}
});

test("mail_send: an identical call after a sent or unclear outcome is stopped; a changed draft may be asked again", async () => {
	const tool = "mcp__pippa__mail_send", input = { draft: "d0123456789ab" };
	const sent = loopHarness();
	const done = [{ type: "text", text: JSON.stringify({ done: true, state: "sent", sent: true, verified: "1 of 1" }) }];
	assert.equal(await sent.call("first", tool, input, { content: done }), undefined);
	assert.match((await sent.call("again", tool, input)).reason, /already worked/);
	const unclear = loopHarness();
	const notInSent = [{ type: "text", text: JSON.stringify({ done: false, state: "unclear", tell: "Mail took the mail, but Pippa could not confirm it in Sent." }) }];
	assert.equal(await unclear.call("first", tool, input, { content: notInSent }), undefined);
	assert.match((await unclear.call("again", tool, input)).reason, /an unclear outcome/);
	const changed = loopHarness();
	const notSent = [{ type: "text", text: JSON.stringify({ done: false, status: "draft_changed", dispatched: false, sent: false }) }];
	assert.equal(await changed.call("first", tool, input, { content: notSent, isError: true }), undefined);
	assert.equal(await changed.call("ask-again", tool, input), undefined, "nothing left, so the person may be asked once more");
});

test("explicit native dispatched/unclear status blocks retries even when MCP flags an error", async () => {
	for (const status of [{ status: "unclear" }, { status: "dispatched" }, { state: "dispatched" }, { dispatched: true }]) {
		const run = loopHarness(), tool = "mcp__pippa__reminder_add", input = { title: "Fixture" };
		const content = [{ type: "text", text: JSON.stringify({ done: false, ...status }) }];
		assert.equal(await run.call("first", tool, input, { content, isError: true }), undefined);
		assert.match((await run.call("retry", tool, input)).reason, /an unclear outcome/);
	}
});

test("structured native refusals can retry; result prose and nested data do not override their top-level status", async () => {
	const payloads = [
		{ done: false, status: "failed", dispatched: false },
		{ done: false, status: "invalid_arguments" },
		{ done: false, status: "stale_ref", dispatched: false },
		{ done: false, status: "has_attendees", dispatched: false },
		{ done: false, status: "changed", dispatched: false },
		{ done: false, status: "failed", tell: "unclear dispatched" },
		{ done: false, status: "failed", data: { state: "unclear", dispatched: true } },
	];
	for (const payload of payloads) {
		const run = loopHarness(), tool = "mcp__pippa__reminder_add", input = { title: "Fixture" };
		const content = [{ type: "text", text: typeof payload === "string" ? payload : JSON.stringify(payload) }];
		assert.equal(await run.call("first", tool, input, { content, isError: true }), undefined);
		assert.equal(await run.call("retry", tool, input, { content, isError: true }), undefined);
		assert.match((await run.call("third", tool, input)).reason, /already failed 2 times/);
	}
	for (const tool of ["write", "mcp__other__reminder_add", "mcp__pippa__read_document"]) {
		const run = loopHarness(), input = { path: "/fake/fixture.txt" };
		const content = [{ type: "text", text: JSON.stringify({ done: false, state: "unclear", dispatched: true }) }];
		assert.equal(await run.call("first", tool, input, { content, isError: true }), undefined);
		assert.equal(await run.call("retry", tool, input), undefined, "only native mutation result statuses count");
	}
});

test("lost or malformed native replies block repeats, while validation rejects remain retryable", async () => {
	for (const payload of ["Connection closed", '{"done":false,"state":"unclear"', {}, { done: 1 },
		{ done: false, status: "failed", dispatched: "true" }, { done: false, status: "failed", dispatched: 1 },
		{ done: false, status: "failed", dispatched: null }]) {
		const run = loopHarness(), tool = "mcp__pippa__reminder_add", input = { title: "Fixture" };
		const content = [{ type: "text", text: typeof payload === "string" ? payload : JSON.stringify(payload) }];
		assert.equal(await run.call("first", tool, input, { content, isError: true }), undefined);
		for (let n = 0; n < 3; n++) {
			const blocked = await run.call(`retry${n}`, tool, input);
			assert.match(blocked.reason, /an unclear outcome/);
			assert.equal(JSON.parse(blocked.reason).status, "not_dispatched", "a blocked retry is distinct from the original uncertain effect");
		}
		assert.equal(run.aborted, 1);
	}
	const run = loopHarness(), tool = "mcp__pippa__reminder_add", input = { wrong_title: "Fixture" };
	assert.equal(await run.call("invalid", tool, input, { validates: false }), undefined);
	assert.equal(await run.call("retry", tool, input, { validates: false }), undefined);
	assert.match((await run.call("third", tool, input)).reason, /already failed 2 times/);
});

test("a confirmed native success stays confirmed after multiple blocked duplicate calls", async () => {
	const run = loopHarness(), tool = "mcp__pippa__reminder_add", input = { title: "Fixture" };
	await run.call("first", tool, input, { content: [{ type: "text", text: '{"done":true}' }] });
	for (let n = 0; n < 3; n++) {
		const block = await run.call(`duplicate${n}`, tool, input);
		assert.match(JSON.parse(block.reason).tell, /already worked/);
		assert.doesNotMatch(block.reason, /unclear outcome/);
	}
});

test("file preparation does not duplicate a verified result, while a requested change of page order can run", async () => {
	const run = loopHarness(), tool = "mcp__pippa__prepare_files";
	const input = { paths: ["/fixture/first.pdf", "/fixture/second.jpg"], quality: "balanced", size_limit_mb: 5 };
	const content = [{ type: "text", text: JSON.stringify({ done: true, path: "/fixture/result.pdf", bytes: 3_000_000 }) }];
	assert.equal(await run.call("first", tool, input, { content }), undefined);
	const duplicate = await run.call("duplicate", tool, { size_limit_mb: 5, quality: "balanced", paths: input.paths });
	assert.match(JSON.parse(duplicate.reason).tell, /already worked/);
	assert.equal(await run.call("new-order", tool, { ...input, paths: [...input.paths].reverse() }, { content }), undefined);
});

test("unknown tools and invalid arguments cannot bypass the loop brake before tool_call", async () => {
	for (const [tool, input] of [["invented_tool", { query: "invoice" }], ["read", { wrong_path: "/fake/invoice.txt" }]]) {
		const run = loopHarness();
		for (let i = 0; i < 5; i++) await run.call(`bad${i}`, tool, input, { validates: false });
		assert.equal(run.aborted, 1, tool);
		assert.equal(run.entries.find((entry) => entry.type === "pippa-loop-stop")?.data.tool, tool);
	}
});

test("executed results count once, and distinct invalid calls consume the same overall budget", async () => {
	const { MAX_CALLS } = await import("./pippa-assist.ts");
	const run = loopHarness();
	assert.equal(await run.call("fail1", "read", { path: "/fake/missing.txt" }, { isError: true }), undefined);
	assert.equal(await run.call("fail2", "read", { path: "/fake/missing.txt" }, { isError: true }), undefined);
	assert.match((await run.call("fail3", "read", { path: "/fake/missing.txt" })).reason, /already failed 2 times/);
	assert.equal(run.aborted, 0);
	await run.answer();
	for (let i = 0; i < MAX_CALLS + 3; i++) await run.call(`invalid${i}`, `invented_${i}`, {}, { validates: false });
	assert.equal(run.aborted, 1);
});

test('call budget: different calls still stop after MAX_CALLS per answer, then the answer ends; a new answer starts fresh', async () => {
 const { MAX_CALLS } = await import('./pippa-assist.ts');
 const handlers={},entries=[];let aborted=0;
 assist({ registerTool: () => {}, on:(name,fn)=>handlers[name]=fn,getAllTools:()=>tools,appendEntry:(type,data)=>entries.push({type,data})});
 const ctx={abort:()=>aborted++};
 await handlers.before_agent_start({});
 const blocked=[];
 for(let i=0;i<MAX_CALLS+3;i++){
  const event={toolName:'mcp__pippa__read_document',input:{path:`/fake/Downloads/beleg_${i}.pdf`},toolCallId:'r'+i};
  const block=await handlers.tool_call(event,ctx);
  if(block)blocked.push(block.reason);else await handlers.tool_result({...event,isError:false,content:[{type:'text',text:'ok'}]},ctx);
 }
 assert.equal(blocked.length,3);
 assert.match(blocked[0],/Answer the user now/);
 assert.equal(aborted,1);
 assert.equal(entries.filter(x=>x.type==='pippa-loop-stop').length,1);
 await handlers.before_agent_start({});
 assert.equal(await handlers.tool_call({toolName:'mcp__pippa__read_document',input:{path:'/fake/a.pdf'},toolCallId:'n1'},ctx),undefined);
});

test("app_use: a table is filled without using up the answer's calls, then she stops and says so once", async () => {
	const { APP_USE, APP_CALLS, MAX_CALLS } = await import("./pippa-assist.ts");
	assert.ok(APP_CALLS >= 25 && APP_CALLS <= 100, "twelve cells fit; nothing runs on for ever");
	const run = loopHarness(), done = [{ type: "text", text: JSON.stringify({ done: true, dispatched: true }) }];
	await run.answer();
	for (let i = 1; i <= APP_CALLS; i++) assert.equal(await run.call(`s${i}`, APP_USE, { action: "act", do: "set", ref: `@a${i}`, text: `${i}` }, { content: done }), undefined);
	assert.equal(await run.call("other", "mcp__pippa__read_document", { path: "/fake/a.pdf" }), undefined, "steps in apps leave the other calls alone");
	const over = await run.call("over", APP_USE, { action: "see" });
	assert.equal(JSON.parse(over.reason).status, "not_dispatched");
	assert.match(JSON.parse(over.reason).tell, /press Continue/);
	await run.call("over2", APP_USE, { action: "see", app: "Numbers" });
	assert.deepEqual(run.entries.filter((entry) => entry.data.steps).map((entry) => entry.data), [{ v: 1, tool: APP_USE, steps: APP_CALLS }], "the chat hears it once");
	assert.equal(run.aborted, 0);
	await run.answer();
	assert.equal(await run.call("next", APP_USE, { action: "see" }), undefined, "Continue is a new answer");
	// Other calls keep their own limit, and steps from a script count too.
	for (let i = 1; i <= MAX_CALLS; i++) assert.equal(await run.call(`r${i}`, "mcp__pippa__read_document", { path: `/fake/${i}.pdf` }), undefined);
	assert.match((await run.call("r-over", "mcp__pippa__read_document", { path: "/fake/z.pdf" })).reason, /already used 20 tool calls/);
	const script = loopHarness();
	await script.answer();
	let blocked;
	for (let i = 1; i <= APP_CALLS + 1; i++) blocked = await script.handlers.tool_call({ toolName: APP_USE, input: { action: "act", do: "press", ref: `@a${i}` }, toolCallId: `c${i}`, parentToolCallId: "s" }, {});
	assert.match(blocked.reason, /press Continue/);
});

test("the limits count per answer of the person: a retry after a rate limit or a compaction starts nothing afresh", async () => {
	const { APP_USE, APP_CALLS, MAX_CALLS } = await import("./pippa-assist.ts");
	const run = loopHarness(), done = [{ type: "text", text: JSON.stringify({ done: true, dispatched: true }) }];
	/** What Pi sends when it goes on by itself: the loop ends and starts again, without a new message. */
	const again = async () => { await run.handlers.agent_end?.({ messages: [] }); await run.handlers.agent_start?.({}); };
	const step = (i) => run.call(`s${i}`, APP_USE, { action: "act", do: "set", ref: `@a${i}`, text: `${i}` }, { content: done });
	await run.answer();
	for (let i = 1; i <= APP_CALLS; i++) { if (i % 20 === 0) await again(); assert.equal(await step(i), undefined, `step ${i}`); }
	await again();
	assert.match(JSON.parse((await step(APP_CALLS + 1)).reason).tell, /press Continue/, "step 61 of one answer");
	await again();
	assert.match(JSON.parse((await step(APP_CALLS + 2)).reason).tell, /press Continue/);
	assert.equal(run.entries.filter((entry) => entry.data.steps).length, 1, "the chat hears it once");
	// The other limits and the brake on repeating a change hold as long.
	await run.answer();
	assert.equal(await step(1), undefined, "Continue or a new question is a new answer");
	const unclear = [{ type: "text", text: JSON.stringify({ done: false, state: "unclear" }) }];
	assert.equal(await run.call("mail", "mcp__pippa__mail_send", { draft: "d1" }, { content: unclear }), undefined);
	await again();
	assert.match((await run.call("mail2", "mcp__pippa__mail_send", { draft: "d1" })).reason, /an unclear outcome/);
	for (let i = 2; i < MAX_CALLS; i++) { if (i === 9) await again(); assert.equal(await run.call(`r${i}`, "mcp__pippa__read_document", { path: `/fake/${i}.pdf` }), undefined, `call ${i}`); }
	assert.match((await run.call("r-over", "mcp__pippa__read_document", { path: "/fake/z.pdf" })).reason, /already used 20 tool calls/);
});

test("app_use: a step with an unclear outcome is not repeated; one that worked, a scroll or another look may be", async () => {
	const { APP_USE } = await import("./pippa-assist.ts");
	const press = { action: "act", do: "press", ref: "@a7" }, text = (value) => [{ type: "text", text: JSON.stringify(value) }];
	for (const content of [text({ done: false, status: "unclear", dispatched: true }), [], [{ type: "text", text: "connection lost" }]]) {
		const run = loopHarness();
		assert.equal(await run.call("first", APP_USE, press, { content }), undefined);
		assert.match(JSON.parse((await run.call("again", APP_USE, { ref: "@a7", do: "press", action: "act" })).reason).tell, /an unclear outcome/);
		assert.equal(await run.call("look", APP_USE, { action: "see" }, { content }), undefined);
		assert.equal(await run.call("look2", APP_USE, { action: "see" }, { content }), undefined, "a look changes nothing");
	}
	const run = loopHarness();
	for (let i = 0; i < 8; i++) assert.equal(await run.call(`plus${i}`, APP_USE, press, { content: text({ done: true, dispatched: true }) }), undefined, "eight times + is eight steps");
	for (const status of ["paused", "stale_ref", "declined"]) {
		const refused = loopHarness(), content = text({ done: false, status, dispatched: false });
		assert.equal(await refused.call("first", APP_USE, press, { content }), undefined);
		assert.equal(await refused.call("again", APP_USE, press, { content }), undefined, `${status} did nothing, so it may be asked once more`);
		assert.match(JSON.parse((await refused.call("third", APP_USE, press)).reason).tell, /already failed 2 times/);
	}
});

test('loop stop is distinct from manual Stop and preserves actual search locations', async () => {
 const handlers={},entries=[];let aborted=0;
  assist({ registerTool: () => {}, on:(name,fn)=>handlers[name]=fn,getAllTools:()=>tools,appendEntry:(type,data)=>entries.push({type,data})});
 const ctx={abort:()=>aborted++};
 await handlers.before_agent_start({});
 const input={command:'mdfind -onlyin ~/Documents Kaution'};
 for(let i=0;i<7;i++){
  const event={toolName:'bash',input,toolCallId:'search'+i};
  const block=await handlers.tool_call(event,ctx);
  if(!block)await handlers.tool_result({...event,isError:false,content:[{type:'text',text:'/fake/Documents/beleg.pdf\n'}]},ctx);
 }
 const stops=entries.filter(x=>x.type==='pippa-loop-stop');
 assert.equal(aborted,1);assert.equal(stops.length,1);
 assert.deepEqual(stops[0].data.files,['/fake/Documents/beleg.pdf']);
 assert.equal(stops[0].data.searched,true);
 await handlers.before_agent_start({});
 for(let i=0;i<7;i++){
  const event={toolName:'bash',input,toolCallId:'empty'+i};
  const block=await handlers.tool_call(event,ctx);
  if(!block)await handlers.tool_result({...event,isError:false,content:[{type:'text',text:''}]},ctx);
 }
 assert.deepEqual(entries.filter(x=>x.type==='pippa-loop-stop').at(-1).data.files,[]);
});

test('verified search results are signalled only for search_files, not model-written JSON', async () => {
 const handlers={},entries=[];
  assist({ registerTool: () => {}, on:(name,fn)=>handlers[name]=fn,getAllTools:()=>tools,appendEntry:(type,data)=>entries.push({type,data})});
 const ctx={};
 const result={isError:false,content:[{type:'text',text:JSON.stringify({files:[{path:'/fake/Documents/beleg.pdf'}]})}]};
 await handlers.tool_call({toolName:'search_files',toolCallId:'real',input:{query:'Kaution'}},ctx);
 await handlers.tool_result({...result,toolName:'search_files',toolCallId:'real'},ctx);
 await handlers.tool_call({toolName:'bash',toolCallId:'fake',input:{command:'echo result'}},ctx);
 await handlers.tool_result({...result,toolName:'bash',toolCallId:'fake'},ctx);
 const found=entries.filter(e=>e.type==='pippa-search-result');
 assert.equal(found.length,1);assert.deepEqual(found[0].data.files,['/fake/Documents/beleg.pdf']);
});

test('files a folder listing or shell command showed become pippa-listed-files', async () => {
 const { listedFiles } = await import('./pippa-assist.ts');
 const k='/Users/remi/projects/Kinderbuch';
 const listing=JSON.stringify({folder:k,total:4,entries:[{name:'Bilder',path:k+'/Bilder',kind:'folder'},
  {name:'Kinderbuch_35cm_Gesamt.pdf',path:k+'/Kinderbuch_35cm_Gesamt.pdf',kind:'file',newest:true},{name:'Notiz (alt)',path:k+'/Notiz (alt)',kind:'file'}],left_out:1});
 assert.deepEqual(listedFiles('list_folder',[{type:'text',text:listing}]),[k+'/Kinderbuch_35cm_Gesamt.pdf',k+'/Notiz (alt)']);
 assert.deepEqual(listedFiles('list_folder',[{type:'text',text:JSON.stringify({folder:'/x',total:0,entries:[]})}]),[]);
 assert.deepEqual(listedFiles('list_folder',[{type:'text',text:'not json'}]),[]);
 assert.deepEqual(listedFiles('bash',[{type:'text',text:'/a/b.pdf\n/a/c/\nrelative.txt'}],'find /a -name "*.pdf"'),['/a/b.pdf']);
 assert.deepEqual(listedFiles('bash',[{type:'text',text:'b.pdf\nc.pdf'}],'ls -1 "/a/x y"'),['/a/x y/b.pdf','/a/x y/c.pdf']);
 assert.deepEqual(listedFiles('bash',[{type:'text',text:'-rw-r--r-- 1 b.pdf'}],'ls -la /a'),[]);
 const handlers={},entries=[];
 assist({ registerTool: () => {}, on:(name,fn)=>handlers[name]=fn,getAllTools:()=>tools,appendEntry:(type,data)=>entries.push({type,data})});
 await handlers.tool_call({toolName:'list_folder',toolCallId:'l',input:{path:'/Users/remi/projects/Kinderbuch'}},{});
 await handlers.tool_result({toolName:'list_folder',toolCallId:'l',isError:false,content:[{type:'text',text:listing}]},{});
 const listed=entries.filter(e=>e.type==='pippa-listed-files');
 assert.equal(listed.length,1);assert.equal(listed[0].data.files[0],'/Users/remi/projects/Kinderbuch/Kinderbuch_35cm_Gesamt.pdf');
 assert.equal(entries.filter(e=>e.type==='pippa-search-result').length,0);
});

test('loop stop preserves that a search left files out', async () => {
 const handlers={},entries=[];
  assist({ registerTool: () => {}, on:(name,fn)=>handlers[name]=fn,getAllTools:()=>tools,appendEntry:(type,data)=>entries.push({type,data})});
 const ctx={abort:()=>{}};
 const input={query:'Steuer'};
 for(const truncated of [true,false]){
  await handlers.before_agent_start({});
  const files=truncated?Array.from({length:20},(_,i)=>({path:`/fake/Documents/${i}.pdf`})) : [];
  for(let i=0;i<7;i++){
   const event={toolName:'search_files',input,toolCallId:`cap-${truncated}-${i}`};
   if(!await handlers.tool_call(event,ctx))await handlers.tool_result({...event,isError:false,content:[{type:'text',text:JSON.stringify({files,total:files.length+(truncated?180:0),...(truncated?{left_out:180}:{})})}]},ctx);
  }
  const stop=entries.filter(x=>x.type==='pippa-loop-stop').at(-1).data;
  assert.equal(stop.files.length,files.length);assert.equal(stop.truncated,truncated);
 }
});

test("today's date goes in front of each new message, a skill command stays first, steering stays as typed", async () => {
	const { todayLine, withToday } = await import("./pippa-assist.ts");
	const day = new Date(2026, 9, 9, 23, 30);
	assert.equal(todayLine(day), "[2026-10-09, Friday]");
	assert.equal(todayLine(new Date(2026, 0, 4)), "[2026-01-04, Sunday]");
	const line = "[2026-10-09, Friday]";
	assert.equal(withToday("Wie wird das Wetter morgen?", line), `${line}\nWie wird das Wetter morgen?`);
	assert.equal(withToday("/skill:fristen-erkennen Welche Fristen?\nmehr", line), `/skill:fristen-erkennen ${line}\nWelche Fristen?\nmehr`);
	assert.equal(withToday("/skill:stichpunkte", line), `/skill:stichpunkte ${line}`);
	assert.equal(withToday("/andere Vorlage", line), "/andere Vorlage");
	const handlers = {};
	assist({ registerTool: () => {},  on: (name, handler) => (handlers[name] = handler), registerTool() {}, getAllTools: () => tools, appendEntry() {} });
	// A startup slash command like `/pippa-native-ready` does not receive the date and must not suppress it for the first question.
	assert.deepEqual(await handlers.input({ type: "input", text: "/pippa-native-ready 00000000-0000-0000-0000-000000000000", source: "rpc" }), { action: "continue" });
	const sent = await handlers.input({ type: "input", text: "Hallo", source: "rpc" });
	assert.equal(sent.action, "transform");
	assert.match(sent.text, /^\[\d{4}-\d\d-\d\d, \w+day\]\nHallo$/);
	assert.deepEqual(await handlers.input({ type: "input", text: "Stopp", source: "rpc", streamingBehavior: "steer" }), { action: "continue" });
	// The same day again: unchanged. A new session starts over; so does a new day.
	assert.deepEqual(await handlers.input({ type: "input", text: "Und morgen?", source: "rpc" }), { action: "continue" });
	await handlers.session_start?.({ type: "session_start" }, {});
	assert.match((await handlers.input({ type: "input", text: "Neu", source: "rpc" })).text, /^\[\d{4}-\d\d-\d\d, \w+day\]\nNeu$/);
	const RealDate = Date;
	try {
		globalThis.Date = class extends RealDate { constructor(...a) { super(...(a.length ? a : [RealDate.now() + 36 * 3600 * 1000])); } };
		assert.match((await handlers.input({ type: "input", text: "Tags drauf", source: "rpc" })).text, /^\[.*\]\nTags drauf$/);
	} finally { globalThis.Date = RealDate; }
});

test("a copy of an old file has the backup date and survives pruning", async () => {
	const { mkdtemp, writeFile, readFile, readdir, rm, utimes } = await import("node:fs/promises");
	const { tmpdir } = await import("node:os");
	const { join } = await import("node:path");
	const { backUp, pruneBackups } = await import("./pippa-assist.ts");
	const dir = await mkdtemp(join(tmpdir(), "pippa-backup-"));
	try {
		const file = join(dir, "Brief.txt"), backups = join(dir, "Backups");
		await writeFile(file, "alt");
		const lastYear = new Date(Date.now() - 400 * 86_400_000);
		await utimes(file, lastYear, lastYear);
		const copy = await backUp(file, backups);
		assert.equal(await readFile(copy, "utf8"), "alt");
		await pruneBackups(backups);
		assert.equal((await readdir(backups)).length, 1);
	} finally {
		await rm(dir, { recursive: true, force: true });
	}
});

test("old copies go after BACKUP_DAYS", async () => {
	const { pruneBackups, BACKUP_DAYS } = await import("./pippa-assist.ts");
	const { mkdtemp, writeFile, readdir, utimes } = await import("node:fs/promises");
	const { tmpdir } = await import("node:os");
	const { join } = await import("node:path");
	const dir = await mkdtemp(join(tmpdir(), "pippa-prune-"));
	await writeFile(join(dir, "alt.txt"), "a");
	await writeFile(join(dir, "neu.txt"), "b");
	const old = new Date(Date.now() - (BACKUP_DAYS + 1) * 86_400_000);
	await utimes(join(dir, "alt.txt"), old, old);
	await pruneBackups(dir);
	assert.deepEqual(await readdir(dir), ["neu.txt"]);
});

test("what an answer changed is told to the app from the tools' own results, so it can be undone", async () => {
	const { changesOf } = await import("./pippa-assist.ts");
	assert.deepEqual(changesOf("edit", { pippaBefore: { file: "/u/a.txt", copy: "/b/a.txt" } }, false), [{ kind: "restore", file: "/u/a.txt", copy: "/b/a.txt" }]);
	assert.deepEqual(changesOf("write", { pippaBefore: { file: "/u/new.txt", created: true } }, false), [{ kind: "create", file: "/u/new.txt" }]);
	assert.deepEqual(changesOf("write", { pippaBefore: { file: "/u/new.txt", created: true } }, true), [], "failed: no confirmed new file to remove");
	assert.deepEqual(changesOf("move_files", { moved: [{ from: "/d/a.pdf", to: "/d/X/a.pdf" }], failed: [] }, false), [{ kind: "move", from: "/d/a.pdf", to: "/d/X/a.pdf" }]);
	assert.deepEqual(changesOf("move_files", { from: "/d/a.pdf", to: "/e/a.pdf" }, false), [{ kind: "move", from: "/d/a.pdf", to: "/e/a.pdf" }]);
	assert.deepEqual(changesOf("move_files", { moved: [{ from: "/d/a.pdf", to: "/d/X/Y/a.pdf" }], created: ["/d/X", "/d/X/Y"] }, false),
		[{ kind: "folder", file: "/d/X" }, { kind: "folder", file: "/d/X/Y" }, { kind: "move", from: "/d/a.pdf", to: "/d/X/Y/a.pdf" }], "undo goes backwards: the files first, then the folders from the inside");
	assert.deepEqual(changesOf("move_files", { from: "/d/a.pdf", to: "/e/a.pdf", created: ["/e"] }, false), [{ kind: "folder", file: "/e" }, { kind: "move", from: "/d/a.pdf", to: "/e/a.pdf" }]);
	assert.deepEqual(changesOf("move_files", { from: "/d/a.pdf", to: "/T/a.pdf", trash: true }, false), [{ kind: "trash", from: "/d/a.pdf", to: "/T/a.pdf" }]);
	assert.deepEqual(changesOf("move_files", { from: "/d/a.pdf", trash: true }, false), [], "unknown place in the Trash: nothing to take back");
	assert.deepEqual(changesOf("bash", { pippaKept: [{ file: "/u/a.txt", copy: "/b/a.txt" }] }, false), [{ kind: "restore", file: "/u/a.txt", copy: "/b/a.txt" }]);
	assert.deepEqual(changesOf("bash", { pippaKept: [{ file: "/u/a.txt", copy: "/b/a.txt" }] }, true), [{ kind: "restore", file: "/u/a.txt", copy: "/b/a.txt" }]);
	assert.deepEqual(changesOf("write", { pippaBefore: { file: "/u/a.txt", copy: "/b/a.txt" } }, true), [{ kind: "restore", file: "/u/a.txt", copy: "/b/a.txt" }]);
	assert.deepEqual(changesOf("bash", { pippaOnline: { command: "curl -sO\n https://example.org/a.pdf" } }, true),
		[{ kind: "external", label: "curl -sO https://example.org/a.pdf", unclear: true }], "an allowed online command that failed becomes an unclear external row");
	assert.deepEqual(changesOf("bash", { pippaOnline: { command: "curl -sO https://example.org/a.pdf", failed: true } }, false),
		[{ kind: "external", label: "curl -sO https://example.org/a.pdf", unclear: true }], "so does one shell.ts reports as failed");
	assert.deepEqual(changesOf("bash", { pippaOnline: { command: "curl -sO https://example.org/a.pdf", failed: false } }, false),
		[{ kind: "external", label: "curl -sO https://example.org/a.pdf" }], "one that ran is a plain external row");
	assert.deepEqual(changesOf("bash", {}, false), [], "a command that asked nothing has no row");
	assert.deepEqual(changesOf("read", {}, false), []);
});

test('call budget: callBudget uses route-provided PIPPA_MAX_CALLS and defaults to 20 when absent or invalid', async () => {
 const { MAX_CALLS, EXTENDED_MAX_CALLS, callBudget } = await import('./pippa-assist.ts');
 assert.equal(MAX_CALLS,20);
 assert.equal(EXTENDED_MAX_CALLS,80);
 assert.equal(callBudget({}),20);
 assert.equal(callBudget({PIPPA_MAX_CALLS:'80'}),80);
 assert.equal(callBudget({PIPPA_MAX_CALLS:' 200 '}),200);
 for(const bad of ['','abc','5','19','201','999','-80','80.5']){
  assert.equal(callBudget({PIPPA_MAX_CALLS:bad}),20);
 }
});

test('call budget: attempt keeps restricted online routes and handoffs at 20 even on 128k models unless PIPPA_MAX_CALLS grants more', async () => {
 const { overBudget } = await import('./pippa-assist.ts');
 assert.equal(overBudget(21,80),undefined);
 assert.match(overBudget(81,80),/used 80 tool calls/);
 const run=async(ctx)=>{
  const handlers={};
  assist({ registerTool: () => {}, on:(name,fn)=>handlers[name]=fn,getAllTools:()=>tools,appendEntry:()=>{}});
  await handlers.before_agent_start({});
  let blockedAt=0;
  for(let i=1;i<=90&&!blockedAt;i++){
   const event={toolName:'mcp__pippa__read_document',input:{path:`/fake/Downloads/beleg_${i}.pdf`},toolCallId:'b'+i};
   const block=await handlers.tool_call(event,ctx);
   if(block)blockedAt=i;else await handlers.tool_result({...event,isError:false,content:[{type:'text',text:'ok'}]},ctx);
  }
  return blockedAt;
 };
 const saved=process.env.PIPPA_MAX_CALLS;
 try{
  delete process.env.PIPPA_MAX_CALLS;
  assert.equal(await run({abort:()=>{},model:{contextWindow:16_384}}),21);
  assert.equal(await run({abort:()=>{},model:{contextWindow:128_000}}),21);
  process.env.PIPPA_MAX_CALLS='80';
  assert.equal(await run({abort:()=>{},model:{contextWindow:128_000}}),81);
  process.env.PIPPA_MAX_CALLS='40';
  assert.equal(await run({abort:()=>{}}),41);
 }finally{
  if(saved===undefined)delete process.env.PIPPA_MAX_CALLS;else process.env.PIPPA_MAX_CALLS=saved;
 }
});

test("script calls: nested calls leave the answer's budget alone, have their own bound, and never end the answer by it", async () => {
	const { MAX_CALLS, MAX_SCRIPT_CALLS, overScriptBudget } = await import("./pippa-assist.ts");
	assert.equal(MAX_SCRIPT_CALLS, 200);
	assert.equal(overScriptBudget(200), undefined);
	assert.match(overScriptBudget(201), /scripts already made 200 tool calls/);
	const handlers = {}, entries = [];
	let aborted = 0;
	assist({ registerTool: () => {}, on: (name, fn) => handlers[name] = fn, getAllTools: () => tools, appendEntry: (type, data) => entries.push({ type, data }) });
	const ctx = { abort: () => aborted++ };
	const saved = process.env.PIPPA_MAX_CALLS;
	delete process.env.PIPPA_MAX_CALLS;
	try {
		await handlers.before_agent_start({});
		assert.equal(await handlers.tool_call({ toolName: "codemode", input: { code: "…" }, toolCallId: "s" }, ctx), undefined);
		const blocked = [];
		for (let i = 1; i <= MAX_SCRIPT_CALLS + 5; i++) {
			const event = { toolName: "mcp__pippa__mail_search", input: { cursor: `c${i}` }, toolCallId: `s/${i}`, parentToolCallId: "s" };
			const block = await handlers.tool_call(event, ctx);
			if (block) blocked.push([i, block.reason]);
			else await handlers.tool_result({ ...event, isError: false, content: [{ type: "text", text: "{}" }] }, ctx);
		}
		assert.equal(blocked[0][0], MAX_SCRIPT_CALLS + 1, "the first call over the bound is stopped");
		assert.equal(blocked.length, 5);
		assert.match(blocked[0][1], /Return what the script has so far/);
		assert.equal(aborted, 0, "the script's bound does not end the answer");
		// The model's own calls still have their whole budget (the codemode call itself used one).
		for (let i = 1; i < MAX_CALLS; i++) {
			const event = { toolName: "read", input: { path: `/fake/${i}.txt` }, toolCallId: `top${i}` };
			assert.equal(await handlers.tool_call(event, ctx), undefined, `top-level call ${i}`);
			await handlers.tool_result({ ...event, isError: false, content: [{ type: "text", text: "ok" }] }, ctx);
		}
		assert.match((await handlers.tool_call({ toolName: "read", input: { path: "/fake/last.txt" }, toolCallId: "top-last" }, ctx)).reason, /used 20 tool calls/);
		// A new answer: the script bound starts fresh.
		await handlers.before_agent_start({});
		assert.equal(await handlers.tool_call({ toolName: "read", input: { path: "/x" }, toolCallId: "n/1", parentToolCallId: "n" }, ctx), undefined);
	} finally {
		if (saved === undefined) delete process.env.PIPPA_MAX_CALLS; else process.env.PIPPA_MAX_CALLS = saved;
	}
});

test("script calls: the loop brake still stops an identical change a script repeats, also from another script", async () => {
	const handlers = {};
	assist({ registerTool: () => {}, on: (name, fn) => handlers[name] = fn, getAllTools: () => tools, appendEntry: () => {} });
	const ctx = { abort: () => {} };
	await handlers.before_agent_start({});
	const event = (id, parent) => ({ toolName: "mcp__pippa__reminder_add", input: { title: "Müll" }, toolCallId: `${parent}/${id}`, parentToolCallId: parent });
	assert.equal(await handlers.tool_call(event(1, "a"), ctx), undefined);
	await handlers.tool_result({ ...event(1, "a"), isError: false, content: [{ type: "text", text: '{"done":true}' }] }, ctx);
	assert.match(JSON.parse((await handlers.tool_call(event(2, "a"), ctx)).reason).tell, /already worked/);
	assert.match(JSON.parse((await handlers.tool_call(event(1, "b"), ctx)).reason).tell, /already worked/);
});

test("tool names: a prefixed or unprefixed real name is renamed before Pi runs it; anything unclear stays", async () => {
	const { repairedToolName, withRepairedToolNames } = await import("./pippa-assist.ts");
	const active = ["read", "ask", "list_folder", "web_search", "fetch_content", "mcp__pippa__read_document", "mcp__pippa__calendar_read"];
	// Seen with Ornith 1.5 9B (2026-11-21 and 2026-11-20).
	assert.equal(repairedToolName("web_fetch_content", active), "fetch_content");
	assert.equal(repairedToolName("mcp__pippa__ask", active), "ask");
	assert.equal(repairedToolName("mcp__pippa__list_folder", active), "list_folder");
	assert.equal(repairedToolName("read_document", active), "mcp__pippa__read_document");
	assert.equal(repairedToolName("functions.calendar_read", active), "mcp__pippa__calendar_read");
	assert.equal(repairedToolName("functions.web_search", active), "web_search");
	assert.equal(repairedToolName("mcp__pippa__web_search", active), "web_search");
	// Real names, invented names and names without a single match stay.
	assert.equal(repairedToolName("fetch_content", active), undefined);
	assert.equal(repairedToolName("invented_tool", active), undefined);
	assert.equal(repairedToolName("search", active), undefined);
	assert.equal(repairedToolName("web_fetch_content", ["read"]), undefined);
	assert.equal(repairedToolName("pippa_read", ["read", "mcp__pippa__read"]), undefined, "two matches: no guess");
	const message = { role: "assistant", content: [{ type: "text", text: "Ich hole die Zahlen." },
		{ type: "toolCall", id: "c1", name: "web_fetch_content", arguments: { url: "https://example.org" } },
		{ type: "toolCall", id: "c2", name: "web_search", arguments: { query: "DAX" } }] };
	const repaired = withRepairedToolNames(message, active);
	assert.deepEqual(repaired.content.map((part) => part.name), [undefined, "fetch_content", "web_search"]);
	assert.deepEqual(repaired.content[1].arguments, { url: "https://example.org" });
	assert.equal(withRepairedToolNames({ role: "assistant", content: [message.content[2]] }, active), undefined);
	assert.equal(withRepairedToolNames({ role: "user", content: [message.content[1]] }, active), undefined);

	const handlers = {};
	assist({ registerTool: () => {}, on: (name, fn) => handlers[name] = fn, getActiveTools: () => active, getAllTools: () => tools, appendEntry() {} });
	assert.equal(handlers.message_end({ message }).message.content[1].name, "fetch_content");
	assert.equal(handlers.message_end({ message: { role: "toolResult", content: [] } }), undefined);
});

test("loop brake: a list written anew under the same name is another call; the same list twice is not", async () => {
	const { countedInput, loopBrake } = await import("./pippa-assist.ts");
	const { mkdtemp, writeFile } = await import("node:fs/promises");
	const { tmpdir } = await import("node:os");
	const { join } = await import("node:path");
	const dir = await mkdtemp(join(tmpdir(), "pippa-brake-"));
	const counts = new Map(), keys = new Map();
	const call = async (id, text, failed = false) => {
		if (text) await writeFile(join(dir, "liste.tsv"), text);
		const stop = loopBrake(counts, keys, id, "move_files", countedInput("move_files", { list: "liste.tsv" }, dir), true);
		if (!stop) counts.get(keys.get(id))[failed ? "failures" : "successes"]++;
		return stop;
	};
	assert.equal(await call("1", "a\tb", true), undefined);
	assert.equal(await call("2", "a\tbb", true), undefined);
	assert.equal(await call("3", "a\tbbb", true), undefined, "corrected twice: still her work, not a loop");
	assert.equal(await call("4", "a\tbbbb"), undefined);
	assert.match(await call("5"), /already worked in this answer/);
	assert.equal(await call("6", "c\tddddd"), undefined, "the next batch in the same file");
	assert.deepEqual(countedInput("move_files", { list: "nichts.tsv" }, dir), { list: "nichts.tsv" });
	assert.deepEqual(countedInput("bash", { list: "liste.tsv" }, dir), { list: "liste.tsv" });
});
