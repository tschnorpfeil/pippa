/** Entries of Pippa's Vault go into fields of web pages only (`browse`, Vault+Browse.swift). */

/** Refuses the placeholder in every tool of this process. */
export function guardVault(pi: any): void {
	pi.on("tool_call", (event: any) => {
		const reason = String(event?.toolName ?? "").startsWith("mcp__pippa__") ? undefined : misplacedVault(event?.input);
		return reason ? { block: true, reason } : undefined;
	});
}

/** Every text on its own, as JSON would write a line break as a sign and a letter; without what nobody sees. */
const holds = (value: unknown): boolean => typeof value === "string"
	? /\{\s*\{\s*vault\s*:/i.test(value.replace(/\p{Default_Ignorable_Code_Point}/gu, ""))
	: !!value && typeof value === "object" && Object.entries(value).some(([key, item]) => holds(key) || holds(item));

/** `{{vault:Name}}` in a tool of this process: it would stand there as it is. */
export function misplacedVault(input: unknown): string | undefined {
	if (!holds(input)) return undefined;
	return "Entries of the Vault only work as the text of a field in browse. Nothing was done. Leave a gap for the person to fill in, and say so.";
}
