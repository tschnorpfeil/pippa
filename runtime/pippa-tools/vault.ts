/**
 * Complete numbers from Pippa's Vault never reach an AI. This process doesn't know them: right before a request goes to
 * an AI, its texts go to the app on this Mac (`pippa/clean`, PippaMCPTools.swift), which takes the numbers out
 * (`VaultFilter`). So it covers whatever Pi puts into a request: files it read, output of commands, web pages, attachments,
 * earlier turns, notes. Two doors, because Pi has two ways out:
 *
 * - `cleanPayload` in Pi's `before_provider_request`: every turn, also over a WebSocket or compressed;
 * - `cleanBody` in the guarded `fetch` (transport.ts): the requests Pi makes without that event (summaries of a long
 *   conversation, notes on a long document).
 *
 * When the app doesn't answer, every text that could hold a number is left out. Without PIPPA_MCP_URL (trial runs) there is
 * no app and nothing to ask.
 */
import { serverConfig } from "./pippa-mcp.ts";

export const WITHHELD = "[not passed on: Pippa's Vault can't be read right now]";

type Clean = (texts: string[]) => Promise<string[]>;
export type VaultFilter = {
	cleanPayload: (payload: any) => Promise<any>;
	cleanBody: (url: string, body: string) => Promise<string>;
};

/** Only texts with a digit can hold a number. Pictures are left alone, by their place in the request and not by their looks. */
function collect(value: any, texts: string[], key = "", parent: any = undefined): any {
	if (typeof value === "string") {
		const isPicture = (key === "data" && (parent?.media_type ?? parent?.mimeType ?? parent?.mime_type) !== undefined)
			|| ((key === "url" || key === "image_url") && /^data:image\//.test(value));
		if (isPicture || !/\p{N}/u.test(value)) return value;
		const at = texts.push(value) - 1;
		return (cleaned: string[]) => cleaned[at];
	}
	if (Array.isArray(value)) return value.map((item) => collect(item, texts, "", value));
	if (value && typeof value === "object") return Object.fromEntries(Object.entries(value).map(([name, item]) => [name, collect(item, texts, name, value)]));
	return value;
}

function fill(value: any, cleaned: string[]): any {
	if (typeof value === "function") return value(cleaned);
	if (Array.isArray(value)) return value.map((item) => fill(item, cleaned));
	if (value && typeof value === "object") return Object.fromEntries(Object.entries(value).map(([name, item]) => [name, fill(item, cleaned)]));
	return value;
}

/** Reads address and key when Pi loads Pippa's tools, before pippa-mcp.ts takes the key out of the environment. */
export function vaultFilter(env: Record<string, string | undefined> = process.env, send: typeof fetch = globalThis.fetch): VaultFilter | undefined {
	const config = serverConfig(env);
	if (!config) return undefined;
	const ask = async (texts: string[]) => {
		const response = await send(config.url, { method: "POST", headers: { ...config.headers, "Content-Type": "application/json" },
			body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "pippa/clean", params: { texts } }), signal: AbortSignal.timeout(20_000) });
		const result = (await response.json())?.result;
		if (typeof result?.active !== "boolean" || !Array.isArray(result.texts) || result.texts.length !== texts.length) throw new Error("no answer");
		return result as { active: boolean; texts: string[] };
	};
	const clean: Clean = async (texts) => {
		if (!texts.length) return texts;
		try { return (await ask([])).active ? (await ask(texts)).texts : texts; }
		catch { return texts.map((text) => ((text.match(/[\p{L}\p{N}]/gu) ?? []).length < 8 ? text : WITHHELD)); }
	};
	const cleanPayload = async (payload: any) => {
		const texts: string[] = [];
		const shape = collect(payload, texts);
		return fill(shape, await clean(texts));
	};
	return {
		cleanPayload,
		cleanBody: async (url, body) => {
			if (url === config.url) return body;
			let json: any;
			try { json = JSON.parse(body); } catch { return (await clean([body]))[0]; }
			return JSON.stringify(await cleanPayload(json));
		},
	};
}

/** Pi's own way out, and the placeholder. What it returns belongs into the guarded `fetch`. */
export function guardVault(pi: any, filter = vaultFilter()): VaultFilter["cleanBody"] | undefined {
	if (filter) pi.on("before_provider_request", (event: any) => filter.cleanPayload(event?.payload));
	pi.on("tool_call", (event: any) => {
		const reason = String(event?.toolName ?? "").startsWith("mcp__pippa__") ? undefined : misplacedVault(event?.input);
		return reason ? { block: true, reason } : undefined;
	});
	return filter?.cleanBody;
}

/** `{{vault:Name}}` in a tool of this process: it would stand there as it is. */
export function misplacedVault(input: unknown): string | undefined {
	if (!/\{\{\s*vault\s*:/i.test(JSON.stringify(input ?? {}))) return undefined;
	return "Entries of the Vault only work as the text of a field in browse. Nothing was done. Leave a gap for the person to fill in, and say so.";
}
