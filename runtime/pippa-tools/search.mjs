#!/usr/bin/env node
// Spotlight's existing index; no own index, OCR or model. Where it has nothing, the names in the usual folders are looked at.
// A word matches a file's content, its name, or the name of a folder it lies in ("die PDF meines Kinderbuchs" finds
// ~/projects/Kinderbuch/Gesamt.pdf). The whole home folder counts, except hidden folders, ~/Library (iCloud Drive and
// cloud drives aside) and app or library packages.
import { execFile } from 'node:child_process';
import { access, readdir, stat } from 'node:fs/promises';
import { constants } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve, basename, extname } from 'node:path';
import { entryFacts, fitting, MAX_ENTRIES } from './facts.mjs';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

/** File types a person names ("die PDF", "das Foto"): only files of that type count, and the word is no search word. */
export const KINDS = {
 pdf: ['pdf'],
 image: ['jpg', 'jpeg', 'png', 'heic', 'heif', 'gif', 'tif', 'tiff', 'webp', 'bmp'],
 word: ['doc', 'docx', 'pages', 'odt', 'rtf'],
 excel: ['xls', 'xlsx', 'xlsm', 'numbers', 'csv', 'ods'],
 presentation: ['ppt', 'pptx', 'key', 'odp'],
 text: ['txt', 'md', 'rtf'],
 video: ['mov', 'mp4', 'm4v'],
 audio: ['mp3', 'm4a', 'wav', 'aiff'],
};
const KIND_WORDS = {
 pdf: 'pdf', pdfs: 'pdf',
 foto: 'image', fotos: 'image', bild: 'image', bilder: 'image', photo: 'image', photos: 'image', image: 'image', images: 'image', picture: 'image', jpg: 'image', jpeg: 'image', png: 'image', heic: 'image',
 docx: 'word', word: 'word', excel: 'excel', xlsx: 'excel', powerpoint: 'presentation', pptx: 'presentation', keynote: 'presentation',
 video: 'video', videos: 'video', film: 'video',
};
/** Words that say "a file" and nothing about which one. */
const GENERIC = new Set(['datei', 'dateien', 'dokument', 'dokumente', 'unterlagen', 'file', 'files', 'document', 'documents', 'ordner', 'folder']);
const CLOUD = ['Library/Mobile Documents/', 'Library/CloudStorage/'];
/** Packages and tool folders: their insides are no documents of the person. */
const SKIP_PARTS = /^(node_modules|__pycache__)$|\.(app|photoslibrary|musiclibrary|tvlibrary|photolibrary|bundle|framework|plugin|xcodeproj|xcworkspace|xcassets|lproj)$/i;
const MAX_FOLDERS = 10;

/** "Kinderbuchs" → "kinderbuch", "Rechnungen" → "rechnung", "Briefe" → "brief": prefix and part matches then also find other forms. */
export function stem(word) {
 const w = word.toLowerCase();
 if (/\d/.test(w)) return w;
 if (w.length >= 7 && /(en|es|er)$/.test(w)) return w.slice(0, -2);
 if (w.length >= 6 && /[es]$/.test(w)) return w.slice(0, -1);
 return w;
}

/** The search words (stemmed) and a named file type, from the model's query. */
export function parseQuery(query, kind) {
 const raw = query.match(/[\p{L}\p{N}]+/gu) ?? [];
 if (!raw.length || raw.length > 8) throw Error('A query of 1 to 8 words is required.');
 let named = kind ? (KINDS[kind.toLowerCase()] ? kind.toLowerCase() : KIND_WORDS[kind.toLowerCase()]) : undefined;
 const words = [];
 for (const word of raw) {
  const lower = word.toLowerCase();
  if (KIND_WORDS[lower]) named ??= KIND_WORDS[lower];
  else if (!GENERIC.has(lower)) words.push(stem(word));
 }
 // "PDF" alone, or only generic words: then they are the topic after all.
 if (!words.length) words.push(...raw.map(stem));
 return { words: [...new Set(words)], kind: named };
}

// Two unambiguous document categories in Pippa's supported languages. Keep every other query word literal;
// broad translations (for example "bill") could silently change the subject or a person's name.
const CATEGORY_TERMS = [['rechnung', 'invoice', 'invoic'], ['versicherung', 'insurance', 'insuranc']];
const terms = word => CATEGORY_TERMS.find(group => group.includes(word)) ?? [word];
const named = (name, word) => terms(word).some(term => name.includes(term));
const clause = word => `(${terms(word).flatMap(term => [`kMDItemTextContent == "${term}*"cd`, `kMDItemFSName == "*${term}*"cd`]).join(' || ')})`;
const yearClause = year => `kMDItemTextContent == "${year}"cd`;

function checkYear(year) {
 if (year !== undefined && !/^\d{4}$/.test(year)) throw Error('The year must be a 4-digit number.');
}

/** Spotlight query for files: every word in the content or the name; the year in the content. */
export function predicate(query, year, kind) {
 checkYear(year);
 const { words } = parseQuery(query, kind);
 return [...words.map(clause), ...(year ? [yearClause(year)] : [])].join(' && ');
}

/** Spotlight query for folders whose name holds at least one of the words. */
export function folderPredicate(words) {
 return `kMDItemContentType == "public.folder" && (${[...new Set(words.flatMap(terms))].map(w => `kMDItemFSName == "*${w}*"cd`).join(' || ')})`;
}

/** Inside home and meant for the person: no hidden parts, no Library outside the cloud drives, no package insides. */
export function personal(path, home) {
 if (!path.startsWith(home + '/')) return false;
 const rel = path.slice(home.length + 1);
 const parts = rel.split('/');
 if (parts.some(p => !p || p.startsWith('.'))) return false;
 if (parts[0] === 'Library' && !CLOUD.some(c => rel.startsWith(c))) return false;
 return !parts.some(p => SKIP_PARTS.test(p));
}

const USUAL = ['Documents', 'Desktop', 'Downloads'];
const fold = text => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();

/**
 * Files in the usual folders with every word in their name or in a folder's. For what Spotlight has not indexed (yet).
 * `all`: every name was looked at. Each folder has its own limit, so a full one does not hide the others, and one that
 * does not answer (a network drive) holds nobody up.
 */
export async function byName(words, home, { entries = 5000, depth = 4, ms = 3000, list = readdir } = {}) {
 const hits = [];
 let all = true, over = false, timer;
 const look = async top => {
  let level = [top], left = entries;
  for (let deep = 0; deep < depth && level.length; deep++) {
   const below = [];
   for (const folder of level) {
    for (const entry of await list(folder, { withFileTypes: true }).catch(e => { if (e.code !== 'ENOENT') all = false; return []; })) {
     if (over) return;
     if (left-- <= 0) { all = false; return; }
     const path = join(folder, entry.name);
     if (!personal(path, home)) continue;
     const name = fold(path.slice(home.length + 1).split('/').slice(1).join('/'));
     if (entry.isDirectory()) below.push(path);
     else if (entry.isFile() && words.every(word => named(name, fold(word)))) hits.push(path);
    }
   }
   level = below;
  }
  if (level.length) all = false;
 };
 const late = new Promise(done => { timer = setTimeout(() => { over = true; all = false; done(); }, ms); });
 await Promise.race([Promise.all(USUAL.map(name => look(join(home, name)))), late]);
 clearTimeout(timer);
 return { hits, all };
}

function mdfind(args) {
 return new Promise(done => execFile('/usr/bin/mdfind', args, { timeout: 30000, maxBuffer: 16 * 1024 * 1024 }, (error, stdout) => done({ stdout: String(stdout ?? ''), error })));
}

/** `names`: whether the usual folders may be opened when Spotlight has nothing. Not in the background, where macOS would ask nobody. */
export async function search(query, year, home = process.env.CFFIXED_USER_HOME || homedir(), { kind, sort = 'newest', run = mdfind, maxChars = 5500, keep = () => true, names = true } = {}) {
 checkYear(year);
 const parsed = parseQuery(query, kind);
 const { words } = parsed;
 const searched = [], unavailable = [];
 try { if (!(await stat(home)).isDirectory()) throw Error('not a folder'); await access(home, constants.R_OK); searched.push(home); }
 catch (e) { unavailable.push({ folder: home, reason: e.code === 'ENOENT' ? 'missing' : 'not accessible' }); }
 if (!searched.length) return { status: 'unavailable', query, total: 0, files: [], unavailable };
 // Folders macOS guards separately: say when Pippa may not look inside.
 for (const name of USUAL) {
  try { await access(join(home, name), constants.R_OK); } catch (e) { if (e.code !== 'ENOENT') unavailable.push({ folder: join(home, name), reason: 'not accessible' }); }
 }
 const split = stdout => [...new Set(stdout.split('\0').filter(Boolean))].filter(p => personal(p, home));
 const failures = [];
 const find = async (where, query) => {
  const scopes = (Array.isArray(where) ? where : [where]).flatMap(f => ['-onlyin', f]);
  const result = await run(['-0', ...scopes, query]);
  if (result.error) failures.push(result.error);
  return split(result.stdout);
 };
 const extra = year ? [yearClause(year)] : [];
 const [direct, folderHits] = await Promise.all([
  find(home, [...words.map(clause), ...extra].join(' && ')),
  find(home, folderPredicate(words)),
 ]);
 // Shallow folders first; a folder inside another hit is covered by it.
 const folders = folderHits.sort((a, b) => a.split('/').length - b.split('/').length || a.localeCompare(b))
  .filter((f, i, all) => !all.slice(0, i).some(o => f.startsWith(o + '/'))).slice(0, MAX_FOLDERS);
 const byQuery = new Map();
 for (const folder of folders) {
  const name = basename(folder).toLowerCase();
  const rest = words.filter(w => !named(name, w));
  const insideQuery = [...rest.map(clause), ...extra].join(' && ') || 'kMDItemFSName == "*"';
  const group = byQuery.get(insideQuery) ?? [];
  group.push(folder);
  byQuery.set(insideQuery, group);
 }
 const inside = await Promise.all([...byQuery.entries()].map(([insideQuery, group]) => find(group, insideQuery)));
 const kindExt = parsed.kind ? KINDS[parsed.kind] : undefined;
 const present = async paths => {
  const found = [];
  for (const path of paths) {
   // A named file type is a filter: "die PDF" means only PDFs.
   if (kindExt && !kindExt.includes(extname(path).toLowerCase().slice(1))) continue;
   // `keep`: Pippa's own and Pi's folders stay out, also behind a symlink (protected.ts).
   if (!keep(path)) continue;
   try {
    const info = await stat(path);
    if (info.isFile()) found.push({ path, info });
   } catch { unavailable.push({ folder: path, reason: 'no longer accessible' }); }
  }
  return found;
 };
 let found = await present([...new Set([...direct, ...inside.flat()])]);
 // The year is looked for in the content, which a name doesn't tell.
 const looked = names && !found.length && !year ? await byName(words, home) : undefined;
 if (looked) found = await present(looked.hits);
 found.sort(sort === 'name'
  ? (a, b) => basename(a.path).localeCompare(basename(b.path)) || a.path.localeCompare(b.path)
  : (a, b) => b.info.mtimeMs - a.info.mtimeMs || a.path.localeCompare(b.path));
 const newest = found.reduce((best, item) => !best || item.info.mtimeMs > best.info.mtimeMs ? item : best, undefined);
 const files = [];
 for (const item of found.slice(0, MAX_ENTRIES)) {
  const entry = await entryFacts(item.path, item.info);
  if (item === newest) entry.newest = true;
  files.push(entry);
 }
 const error = failures[0];
 const partly = looked && !looked.all ? ', where not every name could be looked at' : '';
 return fitting(count => ({
  status: error ? 'failed' : 'ok', query, ...(year ? { year } : {}), ...(parsed.kind ? { kind: parsed.kind } : {}),
  total: found.length, ...(newest ? { newest_file: newest.path } : {}),
  sorted: sort === 'name' ? 'by name' : 'newest first',
  files: files.slice(0, count),
  ...(found.length > count ? { left_out: found.length - count } : {}),
  ...(unavailable.length ? { unavailable: unavailable.slice(0, 5) } : {}),
  ...(error ? { error: error.killed ? 'The search stopped after 30 seconds; the matches so far are listed.' : 'The search did not finish; the matches so far are listed.' } : {}),
  note: looked && found.length ? `${error ? 'Spotlight did not finish' : 'Spotlight has none of these'}; found by name in Documents, Desktop and Downloads${partly}. Other files may match by their content.`
   : `Searched content, file names and folder names in the home folder and iCloud Drive${looked && !looked.all ? `, and the names in Documents, Desktop and Downloads${partly}` : ''}. Cloud files not downloaded, files Spotlight has not indexed and scans without recognized text can be missing.`,
  ...(!found.length && !error ? { next: 'Nothing matched these words, which does not show there is no such file. If this was your first search for it, search once more with one other word (a synonym, or the other language: Rechnung/invoice). ' + (names ? 'If not, look once at the names in ~/Documents, ~/Downloads and ~/Desktop with list_folder and read what may be it. ' : '') + 'Then stop: tell the person what you found, or that you found nothing and which words you tried.' } : {}),
 }), files.length, maxChars);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
 try {
  const { values } = parseArgs({ options: { query: { type: 'string' }, year: { type: 'string' }, kind: { type: 'string' }, sort: { type: 'string' } } });
  const result = await search(values.query ?? '', values.year, undefined, { kind: values.kind, sort: values.sort });
  console.log(JSON.stringify(result));
  if (result.status !== 'ok') process.exitCode = 1;
 } catch (e) { console.log(JSON.stringify({ status: 'failed', error: e.message, files: [] })); process.exitCode = 1; }
}
