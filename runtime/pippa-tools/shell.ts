/**
 * Pippa's `bash` runs inside a macOS sandbox the system enforces (`sandbox-exec`). The model can use local utilities (sips, qpdf, ffmpeg, mdfind, …, python where Apple's developer tools are installed)
 * and, on every Mac, `node`: the app puts the folder of the Node Pi runs on first on the PATH (PiInstaller+Launch.swift). It gets nothing a shell command does not get;
 * the sandbox bounds ordinary shell execution; explicit app-control calls are refused before execution.
 * This is not a sandbox around Pi's built-in file tools or all capabilities of a standard task. Wired up in pippa-tools.ts.
 *
 * Always, without asking:
 * - read everything the person can read;
 * - write in Pippa's working folder (Pi's `cwd`), a temporary folder of its own and /tmp, delete there too. Nowhere else:
 *   the Mac's shared temporary folder, the programs' caches and Homebrew hold what others load and run later, Pi's own
 *   compiled extensions among them.
 *
 * Only after the person's OK (`ctx.ui.confirm`):
 * - `net`: the internet, for one command (action class `external`: a later command could send what an earlier tool
 *   read). Asked before a command that plainly goes online (curl, pip, git clone, …). After one that failed for lack
 *   of it, a yes runs that same command again at once, online; no yes is kept for a later call. bash runs one call
 *   at a time (`executionMode: "sequential"`), so no sibling call can change a script while its question is open.
 * - `write`: change files in the person's folders and on external drives, for the rest of the answer. Asked after a command failed because it
 *   was not allowed to write there. The failed command is never replayed: partial effects must be checked before a
 *   later call does the remaining work. Before an approved write call runs, every existing file it names gets a
 *   copy (pippa-assist.ts `backUp`), so it can be undone.
 *
 * Without Apple's developer tools, /usr/bin/python3, git, make and the like are placeholders that open an install dialog
 * when started. Such a command is refused before it runs, and the profile forbids executing them (`env python3`,
 * scripts, `xargs git`), so the person never sees that dialog from Pippa.
 *
 * Never, not even after an OK: delete anything outside the working and temporary folders (the Trash is
 * `move_files` with `to: "trash"`), or write to `~/Library` (except iCloud Drive and cloud folders), dot folders such as `~/.ssh` or
 * `~/.pi`, and Pippa's own folder. An approved network grant still permits network requests; these rules are not
 * a universal no-send guarantee for standard tasks. Other executors have their own policies.
 *
 * Never read or write, whatever was granted: Pippa's own folder (her settings, conversations, notes, sign-in copies)
 * and Pi's sign-in folders, except Pippa's working folder (protected.ts `sandboxRules`). A command that names such a
 * place is refused before it runs; one that reaches it some other way fails in the sandbox.
 */
import { spawnSync } from "node:child_process";
import { accessSync, constants, existsSync, mkdirSync, readdirSync, realpathSync, statSync } from "node:fs";
import { stat } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { dirname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { invalidWorkTarget, isProtected, PROTECTED_REASON, protection, real as realTarget, sandboxRules, type Protection } from "./protected.ts";

export type Grant = "net" | "write";

/** The grants whose yes lasts for the rest of the answer; any other is for one command. */
const LASTING: ReadonlySet<Grant> = new Set(["write"]);
/** Before the title of a question whose yes lasts for the answer. The app takes it off and names it on the button
 *  (`PiUIRequest.Lasting`): Pi's `confirm` has room for a title and a message only. */
const LASTS_FOR_ANSWER = "pippa:answer\n";
/** The commands' own folder in the Mac's temporary one: their TMPDIR, and their caches. */
const OWN_TEMPORARY = "pippa-shell";

export const SANDBOX_EXEC = "/usr/bin/sandbox-exec";
/** Where Apple keeps the developer-tool placeholders. */
export const SHIM_DIR = "/usr/bin";
const SHIM_NAMES = ["python3", "pip3", "git", "make", "clang", "clang++", "cc", "c++", "gcc", "g++", "swift", "swiftc", "ld", "lldb",
	"strings", "otool", "nm", "m4", "xcrun", "xcodebuild", "xcode-select"];

/**
 * Whether Apple's developer tools are installed. `xcode-select -p` only prints the folder (it never opens the install
 * dialog); `xcrun` and the placeholders themselves would. Remembered for the process.
 */
let installed: boolean | undefined;
export function developerToolsInstalled(env: Record<string, string | undefined> = process.env): boolean {
	if (process.platform !== "darwin") return true;
	if (env.DEVELOPER_DIR && existsSync(env.DEVELOPER_DIR)) return true;
	if (installed === undefined) {
		const run = spawnSync("/usr/bin/xcode-select", ["-p"], { encoding: "utf8", timeout: 3000 });
		const folder = run.status === 0 ? String(run.stdout).trim() : "";
		installed = Boolean(folder) && existsSync(join(folder, "usr/bin/git"));
	}
	return installed;
}

/**
 * The placeholder names in `dir`: every entry that is the same file as git or one of Apple's launchers (hard links on
 * macOS: 78 share git's file, 16 xcodebuild's), plus the launchers. Without git there, the known names. Inode numbers
 * on the system volume lie near 2^60, past a double's precision, where neighbouring files such as afplay would compare
 * equal: they are compared as bigints.
 */
export function developerShims(dir = SHIM_DIR): string[] {
	const launchers = ["xcrun", "xcodebuild", "xcode-select"];
	const file = (name: string) => statSync(join(dir, name), { bigint: true });
	try {
		const anchors = [file("git"), ...launchers.flatMap((name) => { try { return [file(name)]; } catch { return []; } })];
		const same = readdirSync(dir).filter((name) => {
			try { const info = file(name); return anchors.some((shim) => shim.ino === info.ino && shim.dev === info.dev); } catch { return false; }
		});
		return [...new Set([...same, ...launchers])];
	} catch { return [...SHIM_NAMES]; }
}

/** `developerShims` per folder, read once per process: /usr/bin is on the sealed system volume and does not change. */
const shimCache = new Map<string, string[]>();
function cachedDeveloperShims(dir: string): string[] {
	let names = shimCache.get(dir);
	if (!names) { names = developerShims(dir); shimCache.set(dir, names); }
	return names;
}

/** The folders the profile is built from, as real paths (the sandbox compares resolved paths: /var is /private/var). */
export interface Places {
	home: string;
	/** Pi's working folder: always writable. */
	work: string;
	/** Pippa's own folder (memory, backups, settings): never writable by bash, except `work` inside it. */
	support?: string;
	temporary: string[];
	/** Places never read or written (protected.ts); `undefined`: no such rules (profile tests). */
	protect?: Protection;
}

function real(path: string): string {
	try { return realpathSync(path); } catch { return resolve(path); }
}

export function places(work: string, env: Record<string, string | undefined> = process.env, home = homedir(), protect = protection(env, home)): Places {
	const memory = env.PIPPA_MEMORY_FILE;
	// Not resolved to the end: a command may have put a link in the place of its own folder.
	const temporary = [join(real(env.TMPDIR || tmpdir()), OWN_TEMPORARY), "/private/tmp", "/private/var/tmp"];
	return { home: real(home), work: real(work), support: memory ? real(join(memory, "..")) : undefined, temporary, protect };
}

/** An SBPL string literal. */
function lit(path: string): string {
	return `"${path.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
}

/** A POSIX regex for everything directly below `folder` whose name starts with a dot (`~/.ssh`, `~/.zshrc`). */
function dotEntries(folder: string): string {
	return `#"^${folder.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}/\\."`;
}

/**
 * Mach services a headless command line tool needs. Everything else is refused (`deny mach-lookup`): a child of
 * Pippa.app otherwise inherits her Accessibility grant and can read other apps' windows over the AX services.
 */
const MACH_BASE = ["com.apple.system.logger", "com.apple.system.notification_center", "com.apple.CoreServices.coreservicesd",
	"com.apple.metadata.mds", "com.apple.metadata.mds.legacy"];
/** Name resolution and certificate checks, only with the network grant. */
const MACH_NET = ["com.apple.SystemConfiguration.configd", "com.apple.SystemConfiguration.DNSConfiguration", "com.apple.dnssd.service",
	"com.apple.TrustEvaluationAgent", "com.apple.trustd", "com.apple.securityd", "com.apple.ocspd"];

/**
 * The sandbox profile for this set of grants. In SBPL the last matching rule wins, so the order is: broad denies,
 * what a grant allows, what stays forbidden anyway, and the working folders last.
 */
export function sandboxProfile(grants: ReadonlySet<Grant>, where: Places, shims: readonly string[] = [], shimDir = SHIM_DIR): string {
	const home = where.home;
	const lines = ["(version 1)", "(allow default)"];
	if (!grants.has("net")) lines.push("(deny network*)");
	// No broad app-control grant: only Pippa's narrow native tools may change apps.
	lines.push("(deny appleevent-send)");
	// Closing Apple events is not enough: Accessibility and other app-reaching Mach services stay closed, except for an allowlist.
	lines.push("(deny mach-lookup)");
	lines.push(`(allow mach-lookup ${[...MACH_BASE, ...(grants.has("net") ? MACH_NET : [])].map((name) => `(global-name ${lit(name)})`).join(" ")})`);
	lines.push(`(deny process-exec (literal "/usr/bin/osascript") (literal "/usr/bin/open") (literal "/usr/bin/shortcuts") (literal "/usr/bin/automator") (literal "/bin/launchctl"))`);
	// A signal makes any Node open its debugger, Pi's own too: a script allowed online could then run code outside this sandbox.
	lines.push("(deny signal)", "(allow signal (target same-sandbox))");
	if (shims.length) lines.push(`(deny process-exec ${shims.map((name) => `(literal ${lit(join(shimDir, name))})`).join(" ")})`);
	lines.push("(deny file-write*)", '(allow file-write* (subpath "/dev"))');
	if (grants.has("write")) {
		lines.push(`(allow file-write* (subpath ${lit(home)}) (subpath "/Volumes") (subpath "/Users/Shared"))`);
		lines.push(`(deny file-write* (subpath ${lit(join(home, "Library"))}) (regex ${dotEntries(home)}))`);
		lines.push(`(allow file-write* (subpath ${lit(join(home, "Library", "Mobile Documents"))}) (subpath ${lit(join(home, "Library", "CloudStorage"))}))`);
	}
	lines.push(`(deny file-write-unlink (subpath ${lit(home)}) (subpath "/Volumes") (subpath "/Users/Shared"))`);
	if (where.support) lines.push(`(deny file-write* (subpath ${lit(where.support)}))`);
	const writable = [...where.temporary];
	if (!where.protect || (!invalidWorkTarget(where.work, where.protect) && !isProtected(where.work, where.protect))) writable.unshift(where.work);
	// Deleting is named: a rule for one operation wins over any rule for `file-write*`, wherever it stands.
	lines.push(`(allow file-write* file-write-unlink ${writable.map((path) => `(subpath ${lit(path)})`).join(" ")})`);
	// A Pi or Node started without TMPDIR keeps its compiled code in /tmp.
	lines.push('(deny file-write* file-write-unlink (regex #"^/private/(var/)?tmp/(jiti|node-compile-cache)"))');
	// Last: no grant and no working folder opens Pippa's own or Pi's sign-in folders, except Pippa's working folder.
	if (where.protect) lines.push(...sandboxRules(where.protect));
	return lines.join("\n") + "\n";
}

/** Whether a yes for the person's files opens this place: the `write` rules of `sandboxProfile`, for a real path. */
function yesOpens(path: string, { home, protect }: Places): boolean {
	const target = realTarget(path), inside = (folder: string) => target === folder || target.startsWith(folder + "/");
	if (protect && isProtected(target, protect)) return false;
	if (["/Volumes", "/Users/Shared", join(home, "Library/Mobile Documents"), join(home, "Library/CloudStorage")].some(inside)) return true;
	return inside(home) && !inside(join(home, "Library")) && !target.startsWith(`${home}/.`);
}

/** The places a line of a failed command names: `cp: /a b/c: Operation not permitted`, `mv: rename a to /b: …`, `open '/a'`
 * from Node and Python. A relative one counts from the last `cd`. */
function refusedPlaces(line: string, command: string, work: string): string[] {
	const cd = [...command.matchAll(/\bcd\s+(?:"([^"]+)"|'([^']+)'|((?:\\.|[^\s;&|])+))/g)].at(-1);
	const base = resolve(work, cd?.[1] ?? cd?.[2] ?? cd?.[3]?.replace(/\\(.)/g, "$1") ?? "");
	const quoted = [...line.matchAll(/'([^']+)'/g)].map((match) => match[1]);
	const said = line.replace(/: Operation not permitted.*$/i, "").replace(/^.*?: (?=\/|[^:]*$|rename )/, "");
	const named = quoted.length ? quoted : /^rename (.+) to (.+)$/.exec(said)?.slice(1) ?? [said];
	return named.map((place) => resolve(base, place));
}

/** `'…'` for bash. */
export function quote(text: string): string {
	return `'${text.replace(/'/g, `'\\''`)}'`;
}

/** What Pi runs instead of the command: the same command, in a bash inside the sandbox. */
export function sandboxedCommand(command: string, grants: ReadonlySet<Grant>, where: Places, sandbox = SANDBOX_EXEC, shims: readonly string[] = [], shimDir = SHIM_DIR): string {
	return `exec ${sandbox} -p ${quote(sandboxProfile(grants, where, shims, shimDir))} /bin/bash -c ${quote(command)}`;
}

/** The first word of every part of a pipe or chain, and of `$( … )`, as written (with its folder, if any). A name right
 * before a bracket is a call in Python or JavaScript, `open("a.txt")`: bash starts no program that way. */
function programWords(command: string): string[] {
	return command.replace(/[\w.]+\(/g, "(").split(/[;&|\n`()]|\$\(/).map((part) => {
		const words = part.trim().split(/\s+/).filter(Boolean);
		while (words.length && (/^\w+=/.test(words[0]) || ["sudo", "env", "command", "exec", "nohup", "time", "nice", "xargs"].includes(words[0]))) words.shift();
		return (words[0] ?? "").replace(/^["'\\]+|["']+$/g, "");
	}).filter(Boolean);
}

/** The programs a command runs, without their folders. */
function programs(command: string): string[] {
	return programWords(command).map((word) => word.split("/").pop() ?? "").filter(Boolean);
}

/** The folder a bare program name is found in first along `PATH`, as the shell would. */
function firstOnPath(name: string, env: Record<string, string | undefined>): string | undefined {
	for (const folder of (env.PATH ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(":")) {
		if (!folder) continue;
		const file = join(folder, name);
		try {
			accessSync(file, constants.X_OK);
			if (statSync(file).isFile()) return resolve(folder);
		} catch { /* not here */ }
	}
	return undefined;
}

/** The placeholder a command would start (the first match along `PATH` lives in `shimDir`), if any. */
export function shimStarted(command: string, shims: readonly string[], env: Record<string, string | undefined>, shimDir = SHIM_DIR): string | undefined {
	for (const word of programWords(command)) {
		const name = word.split("/").pop() ?? "";
		if (!shims.includes(name)) continue;
		if (word.includes("/") ? word === join(shimDir, name) : firstOnPath(name, env) === resolve(shimDir)) return name;
	}
	return undefined;
}

const NETWORK = new Set(["curl", "wget", "pip", "pip3", "brew", "npm", "npx", "yarn", "pnpm", "gem", "cargo", "ssh", "scp", "sftp",
	"ftp", "telnet", "nc", "ncat", "netcat", "ping", "dig", "nslookup", "host", "whois", "softwareupdate", "mas", "uv", "pipx"]);
const APPS = new Set(["osascript", "open", "shortcuts", "automator", "launchctl"]);

/**
 * Grants a command plainly needs, to ask before it runs. Only a convenience: a command that hides its intent simply
 * fails in the sandbox and is asked about afterwards (`missingGrants`), or not at all.
 */
export function neededGrants(command: string): Set<Grant> {
	const needs = new Set<Grant>();
	const words = programs(command);
	if (words.some((w) => NETWORK.has(w)) || /\bgit\s+(clone|pull|fetch|push|ls-remote)\b/.test(command)
		|| /\brsync\b[^|;&]*\s[\w.-]+@?[\w.-]+:/.test(command)) needs.add("net");
	return needs;
}

const NETWORK_FAILURE = /Could not resolve host|Couldn't connect|Failed to connect|nodename nor servname|Network is unreachable|getaddrinfo|Name or service not known|Temporary failure in name resolution|Failed to establish a new connection|URLError|unable to access '|Connection refused|No route to host|\b(?:connect|listen|bind|send) EPERM\b/i;
const APPS_FAILURE = /Not authorized to send Apple events|\(-1743\)|errAEEventNotPermitted|\(-600\)|\/bin\/(?:osascript|open|shortcuts|automator|launchctl): (?:Operation not permitted|Permission denied)/i;
export const APP_CONTROL_REASON = "Not run: app control is not available in Pippa’s shell. Use Pippa's native tools; Mail replies remain unsent drafts. Do not bypass this with another shell command, shortcut or URL.";
export function noDeveloperToolsReason(name: string): string {
	return `Not run: ${name} is not on this Mac. It comes with Apple's developer tools, which are not installed, and starting it would only open an install dialog. Use node, bash, awk, sed, sips, textutil or Pippa's own tools instead, or tell the person in one short sentence what you could not do. Do not install anything.`;
}
/** Homebrew writes where no yes opens anything: a question about the internet would be for nothing. */
const BREW = /\bbrew\s+(?:install|reinstall|upgrade|update|uninstall|remove|tap|untap|link|unlink|cleanup)\b/;
const BREW_REASON = "Not run: Pippa's shell may not change Homebrew's programs, whatever the person allows. Use what is there, or tell them in one short sentence which command to run in Terminal themselves.";
// A placeholder the profile forbids to start: `/bin/bash: /usr/bin/python3: Operation not permitted`, `env: python3: Operation not permitted`, `xargs: git: Operation not permitted`,
// and as a script's interpreter `/bin/bash: ./x.py: /usr/bin/python3: bad interpreter: Operation not permitted`.
const SHIM_FAILURE = /(?:\/usr\/bin\/|\b(?:env|xargs|find): )[\w+.-]+: (?:bad interpreter: )?Operation not permitted/;
// A refused Mach lookup or Accessibility call (`sandbox-exec`/`Sandbox` `deny(...) mach-lookup`, `bootstrap_look_up`, AX error): no file is involved.
const MACH_OR_AX_FAILURE = /^\s*(?:(?:Sandbox:\s+\S+\(\d+\)|sandbox-exec:)\s+deny\(\d+\)\s+mach-lookup\b|bootstrap_look_up(?:\([^)\n]*\))?\s+(?:failed|error|returned)\b|(?:kAXError\w+|AXUIElement\w+\s+(?:failed|error|returned))\b)/i;
/** `kill` of a program outside the command's own sandbox: no yes opens that. */
const SIGNAL_FAILURE = /(?:^|[\s/])p?kill(?:all)?: /;
const WRITE_FAILURE = /Operation not permitted/i;

/** Grants a failed command lacked, judged from its output. With `where`, a place that a yes would not open is no reason to ask. */
export function missingGrants(command: string, output: string, grants: ReadonlySet<Grant>, where?: Places): Set<Grant> {
	const missing = new Set<Grant>();
	if (!grants.has("net") && NETWORK_FAILURE.test(output)) missing.add("net");
	if (APPS_FAILURE.test(output) || SHIM_FAILURE.test(output) || programs(command).some((word) => APPS.has(word))) return missing;
	const hasWriteFailure = output.split(/\r?\n/).some(
		(line) => WRITE_FAILURE.test(line) && !APPS_FAILURE.test(line) && !SHIM_FAILURE.test(line) && !MACH_OR_AX_FAILURE.test(line) && !SIGNAL_FAILURE.test(line)
			&& (!where || refusedPlaces(line, command, where.work).every((path) => path.startsWith(`${where.work}/`) || yesOpens(path, where))),
	);
	if (!grants.has("write") && !missing.size && hasWriteFailure) missing.add("write");
	return missing;
}

/** Paths a command names (absolute, `~/…`, or existing relative paths in `cwd`), resolved. Only for the question and for copies; never for deciding. */
export function namedPaths(command: string, cwd: string, home = homedir()): string[] {
	const found = new Set<string>();
	const base = resolve(cwd);
	const token = /(["'])([^"']*)\1|((?:\\ |[^\s;&|<>()"'`$])+)/g;
	for (const match of command.matchAll(token)) {
		const raw = (match[2] ?? match[3] ?? "").replace(/\\ /g, " ");
		const cleaned = match[2] !== undefined ? raw : raw.replace(/^(?:--?[\w-]+=|\w+=)@?/, "");
		if (cleaned === "~" || cleaned.startsWith("~/") || cleaned.startsWith("/")) {
			const expanded = cleaned === "~" || cleaned.startsWith("~/") ? join(home, cleaned.slice(1)) : cleaned;
			const full = isAbsolute(expanded) ? expanded : resolve(base, expanded);
			found.add(full.replace(/\/+$/, "") || "/");
		} else if (cleaned && cleaned !== "." && cleaned !== ".." && !cleaned.startsWith("-") && !/^[A-Za-z_]\w*=/.test(cleaned) && !cleaned.includes("://")) {
			const full = resolve(base, cleaned);
			if (full !== base && existsSync(full)) found.add(full.replace(/\/+$/, "") || "/");
		}
	}
	return [...found];
}

/** Everyday names for the folders a command would change: "Schreibtisch", "Dokumente/Steuer", "USB-Stick". */
export function folderNames(paths: string[], home: string, language = process.env.PIPPA_LANGUAGE ?? ""): string[] {
	const de = language.startsWith("de");
	const names: Record<string, string> = de
		? { Desktop: "Schreibtisch", Documents: "Dokumente", Downloads: "Downloads", Pictures: "Bilder", Movies: "Filme", Music: "Musik" }
		: { Desktop: "Desktop", Documents: "Documents", Downloads: "Downloads", Pictures: "Pictures", Movies: "Movies", Music: "Music" };
	const out = new Set<string>();
	for (const path of paths) {
		if (path.startsWith("/Volumes/")) { out.add(path.split("/").slice(0, 3).join("/")); continue; }
		const rel = relative(home, path);
		if (!rel || rel.startsWith("..") || isAbsolute(rel)) continue;
		const parts = rel.split(sep);
		if (rel.startsWith("Library/Mobile Documents")) { out.add("iCloud Drive"); continue; }
		if (parts[0].startsWith(".") || parts[0] === "Library") continue;
		const first = names[parts[0]] ?? parts[0];
		out.add(parts.length > 2 ? `${first}/${parts[1]}` : first);
	}
	return [...out].slice(0, 4);
}

/** Programs that change files in one plain way (English, German). Deleting and moving are missing: the sandbox refuses both. */
const DEEDS: Record<string, [string, string]> = {
	cp: ["copy files", "Dateien kopieren"], ditto: ["copy files", "Dateien kopieren"], mkdir: ["create folders", "Ordner anlegen"],
	sips: ["convert or edit pictures", "Bilder umwandeln oder bearbeiten"], textutil: ["convert documents", "Dokumente umwandeln"],
	zip: ["pack files", "Dateien packen"], unzip: ["unpack files", "Dateien auspacken"],
};
/** Programs that only read or print. */
const READERS = new Set(["for", "done", "fi", "cd", "ls", "cat", "echo", "printf", "basename", "dirname", "date", "head", "tail", "wc", "grep", "stat", "file", "mdls", "true"]);

/**
 * What a command does to files, in plain words, or undefined when Pippa cannot tell: one unknown program, a program from
 * an unusual folder, a file written with `>` or a changed PATH is enough. Only for the question, never for deciding.
 */
export function plainDeeds(command: string, language = process.env.PIPPA_LANGUAGE ?? ""): string | undefined {
	if (/\bPATH=/.test(command) || />(?!\s*\/dev\/null|&\d)/.test(command)) return undefined;
	const found = new Set<string>();
	for (const word of programWords(command.replace(/(^|[;&|\n]\s*)(?:do|then|else|if|while)\s+/g, "$1"))) {
		const name = word.replace(/^\/(?:usr\/)?bin\//, "");
		if (Object.hasOwn(DEEDS, name)) found.add(DEEDS[name][language.startsWith("de") ? 1 : 0]);
		else if (!READERS.has(name)) return undefined;
	}
	return found.size ? [...found].join(language.startsWith("de") ? " und " : " and ") : undefined;
}

/**
 * The question for the person, in the app's language: what the command does and where, as far as Pippa knows it from the
 * command itself, and what a yes opens. The command follows whole after `Command:`; the app shows it on a click
 * (`ApprovalPresentation.command`). `copies`: the command names every file it can change, and
 * Pippa copies those first. Then nothing is said about copies: one can still fail, so it is no promise.
 */
export function grantAskText(grants: ReadonlySet<Grant>, command: string, folders: string[], language = process.env.PIPPA_LANGUAGE ?? "", copies = false): { title: string; message: string } {
	const de = language.startsWith("de");
	const net = grants.has("net");
	const said: string[] = [];
	if (net) {
		const hosts = [...new Set([...command.matchAll(/https?:\/\/(?:[^\s/"'@]*@)?([\w.-]+)/gi)].map((match) => match[1].toLowerCase()))];
		const names = [...hosts.slice(0, 3), ...folders].join(", ");
		said.push(de ? "Pippa möchte mit einem Befehl ins Internet gehen." : "Pippa wants to go online with a command.");
		if (names) said.push(de ? `Der Befehl nennt: ${names}.` : `The command names: ${names}.`);
		said.push(de ? "Dein Ja gilt nur für diesen einen Befehl." : "Your yes covers only this one command.");
	}
	if (grants.has("write")) {
		const deed = plainDeeds(command, language) ?? (de ? "Dateien ändern" : "change files");
		const where = folders.length ? folders.join(", ") : (de ? "deinen Ordnern" : "your folders");
		said.push(de ? `Pippa möchte in ${where} ${deed}.` : `Pippa wants to ${deed} in ${where}.`);
		if (!copies) said.push(de ? "Nicht von allen Dateien kann sie vorher eine Kopie anlegen." : "She can’t keep a copy of every file first.");
		said.push(de ? "Dein Ja gilt für diese ganze Antwort: Pippa kann dann in deinen Ordnern Dateien anlegen und ändern, aber nicht löschen."
				: "Your yes covers this whole answer: Pippa can then create and change files in your folders, but not delete them.");
	}
	return {
		title: net ? (de ? "Darf Pippa ins Internet?" : "May Pippa go online?") : (de ? "Darf Pippa deine Dateien ändern?" : "May Pippa change your files?"),
		message: `${said.join(" ")}\n\n${de ? "Befehl" : "Command"}:\n${command}`,
	};
}

export const SHELL_DECLINED_REASON = "Not run: the person said no. Do not try another way; tell them in one short sentence what you could not do.";
export const NO_SANDBOX_REASON = "Not run: Pippa's safe shell (sandbox-exec) is missing on this Mac. Use Pippa's other tools instead.";

/** A note appended to a failed command, so the model knows the limits instead of guessing. */
export function limitsNote(grants: ReadonlySet<Grant>, work: string, noDeveloperTools = false): string {
	const no: string[] = [];
	if (!grants.has("write")) no.push(`write only in ${work} and temporary folders (save results there, then move_files them where they belong; for one text file use write)`);
	no.push("never delete, rename or move files outside that folder (use move_files; to \"trash\" moves to the Trash)");
	no.push("no yes of the person opens ~/Library (caches too), hidden folders such as ~/.cache, /opt/homebrew or other programs' folders");
	if (!grants.has("net")) no.push("no internet");
	no.push("no app control (Pippa’s native tools cover Mail, Calendar, Reminders and Photos)");
	if (noDeveloperTools) no.push("no developer tools (python3, git, make, …): use node, bash, awk, sed");
	return `Note: bash runs in Pippa's sandbox: ${no.join("; ")}. Do not retry the same command.`;
}

export const MOVE_NOTE = "To rename or move the person's files, which bash never may, let a script write one from<TAB>to per line into a file in the working folder and call move_files with list: that file (or with from and to for one).";

/** Whether a command could not rename or move something: no yes to a question opens that, `move_files` does it. */
export function moveRefused(command: string, output: string): boolean {
	const refused = output.split(/\r?\n/).filter((line) => WRITE_FAILURE.test(line));
	// `mv: rename a to b: …`; Python and Node name both paths; in a script file only the output tells.
	return refused.some((line) => /\bmv:|\brename\b| -> /.test(line)) || (refused.length > 0 && /\b(?:mv|rename|shutil\.move)\b/.test(command));
}

/** Existing files of up to `limit` bytes among `paths`, under the person's folders: what gets a copy before a `write` run. */
export async function filesToKeep(paths: string[], where: Places, limit = 1024 ** 3): Promise<string[]> {
	const keep: string[] = [];
	const home = real(where.home), work = real(where.work);
	for (const path of paths) {
		const resolved = real(path);
		if (where.protect && isProtected(resolved, where.protect)) continue;
		const inside = (folder: string) => resolved === folder || resolved.startsWith(folder + "/");
		if (!(inside(home) || inside("/Volumes"))) continue;
		if (inside(work) || where.temporary.some(inside)) continue;
		try { const info = await stat(resolved); if (info.isFile() && info.size <= limit) keep.push(path); } catch { /* not there yet */ }
	}
	return keep.slice(0, 50);
}

export function sandboxAvailable(sandbox = SANDBOX_EXEC): boolean {
	return existsSync(sandbox);
}

/** The text of a tool result. */
function textOf(result: any): string {
	return (result?.content ?? []).filter((p: any) => p?.type === "text").map((p: any) => String(p.text ?? "")).join("\n");
}

/**
 * Pi ends a run by throwing "Command timed out after N seconds" or "Command aborted", after any partial output. The
 * text says what happened without the sandbox's limits, which did not cause it. Undefined for any other error.
 */
export function stoppedMessage(message: string, aborted: boolean): string | undefined {
	const timeout = /(?:^|\n)\s*Command timed out after (\d+(?:\.\d+)?) seconds?(\. The shell exited with code [^\n]+)?\s*$/.exec(message);
	const cancelled = /(?:^|\n)\s*Command aborted\s*$/.exec(message);
	const hit = timeout ?? cancelled;
	if (!hit && !aborted) return undefined;
	const partial = hit ? message.slice(0, hit.index).trimEnd() : "";
	const exitDetail = timeout?.[2]?.replace(/^\.\s*/, "").trim();
	const note = timeout
		? `Command ran longer than its ${timeout[1]}-second limit.${exitDetail ? ` ${exitDetail}` : ""} Narrow the command or pass a higher timeout; do not repeat the exact same command.`
		: "Command was cancelled before it finished.";
	return partial ? `${partial}\n\n${note}` : note;
}

function withNote(result: any, note: string): any {
	return { ...result, content: [...(result?.content ?? []), { type: "text", text: note }] };
}

export interface ShellDeps {
	sandbox?: string;
	available?: () => boolean;
	/** Keeps a copy of a file before a `write` run; the copy's path (pippa-assist.ts `backUp`). */
	keep?: (file: string) => Promise<string | undefined>;
	env?: Record<string, string | undefined>;
	home?: string;
	/** Whether Apple's developer tools are installed (default: asks `xcode-select -p` once). */
	developerTools?: () => boolean;
	/** Where the placeholders live (default /usr/bin). */
	shimDir?: string;
	/** Places never read or written (default: protected.ts from `env`). */
	protection?: Protection;
}

const SHELL_ENV = new Set(["PATH", "HOME", "TMPDIR", "TMP", "TEMP", "USER", "LOGNAME", "SHELL", "LANG", "LANGUAGE", "LC_ALL",
	"LC_COLLATE", "LC_CTYPE", "LC_MESSAGES", "LC_MONETARY", "LC_NUMERIC", "LC_TIME", "TERM", "TERM_PROGRAM", "TZ"]);

/**
 * Pi's own bash tool (`create` = `createBashToolDefinition`), run through the sandbox. `write` holds for one answer
 * (`resetAnswer` at each agent start), `net` for one command. The model sees the same tool, the transcript the person's command unchanged.
 */
export function shellTool(create: (cwd: string, options?: any) => any, deps: ShellDeps = {}) {
	const sandbox = deps.sandbox ?? SANDBOX_EXEC;
	const available = deps.available ?? (() => sandboxAvailable(sandbox));
	const env = deps.env ?? process.env;
	const home = deps.home ?? homedir();
	const developerTools = deps.developerTools ?? (() => developerToolsInstalled(env));
	const shimDir = deps.shimDir ?? SHIM_DIR;
	const protect = deps.protection ?? protection(env, home);
	/** The placeholders to keep out, or none when the tools are installed. */
	const lockedShims = (): string[] => developerTools() ? [] : cachedDeveloperShims(shimDir);
	/** Per answer: only `write`. `net` never lands here. */
	let grants = new Set<Grant>();

	return {
		resetAnswer() { grants = new Set(); },
		get grants(): ReadonlySet<Grant> { return grants; },
		definition(defaultCwd: string) {
			const base = create(defaultCwd);
			return {
				...base,
				executionMode: "sequential",
				async execute(id: string, params: any, signal: AbortSignal | undefined, onUpdate: unknown, ctx: any) {
					const cwd = ctx?.cwd || defaultCwd;
					const notRun = (reason: string) => ({ content: [{ type: "text", text: reason }], isError: true,
						details: { pippaExecution: "not_dispatched" } });
					if (signal?.aborted) return notRun("Stopped before running the command.");
					if (!available()) return notRun(NO_SANDBOX_REASON);
					const where = places(cwd, env, home, protect);
					const command = String(params?.command ?? "");
					if (programs(command).some((word) => APPS.has(word))) return notRun(APP_CONTROL_REASON);
					const locked = lockedShims();
					const shim = locked.length ? shimStarted(command, locked, env, shimDir) : undefined;
					if (shim) return notRun(noDeveloperToolsReason(shim));
					if (programs(command).includes("brew") && BREW.test(command)) return notRun(BREW_REASON);
					// Named outright: refused without a question (the sandbox would deny it anyway, and a write question
					// after its failure could grant nothing there).
					const named = namedPaths(command, cwd, where.home);
					if (named.some((path) => isProtected(path, protect))) return notRun(PROTECTED_REASON);
					// Retain copies through failures and interruptions as well as successful completion.
					const kept = new Map<string, string>();
					const ask = async (need: Set<Grant>): Promise<boolean> => {
						if (!ctx?.hasUI || !ctx?.ui?.confirm) return false;
						const candidates = named.length ? named : [real(cwd)];
						const outside = candidates.filter((p) => !(p === where.work || p.startsWith(where.work + "/")));
						const files = named.length ? await filesToKeep(named, where) : [];
						// Only when every file is named outright: a pattern, a variable or a script may stand for files nobody copies.
						const copies = deps.keep !== undefined && files.length > 0 && !/[$`*?[]/.test(command) && plainDeeds(command) !== undefined
							&& outside.every((p) => !existsSync(p) || files.includes(p));
						const { title, message } = grantAskText(need, command, folderNames(outside, where.home, env.PIPPA_LANGUAGE ?? ""), env.PIPPA_LANGUAGE ?? "", copies);
						return Boolean(await ctx.ui.confirm([...need].some((g) => LASTING.has(g)) ? LASTS_FOR_ANSWER + title : title, message));
					};
					/** Grants of this one call: the answer's, plus `net` when the person allowed this command. */
					const now = new Set(grants);
					let ran = false, dispatched = false, halted = false;
					const run = async () => {
						if (signal?.aborted) return notRun("Stopped before running the command.");
						// Copies once, before the first run: a second run must not keep what the first one left behind.
						if (now.has("write") && deps.keep && !ran) {
							for (const file of await filesToKeep(named, where)) {
								if (kept.has(file)) continue;
								const copy = await deps.keep(file);
								if (copy) kept.set(file, copy);
							}
						}
						ran = true;
						const tool = create(cwd, { spawnHook: (spawn: any) => {
							if (invalidWorkTarget(spawn.cwd, protect)) throw new Error(PROTECTED_REASON);
							dispatched = true;
							const where = places(cwd, env, home, protect), own = where.temporary[0];
							try { mkdirSync(own, { recursive: true, mode: 0o700 }); } catch { /* the command then says what it lacks */ }
							return {
								...spawn,
								env: { ...Object.fromEntries(Object.entries(spawn.env).filter(([key]) => SHELL_ENV.has(key))), TMPDIR: own, XDG_CACHE_HOME: own },
								command: sandboxedCommand(spawn.command, now, where, sandbox, locked, shimDir),
							};
						} });
						halted = false;
						try {
							const result = await tool.execute(id, params, signal, onUpdate, ctx);
							return { ...result, details: { ...(result.details ?? {}), pippaExecution: "attempted" } };
						} catch (error) {
							// Pi throws on abort/timeout after a command may have changed files. Return the error together
							// with our effect evidence instead of letting Pi replace it and lose the undo copies.
							const message = error instanceof Error ? error.message : String(error);
							const stop = stoppedMessage(message, signal?.aborted === true);
							halted = stop !== undefined;
							return { content: [{ type: "text", text: stop ?? message }],
								isError: true, details: { pippaExecution: dispatched ? "uncertain" : "not_dispatched" } };
						}
					};

					const before = new Set([...neededGrants(command)].filter((g) => !now.has(g)));
					if (before.size) {
						if (!(await ask(before))) return notRun(SHELL_DECLINED_REASON);
						for (const g of before) { now.add(g); if (LASTING.has(g)) grants.add(g); }
					}
					let result = await run();
					let allowedNow = false, reran = false;
					const moving = moveRefused(command, textOf(result));
					if (result?.isError) {
						const missing = missingGrants(command, textOf(result), now, where);
						if (!signal?.aborted && result.details?.pippaExecution !== "uncertain" && missing.size && (await ask(missing)) && !signal?.aborted) {
							allowedNow = true;
							if (missing.has("net")) {
								// The yes is for this command now: it runs again at once, online. No yes is kept for a later
								// call, which could send something else under the same words.
								now.add("net");
								reran = true;
								// The online row is for the second run: one stopped before it started never went online.
								dispatched = false;
								result = withNote(await run(), "The first try failed without the internet; after the person's yes this same command ran a second time, online. Any other command that goes online asks again.");
							} else {
								for (const g of missing) grants.add(g);
								// A compound command can have completed earlier steps before the permission error.
								// Granting access cannot make replay safe; return the original failure for recovery.
								result = withNote(result, "Permission is now available for this answer, but the failed command was not rerun. It may already have changed something before failing. Check its effects, then use a separate, narrowly scoped call for only the remaining work. Do not repeat completed steps.");
							}
						}
						// Not after a fresh yes for the rest of the answer: the note above already says what to do. A second
						// run that failed too gets the limits it ran under.
						// A command stopped by its time limit or by the person fails for that reason, not for the sandbox.
						if (result?.isError && !halted && (!allowedNow || reran)) result = withNote(result, limitsNote(now, where.work, locked.length > 0));
					}
					// Also when the command went on and ended well: what it should have moved is still where it was.
					if (moving && !halted) result = withNote(result, MOVE_NOTE);
					// The person allowed this command online and it ran: the app records it in the answer's run journal
					// (pippa-assist.ts `changesOf`), by the command alone, never its output. A failed or stopped run may
					// have sent something anyway: `failed` makes its row unclear.
					if (now.has("net") && dispatched) result = { ...result, details: { ...(result.details ?? {}), pippaOnline: { command, failed: result?.isError === true } } };
					if (kept.size) {
						const copies = [...kept].map(([file, copy]) => ({ file, copy }));
						result = withNote(result, copies.map(({ file, copy }) => `The previous version of ${file} is kept at ${copy}.`).join("\n"));
						result = { ...result, details: { ...(result.details ?? {}), pippaKept: copies } };
					}
					return result;
				},
			};
		},
	};
}
