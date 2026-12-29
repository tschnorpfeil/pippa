/**
 * A request with a body is never sent on to another address (issue #196 review). `fetch` follows a 307 or 308 by
 * sending the same body again to wherever `Location` points, and a 301, 302 or 303 by sending the request's other
 * headers there (an `x-api-key` or `api-key` among them). For a provider request that body is the conversation, with
 * whatever the person shared or allowed the AI to read on this Mac; the recipient Pippa checked and pinned is the one
 * address, not wherever it forwards to.
 *
 * When `PIPPA_LOOPBACK_ORIGIN` is set in the environment at startup, `refuseRedirects()` also pins a loopback-only
 * allowlist (`PIPPA_LOOPBACK_ORIGIN` plus a loopback `PIPPA_MCP_URL`, if set) in its closure. Protected requests
 * (body requests with `Authorization: Bearer pippa-loopback`, `Content-Type: application/json`, or an LLM API path,
 * plus GET/HEAD requests to `/models` or with `Authorization: Bearer pippa-loopback`) are refused with HTTP 400
 * (`loopback_refused`) before `fetch` runs unless their target is a strict `http:` loopback origin in the allowlist.
 * If `PIPPA_LOOPBACK_ORIGIN` is set to an invalid value, every protected request fails closed.
 *
 * pippa-tools.ts calls `refuseRedirects()` when Pi loads it, before Pi's first provider request and before
 * pippa-mcp.ts deletes `PIPPA_MCP_URL`. From then on every protected `fetch` in the Pi process runs with
 * `redirect: "manual"`; a redirect answer comes back as an error the provider code reports (status 400, no retry),
 * and the other address receives nothing. Ordinary web GET requests without a body are unchanged, and so are answers
 * that are no redirect, streams included.
 *
 * This covers Pi's providers that use `fetch` (OpenAI, Anthropic, Google and OpenAI- or Anthropic-compatible custom
 * endpoints): their clients take the global `fetch` when they are created, per request. A later replacement of the
 * global (Pi installs its bundled undici `fetch`) is wrapped as well.
 */

const GUARDED = Symbol.for("pippa.refuseRedirects");
const STRICT_LOOPBACK_URL = /^http:\/\/(127\.0\.0\.1|localhost|\[::1\])(?::(\d+))?(?:[/?#]|$)/i;
const LOOPBACK_HOSTS = new Set(["127.0.0.1", "localhost", "[::1]"]);
const LLM_API_PATH = /(?:^|\/)(?:chat\/completions|responses|messages)\/?$/i;
const MODELS_PATH = /(?:^|\/)models\/?$/i;

/**
 * Validates that `raw` uses strict `http:` with host `127.0.0.1`, `localhost`, or `[::1]` (no trailing dot,
 * userinfo, percent-encoding, shorthand IPv4, IPv4-mapped IPv6, or other hosts) and returns its canonical origin.
 */
export function isLoopbackHttpOrigin(raw: unknown): string | null {
	if (typeof raw !== "string" || !STRICT_LOOPBACK_URL.test(raw)) return null;
	let parsed: URL;
	try { parsed = new URL(raw); } catch { return null; }
	if (parsed.protocol !== "http:" || parsed.username || parsed.password || !LOOPBACK_HOSTS.has(parsed.hostname)) return null;
	return parsed.origin;
}

export function redirectReason(status: number, location: string | null): string {
	let where = "another address";
	try { if (location) where = new URL(location).origin; } catch { /* relative or malformed: same words */ }
	return `The online AI's server answered with a redirect (HTTP ${status}) to ${where}. Pippa sends a request only to the `
		+ "address she checked, so nothing was sent there. Check the address in Settings or ask the provider.";
}

export function loopbackReason(url: string | null, hasValidOrigin: boolean): string {
	if (!hasValidOrigin) {
		return "Pippa's local-only mode is misconfigured: the configured local AI address is not a loopback HTTP origin, so nothing was sent.";
	}
	let where = "another address";
	try { if (url) where = new URL(url).origin; } catch { /* malformed: same words */ }
	return `Pippa's local-only mode only allows requests to the configured local server on this Mac, not ${where}. Nothing was sent there.`;
}

function requestUrl(input: any): string | null {
	if (typeof input === "string") return input;
	if (input instanceof URL) return input.href;
	if (typeof input === "object" && input && typeof input.url === "string") return input.url;
	return null;
}

function pathnameOf(url: string | null): string {
	if (!url) return "";
	try { return new URL(url).pathname; } catch { return ""; }
}

function readHeader(headers: any, target: string): string | null {
	if (!headers) return null;
	if (typeof headers.get === "function") return headers.get(target);
	if (Array.isArray(headers)) {
		const values: string[] = [];
		for (const entry of headers) {
			if (Array.isArray(entry) && typeof entry[0] === "string" && entry[0].toLowerCase() === target) {
				values.push(String(entry[1] ?? ""));
			}
		}
		return values.length ? values.join(", ") : null;
	}
	if (typeof headers === "object") {
		for (const [k, v] of Object.entries(headers)) {
			if (k.toLowerCase() === target && v != null) return String(v);
		}
	}
	return null;
}

function getHeader(input: any, init: any, name: string): string | null {
	const target = name.toLowerCase();
	const fromInit = readHeader(init?.headers, target);
	if (fromInit !== null) return fromInit;
	if (typeof input === "object" && input && "headers" in input) return readHeader(input.headers, target);
	return null;
}

function carriesBody(input: any, init: any): boolean {
	const method = String(init?.method ?? (typeof input === "object" && input && "method" in input ? input.method : "GET")).toUpperCase();
	if (init?.body != null) return true;
	return method !== "GET" && method !== "HEAD";
}

function hasLoopbackAuth(input: any, init: any): boolean {
	const auth = getHeader(input, init, "authorization");
	return auth !== null && /^\s*bearer\s+pippa-loopback\s*$/i.test(auth);
}

function isJsonContentType(input: any, init: any): boolean {
	const ct = getHeader(input, init, "content-type");
	return ct !== null && /^\s*application\/json(?:\s*;|$)/i.test(ct);
}

function loopbackPolicy(env?: Record<string, string | undefined>): Set<string> | null {
	if (!env || env.PIPPA_LOOPBACK_ORIGIN === undefined) return null;
	const primary = isLoopbackHttpOrigin(env.PIPPA_LOOPBACK_ORIGIN);
	if (!primary) return new Set();
	const allowed = new Set<string>([primary]);
	const mcp = isLoopbackHttpOrigin(env.PIPPA_MCP_URL);
	if (mcp) allowed.add(mcp);
	return allowed;
}

/** `fetch` that never follows a redirect for protected requests and enforces the pinned loopback allowlist when active. */
export function guardFetch<F extends (...args: any[]) => Promise<any>>(
	fetch: F,
	envOrPolicy?: Record<string, string | undefined> | Set<string> | null,
): F {
	if (typeof fetch !== "function" || (fetch as any)[GUARDED]) return fetch;
	const allowed = envOrPolicy instanceof Set || envOrPolicy === null ? envOrPolicy : loopbackPolicy(envOrPolicy);
	const wrapped = async function (input: any, init?: any) {
		const hasBody = carriesBody(input, init);
		const url = requestUrl(input);
		const pathname = pathnameOf(url);
		const loopbackAuth = hasLoopbackAuth(input, init);
		const protectedGet = !hasBody && (MODELS_PATH.test(pathname) || loopbackAuth);
		const protectedBody = hasBody && (loopbackAuth || isJsonContentType(input, init) || LLM_API_PATH.test(pathname));

		if (allowed !== null && (protectedBody || protectedGet)) {
			const origin = isLoopbackHttpOrigin(url);
			if (!origin || !allowed.has(origin)) {
				const message = loopbackReason(url, allowed.size > 0);
				return new Response(JSON.stringify({ type: "error", error: { type: "loopback_refused", message } }),
					{ status: 400, statusText: "Loopback refused", headers: { "content-type": "application/json" } });
			}
		}

		if (!hasBody && !protectedGet) return fetch(input, init);
		const response = await fetch(input, { ...(init ?? {}), redirect: "manual" });
		const status = Number(response?.status);
		if (response?.type === "opaqueredirect" || (status >= 300 && status < 400 && status !== 304)) {
			try { await response.body?.cancel(); } catch { /* already closed */ }
			const message = redirectReason(status, response.headers?.get?.("location") ?? null);
			// A client error, so the provider code reports it as it is instead of trying again.
			return new Response(JSON.stringify({ type: "error", error: { type: "redirect_refused", message } }),
				{ status: 400, statusText: "Redirect refused", headers: { "content-type": "application/json" } });
		}
		return response;
	} as unknown as F;
	(wrapped as any)[GUARDED] = true;
	return wrapped;
}

/** Wraps the global `fetch` now and whatever replaces it later, pinning loopback origins from `env` at startup. */
export function refuseRedirects(target: any = globalThis, env: Record<string, string | undefined> = process.env): void {
	const descriptor = Object.getOwnPropertyDescriptor(target, "fetch");
	if (descriptor?.get && (descriptor.get as any)[GUARDED]) return;
	const policy = loopbackPolicy(env);
	let current = guardFetch(target.fetch, policy);
	const get = () => current;
	(get as any)[GUARDED] = true;
	Object.defineProperty(target, "fetch", {
		configurable: true, enumerable: descriptor?.enumerable ?? true,
		get, set: (value: any) => { current = guardFetch(value, policy); },
	});
}
