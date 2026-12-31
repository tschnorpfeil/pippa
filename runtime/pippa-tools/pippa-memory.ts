/**
 * What Pippa knows about the person across conversations: one short text file, one line per fact. Loaded by Pippa next
 * to its other extensions:
 *
 *   pi --mode rpc --extension …/pippa-memory.ts …   (file: PIPPA_MEMORY_FILE, set by the app)
 *
 * - The lines go into the system prompt as their own section (`<memory>`), read once per session and then left as they
 *   are. Pi sends an unchanged section only once, so the local model's prompt cache stays warm; a fact remembered
 *   mid-conversation reaches the model through the tool result and the next session through the section.
 * - One tool, `remember`: add a lasting fact, forget one, or both (a change). When to use it stands in its description,
 *   not in Pippa's system prompt.
 * - Hard limits live here, not in the prompt: no account, card, ID or tax numbers, no passwords or PINs; at most
 *   `MAX_LINES` lines of `MAX_LINE` characters; when they are full, nothing is saved until the person lets one go. No extra model call per answer: a local model has
 *   one slot, and every side call would make each answer slower.
 *
 * The file stays plain text (`- fact` per line), so Pippa's settings can show it and the person can delete it. Without
 * PIPPA_MEMORY_FILE (trial runs, spikes) the facts live only as long as the process, so no run touches the real file.
 *
 * What went along is said by the code, not by the model: every question leaves a `pippa-memory` entry with a short digest
 * per fact, never its text. The person can leave a fact out of one conversation (PIPPA_MEMORY_WITHOUT, digests from the
 * app); it stays saved and `remember` still finds it.
 */
import { createHash } from "node:crypto";
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { dirname } from "node:path";

type ExtensionAPI = any;

export const MAX_LINES = 30;
export const MAX_LINE = 200;

export function memoryFile(env: Record<string, string | undefined> = process.env): string | undefined {
	return env.PIPPA_MEMORY_FILE || undefined;
}

/** The facts of a memory file: one per `- ` line; other lines (a heading the person typed) are ignored. */
export function parseMemory(text: string): string[] {
	return text.split("\n").map((line) => line.trim()).filter((line) => line.startsWith("- ")).map((line) => line.slice(2).trim()).filter(Boolean);
}

export function renderMemory(facts: string[]): string {
	return facts.length ? facts.map((fact) => `- ${fact}`).join("\n") + "\n" : "";
}

/** The `<memory>` section for the system prompt, or `undefined` when Pippa knows nothing yet (no tokens spent). */
export function memorySection(facts: string[]): string | undefined {
	if (!facts.length) return undefined;
	return "What you know about the person from earlier conversations. Use it when it helps; don't recite it.\n" + renderMemory(facts).trimEnd();
}

/** Names a fact without repeating it (Swift: `PersonalMemoryStore.digest`). */
export function factDigest(fact: string): string {
	return createHash("sha256").update(fact).digest("hex").slice(0, 16);
}

/** The facts the person left out of this conversation, by digest. */
export function leftOut(env: Record<string, string | undefined> = process.env): Set<string> {
	return new Set((env.PIPPA_MEMORY_WITHOUT ?? "").split(",").map((digest) => digest.trim()).filter(Boolean));
}

/** What a refused number is, as the app's Vault names it (`VaultKind` in PippaCore), guessed from the words around it. */
export function numberKind(fact: string): string {
	if (/\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]){11,30}\b/i.test(fact) || /\biban\b/i.test(fact)) return "iban";
	if (/ausweis|reisepass|passport|identity card|\bid card|steuer|\btax\b/i.test(fact)) return "idNumber";
	if (/versicher|insurance|krankenkasse/i.test(fact)) return "insuranceNumber";
	if (/kreditkarte|karte|credit card|debit card|\bcard\b/i.test(fact)) return "card";
	if (/kunden|customer/i.test(fact)) return "customerNumber";
	if (/telefon|phone|handy|mobil|\bcell\b/i.test(fact)) return "phone";
	return "other";
}

/** Why a fact must not be stored, or `undefined`. Nine or more digits in a row (spaces, dots, dashes and slashes between
 * them count as one run) cover IBAN, account, card, ID, tax and phone numbers; dates like 09.10.2026 have eight. A refused
 * number ends in `[vault:<kind>]`: the app then offers the Vault with that kind. The number itself is not in it. */
export function refusal(fact: string): string | undefined {
	if (/\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]){11,30}\b/i.test(fact) || /\d(?:[\s./-]?\d){8,}/.test(fact) || /(?:^|[^a-z0-9])(ausweisnummer|steuer[-_\s]?id)(?:$|[^a-z0-9])/i.test(fact)) {
		return "Not saved: Pippa's notes never hold account, card, ID, tax or phone numbers. Tell the person in one short sentence, "
			+ `without the number, that it belongs in the Vault; Pippa shows a button for it. [vault:${numberKind(fact)}]`;
	}
	if (/(?:^|[^a-z0-9])(passw(or)?d|passwort|kennwort|pin|puk|tan|zugangsdaten|login|api[-_\s]?key|secret|token|seed[-_\s]?phrase|recovery[-_\s]?code)(?:$|[^a-z0-9])/i.test(fact)) {
		return "Not saved: Pippa never keeps passwords, PINs or sign-in details. Tell the person in one short sentence that you don't keep those.";
	}
	return undefined;
}

/** Lines to forget: those containing the text, otherwise those containing all of its words (3+ letters). `*`: all. */
export function matches(facts: string[], forget: string): number[] {
	const needle = forget.trim().toLowerCase();
	if (!needle) return [];
	if (needle === "*") return facts.map((_, i) => i);
	const direct = facts.flatMap((fact, i) => (fact.toLowerCase().includes(needle) ? [i] : []));
	if (direct.length) return direct;
	const words = needle.split(/[^\p{L}\p{N}]+/u).filter((word) => word.length >= 3);
	if (!words.length) return [];
	return facts.flatMap((fact, i) => (words.every((word) => fact.toLowerCase().includes(word)) ? [i] : []));
}

export interface Change { facts: string[]; added?: string; forgotten: string[]; error?: string }

/** Applies one `remember` call: forget first, then add (so one call can replace a fact). */
export function apply(facts: string[], params: { add?: string; forget?: string }): Change {
	const add = String(params?.add ?? "").replace(/\s+/g, " ").trim();
	const forget = String(params?.forget ?? "").trim();
	if (!add && !forget) return { facts, forgotten: [], error: "Nothing to do: give `add`, `forget` or both." };
	if (add) {
		const reason = refusal(add);
		if (reason) return { facts, forgotten: [], error: reason };
		if (add.length > MAX_LINE) return { facts, forgotten: [], error: `Too long: keep a fact under ${MAX_LINE} characters, one fact per call.` };
	}
	const gone = new Set(forget ? matches(facts, forget) : []);
	const forgotten = facts.filter((_, i) => gone.has(i));
	const next = facts.filter((_, i) => !gone.has(i));
	if (add && !next.some((fact) => fact.toLowerCase() === add.toLowerCase())) {
		if (next.length >= MAX_LINES && !forgotten.length) {
			return { facts, forgotten: [], error: `Not saved: all ${MAX_LINES} places in Pippa's notes are taken. Nothing changed. Tell the person, and ask what you may forget for it; they see all of them in Settings.` };
		}
		next.push(add);
	}
	return { facts: next, added: add || undefined, forgotten };
}

export async function readFacts(file: string): Promise<string[]> {
	try { return parseMemory(await readFile(file, "utf8")); } catch { return []; }
}

let writeSeq = 0;

/** Write whole, never half: temporary file next to it, then rename. Only the person can read it. */
export async function writeFacts(file: string, facts: string[]): Promise<void> {
	await mkdir(dirname(file), { recursive: true });
	const temp = `${file}.${process.pid}.${++writeSeq}.tmp`;
	await writeFile(temp, renderMemory(facts), { mode: 0o600 });
	await rename(temp, file);
}

export default function (pi: ExtensionAPI) {
	const file = memoryFile();
	let kept: string[] = [];   // without a file: this process only
	const load = async () => (file ? readFacts(file) : kept);
	const save = async (facts: string[]) => { if (file) await writeFacts(file, facts); else kept = facts; };
	// Read once per session: the section stays byte-identical for the whole session (prompt cache).
	let section: string | undefined;
	let used: string[] = [];
	let loaded = false;
	// WhatsApp chats stay with the AI on this Mac; saved facts also go to an online AI with Mac access. What was read stays
	// in the conversation, so from then on it keeps no fact. The app says what was read before this Pi started.
	let readChats = process.env.PIPPA_CHATS_READ === "1";
	pi.on("tool_execution_start", (event: any) => { if (event?.toolName === "mcp__pippa__whatsapp_search") readChats = true; });
	pi.on("tool_execution_end", (event: any) => {
		if (event?.toolName === "mcp__pippa__tasks" && (event.result?.content ?? []).some((part: any) => /"rests_on_chats"\s*:\s*true/.test(part?.text ?? ""))) readChats = true;
	});
	const without = leftOut();
	pi.on("session_start", async () => { loaded = false; });
	pi.on("before_agent_start", async (event: any) => {
		if (!loaded) {
			const facts = (await load()).filter((fact) => !without.has(factDigest(fact)));
			section = memorySection(facts);
			used = facts.map(factDigest);
			loaded = true;
		}
		const sections = event?.systemPromptOptions?.sections;
		if (sections && section) sections.memory = section;
		pi.appendEntry?.("pippa-memory", { v: 1, facts: sections ? used : [] });
	});

	pi.registerTool({
		name: "remember",
		label: "Merken",
		description: "Keep a lasting fact the person states about themselves (people, doctors, home, how to answer), not task "
			+ "details. Forget on request. Both: replace.",
		parameters: {
			type: "object",
			properties: {
				add: { type: "string", description: "One short fact." },
				forget: { type: "string", description: "Its words; '*' = all." },
			},
			additionalProperties: false,
		},
		annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
		executionMode: "sequential",
		async execute(_id: string, params: any) {
			if (readChats && String(params?.add ?? "").trim()) {
				throw new Error("Not saved: this conversation has read WhatsApp chats, and nothing from them goes into Pippa's notes. Do not try again. If the person asked for it, say they can tell you the fact in a new conversation.");
			}
			const before = await load();
			const change = apply(before, params ?? {});
			if (change.error) throw new Error(change.error);
			const changed = change.forgotten.length > 0 || change.facts.length !== before.length
				|| change.facts.some((fact, i) => fact !== before[i]);
			if (changed) await save(change.facts);
			const parts: string[] = [];
			// What the person left out here is not said here either.
			const said = change.forgotten.filter((fact) => !without.has(factDigest(fact))), unsaid = change.forgotten.length - said.length;
			if (said.length) parts.push(`Forgotten: ${said.join("; ")}.`);
			if (unsaid) parts.push(`Forgotten: ${unsaid} left out of this conversation.`);
			if (!change.forgotten.length && params?.forget) parts.push("Nothing matched to forget.");
			if (change.added) parts.push(`Remembered: ${change.added.replace(/\.$/, "")}.`);
			return { content: [{ type: "text", text: parts.join(" ") }], details: { count: change.facts.length, forgotten: change.forgotten.length } };
		},
	});
}
