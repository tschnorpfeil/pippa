/**
 * Pippa's web access for Pi: the pinned Pi package pi-web-access (search and read pages), loaded with Pippa's own
 * settings instead of the person's.
 *
 *   pi --mode rpc --extension …/pippa-web/index.ts
 *
 * pi-web-access reads `web-search.json` from Pi's agent folder, which Pippa shares with the person's terminal Pi. So
 * this file writes Pippa's settings (`SETTINGS`) into Pippa's own folder (`PIPPA_WEB_DIR`, default
 * `~/Library/Application Support/Pippa/pi-web`) and points pi-web-access there while it loads. pi-web-access resolves
 * its config path once at import; afterwards the environment is put back, so bash commands do not inherit it.
 *
 * The settings:
 * - Search only through DuckDuckGo (no key, no account), as the privacy policy on heypippa.app says. `allowedProviders`
 *   makes every other provider fail even when the model names it, so a ChatGPT sign-in never turns into an OpenAI search.
 * - Only `web_search` and `fetch_content` (readable mode); no `get_search_content` (a small model rarely needs more than
 *   the page slice, and it saves its declaration); short page slices for small local
 *   models; no curator, no summaries by another model, no browser cookies, no GitHub clones, no video.
 * - Page addresses are fetched from this Mac only (pi-web-access keeps hosted fetchers off by default).
 *
 * Asking first (`ctx.ui.confirm`, shown by the app): the first search of a conversation shows the person the exact
 * search text, and only after their OK does it go to DuckDuckGo; later searches in the same conversation run (asking in
 * every answer was a question per message for a person who had already said yes). A no holds for that call only; the
 * next answer asks again. A new conversation asks again. Pippa restarts Pi when the person switches conversations, so
 * the state is saved as a session entry (`CONSENT_ENTRY`, not shown to the model) and read back at `session_start`. `fetch_content` reads without asking only
 * pages whose address came from this conversation's search results or from the person's own messages;
 * any other address (one a document or web page could have planted, e.g. `https://…/?iban=…`) is asked for, and this
 * Mac's own addresses (`localhost`, private networks, `file:`) are never read. No one to ask: nothing goes out.
 *
 * Model input repair (pi-web-access #542): a small model sometimes sends `queries` as a JSON string with a missing
 * quote. pi-web-access then searches for the broken text literally. `repairQueries` turns it into a list, or blocks
 * the call with a reason the model understands.
 *
 * Short declarations (`DECLARATIONS`): pi-web-access declares every option it knows (proxies, video frames, Gemini,
 * browser cookies, curator), ~1,500 tokens, more than all of Pippa's other tools together. Most are switched off in
 * `SETTINGS` anyway. `leanDeclarations` sends the model only what Pippa uses; pi-web-access still accepts its full
 * input, so nothing about running a call changes.
 *
 * Focused page reads (`focus`): a long page cut at `maxInlineContentChars` often ends before the part the model needs.
 * `fetch_content` takes an optional `focus` (a topic); `withFocus` removes it before pi-web-access runs, then
 * `applyFocusToFetchResult` picks the paragraphs that match it from the full page text pi-web-access returns in
 * `structuredContent`, with their headings and `[…]` where text was left out, within the same character limit. Plain
 * word matching on this Mac: no other model, nothing extra goes online.
 */
import { mkdirSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { Type } from "typebox";

type ExtensionAPI = any;

export const SETTINGS = {
	searchRouting: { providers: ["duckduckgo"], fallbackOn: ["transient", "quota", "network", "invalid-response"] },
	webSearch: { allowedProviders: ["duckduckgo"] },
	openaiSearchProviders: [],
	tools: {
		webSearch: { enabled: true },
		sourceCheck: { enabled: false },
		fetchContent: { enabled: true },
		getSearchContent: { enabled: false },
	},
	toolActivation: "eager",
	workflow: "none",
	fetch: { defaultMode: "readable", allowedModes: ["readable"], timeout: 20 },
	fetchRouting: { allowRemoteHostedProviders: false },
	maxInlineContentChars: 6000,
	commands: { websearch: { enabled: false }, curator: { enabled: false }, search: { enabled: false }, "google-account": { enabled: false } },
	image: { enabled: false },
	githubClone: { enabled: false },
	githubPrIssue: { enabled: false },
	allowBrowserCookies: false,
};

const text = { type: "string" };
const texts = { type: "array", items: text };

/** What the model sees of the web tools: one description and the parameters Pippa uses. */
export const DECLARATIONS: Record<string, { description: string; parameters: Record<string, unknown> }> = {
	web_search: {
		description: "Search the web; results with links.",
		parameters: { type: "object", properties: {
			query: text,
			queries: { ...texts, description: "Up to three different searches at once." },
			recencyFilter: { type: "string", enum: ["day", "week", "month", "year"] },
		} },
	},
	fetch_content: {
		description: "Read a web page as text; urls for several at once.",
		parameters: { type: "object", properties: { url: text, urls: texts, focus: { ...text, description: "Topic: return only the parts about it." } } },
	},
};

/** The provider request with `DECLARATIONS` for the web tools; `undefined` = nothing to change (keep Pi's payload). */
export function leanDeclarations(payload: any): any {
	if (!payload || !Array.isArray(payload.tools)) return undefined;
	let changed = false;
	const tools = payload.tools.map((tool: any) => {
		// OpenAI chat completions: {type, function: {name, parameters}}; Responses API: {name, parameters}; Anthropic: {name, input_schema}.
		const fn = tool?.function ?? tool;
		const lean = DECLARATIONS[fn?.name];
		const key = fn?.parameters ? "parameters" : fn?.input_schema ? "input_schema" : undefined;
		if (!lean || !key || (fn.description === lean.description && fn[key] === lean.parameters)) return tool;
		changed = true;
		const next = { ...fn, description: lean.description, [key]: lean.parameters };
		return tool?.function ? { ...tool, function: next } : next;
	});
	return changed ? { ...payload, tools } : undefined;
}

/** Pippa's folder for `web-search.json` and the page cache. */
export function settingsDirectory(env: Record<string, string | undefined>): string {
	return env.PIPPA_WEB_DIR || join(homedir(), "Library", "Application Support", "Pippa", "pi-web");
}

/** Writes `SETTINGS` where pi-web-access will look: Pippa's folder, or `PI_CODING_AGENT_DIR` (test runs only). */
export function writeSettings(env: Record<string, string | undefined>): { home: string; configDirectory: string } {
	const home = settingsDirectory(env);
	const configDirectory = env.PI_CODING_AGENT_DIR || join(home, "pi");
	mkdirSync(configDirectory, { recursive: true, mode: 0o700 });
	writeFileSync(join(configDirectory, "web-search.json"), JSON.stringify(SETTINGS, null, "\t") + "\n", { mode: 0o600 });
	return { home, configDirectory };
}

/**
 * `queries` as a string: a JSON list, a JSON list with one missing quote before `]`, or a single query.
 * Returns the repaired input, or a reason to block with.
 */
export function repairQueries(input: Record<string, unknown>): { input: Record<string, unknown> } | { reason: string } {
	const value = input.queries;
	if (typeof value !== "string") return { input };
	const text = value.trim();
	if (!text.startsWith("[")) return { input: { ...input, queries: [text] } };
	for (const candidate of [text, text.replace(/([^"\s])\s*\]$/, '$1"]')]) {
		try {
			const parsed = JSON.parse(candidate);
			if (Array.isArray(parsed) && parsed.length > 0 && parsed.every((item) => typeof item === "string" && item.trim())) {
				return { input: { ...input, queries: parsed } };
			}
		} catch {}
	}
	return { reason: "queries must be a list of search texts, e.g. [\"Wetter Berlin morgen\"]. Nothing was searched; call web_search again." };
}

/** The http(s) addresses in a text (search results, the person's message), without trailing punctuation. */
export function addressesIn(text: string): string[] {
	return (text.match(/https?:\/\/[^\s<>"'`)\]]+/gi) ?? []).map((url) => url.replace(/[.,;:!?…]+$/, ""));
}

/** Why an address is never read: this Mac or its local network, or not a web page at all; `undefined` = a web address. */
export function localAddress(raw: string): string | undefined {
	let url: URL;
	try { url = new URL(raw); } catch { return "not a web address"; }
	if (url.protocol !== "http:" && url.protocol !== "https:") return "not a web page";
	const host = url.hostname.toLowerCase().replace(/^\[|\]$/g, "").replace(/\.+$/, "");
	if (!host) return "not a web address";
	if (host === "localhost" || host.endsWith(".localhost") || host.endsWith(".local") || host === "0.0.0.0" || host === "::" || host === "::1" || /^(?:0+:){7}0*[01]$/.test(host)) return "this Mac";
	if (host === "fritz.box" || host.endsWith(".fritz.box") || host.endsWith(".internal") || host.endsWith(".home.arpa") || host.endsWith(".lan") || (!host.includes(".") && !host.includes(":"))) return "the local network";
	const v4 = host.match(/^(\d+)\.(\d+)\.(\d+)\.(\d+)$/)?.slice(1).map(Number);
	const mapped = host.match(/^(?:::ffff:|(?:0+:){5}ffff:)(?:(\d+)\.(\d+)\.(\d+)\.(\d+)|([0-9a-f]{1,4}):([0-9a-f]{1,4}))$/);
	const ip = v4 ?? (mapped ? (mapped[1] !== undefined
		? [Number(mapped[1]), Number(mapped[2]), Number(mapped[3]), Number(mapped[4])]
		: [parseInt(mapped[5], 16) >> 8, parseInt(mapped[5], 16) & 0xff, parseInt(mapped[6], 16) >> 8, parseInt(mapped[6], 16) & 0xff]) : undefined);
	if (ip && (ip[0] === 127 || ip[0] === 10 || (ip[0] === 172 && ip[1] >= 16 && ip[1] <= 31) || (ip[0] === 192 && ip[1] === 168) || (ip[0] === 169 && ip[1] === 254) || (ip[0] === 100 && ip[1] >= 64 && ip[1] <= 127) || ip[0] === 0)) return "the local network";
	if (/^(fc|fd|fe[89ab][0-9a-f]*:)/.test(host) && host.includes(":")) return "the local network";
	return undefined;
}

/** Same page, ignoring a trailing slash and the `#…` part, so a result link and the call's address match. */
export function samePage(url: string): string {
	return url.replace(/#.*$/, "").replace(/\/$/, "").toLowerCase();
}

/** The question Pippa shows, in the app's language: first everyday words, then what exactly would go out. */
export function webAskText(kind: "search" | "page", detail: string[], language = process.env.PIPPA_LANGUAGE ?? ""): { title: string; message: string } {
	const de = language.startsWith("de");
	const shown = detail.slice(0, 3).map((d) => (d.length > 200 ? d.slice(0, 199) + "…" : d));
	if (kind === "search") {
		return de
			? { title: "Darf Pippa im Internet suchen?", message: `Pippa möchte bei DuckDuckGo suchen nach:\n\n${shown.map((q) => `„${q}“`).join("\n")}\n\nDein Ja gilt für weitere Suchen in diesem Gespräch.` }
			: { title: "May Pippa search the web?", message: `Pippa wants to search DuckDuckGo for:\n\n${shown.map((q) => `“${q}”`).join("\n")}\n\nYour yes covers further searches in this conversation.` };
	}
	const hosts = [...new Set(shown.map((u) => { try { return new URL(u).hostname; } catch { return u; } }))];
	return de
		? { title: "Darf Pippa diese Webseite öffnen?", message: `Die Adresse kommt nicht aus deiner Nachricht und nicht aus einer Suche:\n\n${hosts.join("\n")}\n\n${shown.join("\n")}` }
		: { title: "May Pippa open this web page?", message: `The address is not from your message or from a search:\n\n${hosts.join("\n")}\n\n${shown.join("\n")}` };
}

export const WEB_DECLINED_REASON = "Not done: the person said no. Do not try another way to reach the internet; answer with what you have and say in one short sentence that you did not look it up.";
export const WEB_NO_ONE_TO_ASK_REASON = "Not done: going online needs the person's OK, and there is no one to ask right now. Answer without the web.";

/** Before the title of a question: every yes here is kept in the conversation's consent (`CONSENT_ENTRY`), to searching or
 *  to these pages. The app takes it off and names it on the button (`PiUIRequest.Lasting`). */
const LASTS_FOR_CONVERSATION = "pippa:conversation\n";
/** Session entry with the conversation's web consent: `{ v: 1, search, pages }`. */
export const CONSENT_ENTRY = "pippa-web-consent";
const MAX_SAVED_PAGES = 500;

/**
 * Asking before anything goes online, per conversation: whether the person allowed searching, and the page addresses
 * that may be read without asking. `toolCall` also repairs a broken `queries` string. Wired to Pi's events below.
 */
export function webGuard(save: (data: { v: 1; search: boolean; pages: string[] }) => void = () => {}) {
	let searchAllowed = false;
	const known = new Set<string>();
	let message = "";
	let changed = false;
	// A task's first message is what the person asked for. Its later ones are Pippa's notes, which may quote what a tool said.
	let resumedTask = false;
	const learnMessage = () => { if (!resumedTask) for (const url of addressesIn(message)) { known.add(samePage(url)); changed = true; } };
	const ask = async (ctx: any, kind: "search" | "page", detail: string[]): Promise<string | undefined> => {
		if (!ctx?.hasUI || !ctx?.ui?.confirm) return WEB_NO_ONE_TO_ASK_REASON;
		const { title, message } = webAskText(kind, detail);
		return (await ctx.ui.confirm(LASTS_FOR_CONVERSATION + title, message)) ? undefined : WEB_DECLINED_REASON;
	};
	return {
		input(event: any): undefined {
			if (typeof event?.text === "string" && !event?.streamingBehavior) message = event.text;
			return undefined;
		},
		/** A new or a resumed conversation: what its last saved consent entry allowed, or nothing. */
		sessionStart(entries: any[] = []) {
			searchAllowed = false; known.clear(); message = ""; changed = false;
			resumedTask = process.env.PIPPA_TASK !== undefined && entries.some((entry) => entry?.type === "message" && entry.message?.role === "user");
			const saved = entries.filter((entry) => entry?.type === "custom" && entry.customType === CONSENT_ENTRY && entry.data?.v === 1).at(-1)?.data;
			if (!saved) return;
			searchAllowed = saved.search === true;
			if (Array.isArray(saved.pages)) for (const page of saved.pages) if (typeof page === "string") known.add(page);
		},
		agentStart() { learnMessage(); },
		agentEnd() {
			message = "";
			if (!changed) return;
			changed = false;
			save({ v: 1, search: searchAllowed, pages: [...known].slice(-MAX_SAVED_PAGES) });
		},
		async toolCall(event: any, ctx: any): Promise<{ block: true; reason: string } | undefined> {
			if (!event?.input) return undefined;
			if (event.toolName === "web_search") {
				const repaired = repairQueries(event.input);
				if ("reason" in repaired) return { block: true, reason: repaired.reason };
				if (repaired.input !== event.input) Object.assign(event.input, repaired.input);
				if (searchAllowed) return undefined;
				const queries = [event.input.query, ...(Array.isArray(event.input.queries) ? event.input.queries : [])]
					.filter((q: unknown): q is string => typeof q === "string" && q.trim() !== "");
				const no = await ask(ctx, "search", queries);
				if (no) return { block: true, reason: no };
				searchAllowed = true;
				changed = true;
				return undefined;
			}
			if (event.toolName === "fetch_content") {
				const urls = [event.input.url, ...(Array.isArray(event.input.urls) ? event.input.urls : [])]
					.filter((u: unknown): u is string => typeof u === "string" && u.trim() !== "");
				for (const url of urls) {
					const local = localAddress(url);
					if (local) return { block: true, reason: `Not read: ${url} is ${local}; Pippa only reads web pages. Answer without it.` };
				}
				const unknown = urls.filter((url) => !known.has(samePage(url)));
				if (!unknown.length) return undefined;
				const no = await ask(ctx, "page", unknown);
				if (no) return { block: true, reason: no };
				for (const url of unknown) known.add(samePage(url));
				changed = true;
			}
			return undefined;
		},
		/** Links in search results may be read in this conversation without asking again. */
		toolResult(event: any): undefined {
			if (event?.toolName !== "web_search" || event.isError) return undefined;
			const text = (event.content ?? []).filter((p: any) => p?.type === "text").map((p: any) => String(p.text ?? "")).join("\n");
			for (const url of addressesIn(text)) known.add(samePage(url));
			changed = true;
			return undefined;
		},
	};
}

export const MAX_FOCUS_CHARS = 200;
const OMITTED = "[…]";
const STOPWORDS = new Set(["der", "die", "das", "den", "dem", "des", "und", "oder", "ein", "eine", "einer", "eines", "einem", "einen", "mit", "von", "fuer", "zum", "zur", "ist", "sind", "wie", "was", "wann", "auf", "bei", "the", "and", "for", "with", "what", "how", "when", "where", "are", "about"]);

/** Lower case, NFC-normalized umlauts as ae/oe/ue/ss and no accents, so "Kündigung", NFD "Ku\u0308ndigung", and "Kuendigung" match. */
function fold(value: string): string {
	return value.normalize("NFC").toLowerCase().replace(/ä/g, "ae").replace(/ö/g, "oe").replace(/ü/g, "ue").replace(/ß/g, "ss")
		.normalize("NFKD").replace(/\p{M}/gu, "");
}

/** The words of a focus worth looking for, shortened a little so "Kündigungsfristen" also finds "Kündigungsfrist". */
function focusTerms(focus: string): string[] {
	const words = fold(focus).split(/[^\p{L}\p{N}]+/u).filter((word) => word.length >= 3 && !STOPWORDS.has(word));
	return [...new Set(words.map((word) => (word.length >= 6 ? word.slice(0, Math.max(5, word.length - 3)) : word)))].slice(0, 12);
}

type Block = { text: string; paragraph: number; path: string[] };

/** The page as paragraphs (long ones as groups of sentences), each with the Markdown headings above it. */
function pageBlocks(content: string): Block[] {
	const blocks: Block[] = [];
	const path: string[] = [];
	const levels: number[] = [];
	let paragraph = 0;
	const push = (lines: string[]) => {
		const text = lines.join("\n").trim();
		if (!text) return;
		paragraph++;
		const pieces = text.length <= 800 ? [text] : text.split(/(?<=[.!?…])\s+|\n+/).reduce((groups: string[], sentence) => {
			const last = groups.length - 1;
			if (last >= 0 && groups[last].length + sentence.length < 400) groups[last] += " " + sentence;
			else groups.push(sentence);
			return groups;
		}, []);
		for (const piece of pieces) if (piece.trim()) blocks.push({ text: piece.trim(), paragraph, path: [...path] });
	};
	let lines: string[] = [];
	for (const line of content.split("\n")) {
		const heading = line.match(/^(#{1,6})\s+\S/);
		if (heading || !line.trim()) {
			push(lines);
			lines = [];
		}
		if (heading) {
			const level = heading[1].length;
			while (levels.length && levels[levels.length - 1] >= level) { levels.pop(); path.pop(); }
			levels.push(level);
			path.push(line.trim());
		} else if (line.trim()) lines.push(line);
	}
	push(lines);
	return blocks;
}

/** The chosen blocks in page order, with their headings where they change and `[…]` for every gap. */
function renderBlocks(blocks: Block[], chosen: number[]): string {
	const out: string[] = [];
	let shown: string[] = [];
	let previous = -1;
	for (const index of chosen) {
		const block = blocks[index];
		if (index !== previous + 1) out.push(OMITTED);
		let same = 0;
		while (same < block.path.length && shown[same] === block.path[same]) same++;
		const headings = block.path.slice(same);
		out.push(...headings);
		if (!headings.length && previous === index - 1 && blocks[previous]?.paragraph === block.paragraph) out[out.length - 1] += " " + block.text;
		else out.push(block.text);
		shown = block.path;
		previous = index;
	}
	if (previous < blocks.length - 1) out.push(OMITTED);
	return out.join("\n\n");
}

/**
 * The parts of one page that match `focus`, at most `budget` characters: a source line, a note, then the matching
 * paragraphs with their headings. A page that fits comes back whole; a page without a match comes back from its start.
 */
export function extractFocusedContent(page: { url?: string; title?: string; content: string }, focus: string, budget: number): string {
	const content = String(page.content ?? "");
	const source = page.url ? `Source: ${page.url}\n` : "";
	const cap = (value: string) => (value.length <= budget ? value : value.slice(0, Math.max(0, budget - OMITTED.length - 1)).trimEnd() + "\n" + OMITTED).slice(0, Math.max(0, budget));
	if ((source + content).length <= budget) return source + content;
	const blocks = pageBlocks(content);
	const terms = focusTerms(focus);
	const phrase = fold(focus).trim();
	const scores = blocks.map((block) => {
		const body = fold(block.text);
		const headings = fold(block.path.join(" "));
		let score = 0;
		for (const term of terms) {
			if (body.includes(term)) score += 10 + Math.min(4, body.split(term).length - 2);
			if (headings.includes(term)) score += 4;
		}
		if (phrase.length >= 3 && body.includes(phrase)) score += 20;
		return score;
	});
	const ranked = scores.map((score, index) => ({ score, index })).filter((x) => x.score > 0)
		.sort((a, b) => b.score - a.score || a.index - b.index).slice(0, 200).map((x) => x.index);
	if (!ranked.length) {
		const head = `${source}Focus "${focus}" not found on this page; showing its start.\n\n`;
		return cap(head + content);
	}
	const head = `${source}Focus "${focus}": matching parts of ${content.length} chars; ${OMITTED} marks left-out text.\n\n`;
	const room = budget - head.length;
	let chosen: number[] = [];
	let body = "";
	for (const index of ranked) {
		const next = [...chosen, index].sort((a, b) => a - b);
		const rendered = renderBlocks(blocks, next);
		if (rendered.length <= room) { chosen = next; body = rendered; }
	}
	if (!chosen.length) body = renderBlocks(blocks, [ranked[0]]);
	return cap(head + body);
}

/** One block of text in a tool result: the text blocks joined, other blocks (images) dropped from the count. */
function resultText(result: any): string {
	return (Array.isArray(result?.content) ? result.content : []).filter((part: any) => part?.type === "text").map((part: any) => String(part.text ?? "")).join("\n");
}

/**
 * A `fetch_content` result narrowed to `focus`: the matching parts of each page from `structuredContent.urls` (or the
 * result's text when that is missing), at most `limit` characters in all, shared fairly between the pages; failed
 * addresses keep their error line. No focus, an error result or nothing to narrow: the result as it is.
 */
export function applyFocusToFetchResult(result: any, focus: unknown, limit = SETTINGS.maxInlineContentChars): any {
	const wanted = typeof focus === "string" ? focus.replace(/\s+/g, " ").trim().slice(0, MAX_FOCUS_CHARS).trim() : "";
	if (!wanted || !result || typeof result !== "object" || result.isError) return result;
	const listed = Array.isArray(result.structuredContent?.urls) ? result.structuredContent.urls.filter((page: any) => page && typeof page === "object") : [];
	const pages: { url?: string; title?: string; content?: string; error?: string }[] = listed.length ? listed : [{ content: resultText(result) }];
	const separator = "\n\n---\n\n";
	const errors = new Map<number, string>();
	pages.forEach((page, index) => {
		if (page.error || typeof page.content !== "string") errors.set(index, `${page.url ? `Source: ${page.url}\n` : ""}Error: ${page.error ?? "no text"}`.slice(0, 300));
	});
	const readable = pages.map((_, index) => index).filter((index) => !errors.has(index));
	if (!readable.length) return result;
	const texts = new Map(errors);
	let room = limit - separator.length * (pages.length - 1) - [...errors.values()].reduce((sum, line) => sum + line.length, 0);
	// Shortest pages first, so the room a short page leaves goes to the longer ones.
	const order = [...readable].sort((a, b) => String(pages[a].content).length - String(pages[b].content).length || a - b);
	order.forEach((index, position) => {
		const share = Math.max(0, Math.floor(room / (order.length - position)));
		const text = extractFocusedContent(pages[index] as any, wanted, share);
		texts.set(index, text);
		room -= text.length;
	});
	const textOut = pages.map((_, index) => texts.get(index) ?? "").join(separator).slice(0, limit);
	const others = (Array.isArray(result.content) ? result.content : []).filter((part: any) => part?.type !== "text");
	return { ...result, content: [...others, { type: "text", text: textOut }] };
}

/** pi-web-access's `fetch_content` with Pippa's optional `focus`; pi-web-access gets its own parameters only. */
export function withFocus(tool: any): any {
	return {
		...tool,
		// The same schema with one more optional property; its `required` list stays as pi-web-access made it.
		parameters: {
			...tool.parameters,
			properties: {
				...tool.parameters?.properties,
				focus: Type.Optional(Type.String({ description: "Topic or question: return only the parts of the page about it." })),
			},
		},
		async execute(toolCallId: string, params: any, ...rest: any[]) {
			const { focus, ...input } = params ?? {};
			return applyFocusToFetchResult(await tool.execute(toolCallId, input, ...rest), focus);
		},
	};
}

export default async function (pi: ExtensionAPI) {
	const { home, configDirectory } = writeSettings(process.env);
	const saved = process.env.XDG_CONFIG_HOME;
	process.env.XDG_CONFIG_HOME = home;
	if (!process.env.PI_WEB_ACCESS_CACHE_ROOT) process.env.PI_WEB_ACCESS_CACHE_ROOT = configDirectory;
	try {
		const { default: webAccess } = await import("pi-web-access/dist/index.js");
		// Only `fetch_content` changes (see `withFocus`); every other call goes to Pi as it is.
		await webAccess(new Proxy(pi, {
			get(target, key) {
				if (key === "registerTool") return (tool: any) => target.registerTool(tool?.name === "fetch_content" ? withFocus(tool) : tool);
				const value = Reflect.get(target, key);
				return typeof value === "function" ? value.bind(target) : value;
			},
		}));
	} finally {
		if (saved === undefined) delete process.env.XDG_CONFIG_HOME;
		else process.env.XDG_CONFIG_HOME = saved;
	}
	pi.on("before_provider_request", (event: any) => leanDeclarations(event?.payload));

	const guard = webGuard((data) => pi.appendEntry(CONSENT_ENTRY, data));
	pi.on("session_start", async (_event: any, ctx: any) => guard.sessionStart(ctx?.sessionManager?.getEntries?.() ?? []));
	pi.on("input", async (event: any) => guard.input(event));
	pi.on("agent_start", async () => guard.agentStart());
	pi.on("agent_end", async () => guard.agentEnd());
	pi.on("tool_call", async (event: any, ctx: any) => guard.toolCall(event, ctx));
	pi.on("tool_result", async (event: any) => guard.toolResult(event));
}
