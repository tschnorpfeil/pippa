/** Entries of Pippa's Vault go into fields of web pages only (`browse`, Vault+Browse.swift). */

/** Refuses the placeholder in every tool of this process. */
export function guardVault(pi: any): void {
	pi.on("tool_call", (event: any) => {
		const reason = String(event?.toolName ?? "").startsWith("mcp__pippa__") ? undefined : misplacedVault(event?.input);
		return reason ? { block: true, reason } : undefined;
	});
}

/** `{{vault:Name}}` in a tool of this process: it would stand there as it is. */
export function misplacedVault(input: unknown): string | undefined {
	if (!/\{\{\s*vault\s*:/i.test(JSON.stringify(input ?? {}))) return undefined;
	return "Entries of the Vault only work as the text of a field in browse. Nothing was done. Leave a gap for the person to fill in, and say so.";
}
