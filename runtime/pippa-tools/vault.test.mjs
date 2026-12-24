// The Vault's placeholder in tools of this process (vault.ts).
//
//   node --experimental-strip-types --test runtime/pippa-tools/vault.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";

const { guardVault, misplacedVault } = await import("./vault.ts");

test("a placeholder in a file, a command or a search is refused; in browse the app decides", () => {
	assert.match(misplacedVault({ command: "echo '{{vault:IBAN}}' > a.txt" }), /only work as the text of a field/);
	assert.match(misplacedVault({ content: "IBAN: {{ Vault : IBAN }}" }), /only work/);
	for (const marker of ["{{\nvault:IBAN}}", "{\n{vault:IBAN}}", "{ {\tvault\r\n: IBAN } }", "{{va\u200bult:IBAN}}"]) {
		assert.match(misplacedVault({ edits: [{ newText: `IBAN: ${marker}` }] }) ?? "", /only work/, JSON.stringify(marker));
		assert.match(misplacedVault({ [marker]: 1 }) ?? "", /only work/);
	}
	assert.equal(misplacedVault({ command: "ls", content: "{{ vault_password }}" }), undefined);
	assert.equal(misplacedVault(undefined), undefined);
});

test("the guard blocks the placeholder and leaves browse to the app", () => {
	const handlers = {};
	guardVault({ on: (name, handler) => { handlers[name] = handler; } });
	assert.equal(handlers.tool_call({ toolName: "write", input: { content: "{{vault:IBAN}}" } }).block, true);
	assert.equal(handlers.tool_call({ toolName: "mcp__pippa__browse", input: { text: "{{vault:IBAN}}" } }), undefined);
});
