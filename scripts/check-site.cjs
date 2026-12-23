// Run with node scripts/check-site.cjs. No packages or browser required.
// Content gate for the homepage: German and English stay in step, promises stay honest, nothing external is loaded.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const site = path.join(__dirname, '../site');
const pages = { de: fs.readFileSync(path.join(site, 'index.html'), 'utf8'), en: fs.readFileSync(path.join(site, 'en/index.html'), 'utf8') };
const text = html => html.replace(/<script[\s\S]*?<\/script>|<style[\s\S]*?<\/style>/g, ' ').replace(/<[^>]+>/g, ' ').replace(/&nbsp;/g, ' ').replace(/\s+/g, ' ');
const count = (html, re) => (html.match(re) || []).length;

// Same structure in both languages.
for (const re of [/<section\b/g, /<h2\b/g, /<h3\b/g, /<li\b/g, /<details\b/g, /<img\b/g, /role="img"/g, /class="btn[^"]*dl/g, /<canvas\b/g, /<script\b/g,
  /class="ask"/g, /class="r\b/g, /class="sc"/g, /class="app\b/g, /class="try"/g, /class="f"/g, /data-do="/g]) {
  assert.equal(count(pages.de, re), count(pages.en, re), `DE and EN differ in ${re}`);
}
const ids = html => [...html.matchAll(/\sid="([^"]+)"/g)].map(m => m[1]).filter(id => id !== 'language').sort();
assert.deepEqual(ids(pages.de), ids(pages.en), 'DE and EN use different ids');

for (const [lang, html] of Object.entries(pages)) {
  const t = text(html);
  // Headings in order: one h1, no level skipped.
  const levels = [...html.matchAll(/<h([1-6])\b/g)].map(m => +m[1]);
  assert.equal(levels.filter(l => l === 1).length, 1, `${lang}: exactly one h1`);
  levels.reduce((prev, l) => { assert.ok(l <= prev + 1, `${lang}: heading level skipped (h${prev} → h${l})`); return l; }, 1);
  // Every illustration has a description.
  for (const m of html.matchAll(/<figure[^>]*>/g)) assert.match(m[0], /role="img" aria-label="[^"]{20,}"/, `${lang}: figure without description`);
  for (const m of html.matchAll(/<[a-z]+\b[^>]*\brole="img"[^>]*>/g)) assert.match(m[0], /aria-label="[^"]{20,}"/, `${lang}: illustration without description`);
  // Nothing is loaded from elsewhere; only links point outward.
  assert.doesNotMatch(html, /\bsrc="(https?:)?\/\//, `${lang}: external script or image`);
  for (const m of html.matchAll(/<link\b[^>]*href="(https?:)?\/\/[^>]*>/g)) {
    assert.match(m[0], /rel="(canonical|alternate)"/, `${lang}: external resource ${m[0]}`);
  }
  // Promises the product cannot keep.
  const banned = [
    /löscht (keine|nie)|never deletes|doesn’t delete files/i, /App-Sandbox\b(?![^.]*könnte)|in the App Sandbox\b(?![^.]*couldn)/i,
    /ganz auf deinem Mac|entirely on your Mac/i, /nichts verlässt|nothing (ever )?leaves/i,
    /Programmierwerkzeuge sind abgeschaltet|coding tools are switched off/i,
    /\bbeta\b|Version 0\.|version 0\.|noch holpern|still be bumpy/i,
    /revolution|nahtlos|seamless|mühelos|effortless|supercharge|unlock|elevate|the only (app|assistant)|die einzige/i,
  ];
  for (const re of banned) assert.doesNotMatch(t, re, `${lang}: banned phrase ${re}`);
  // Locale URLs remain explicit and directly reachable through the language toggle.
  const head = html.match(/<header[\s\S]*?<\/header>/)[0];
  const other = lang === 'de' ? ['en/', 'en'] : ['../', 'de'];
  assert.ok(head.includes(`<a class="langsw" href="${other[0]}" hreflang="${other[1]}" lang="${other[1]}" data-lang="${other[1]}">`), `${lang}: header language toggle missing`);
  assert.doesNotMatch(html, /location\.(replace|assign)\(/, `${lang}: requested locale is redirected`);
  assert.match(html, /<ol class="steps">(?:<li\b[^>]*>[\s\S]*?<\/li>){3}<\/ol>/, `${lang}: getting-started steps missing`);
  // The hero: the promise, one badge, the download and the link that opens the requirements answer.
  assert.equal(count(html, /<p class="badge">/g), 1, `${lang}: hero badge missing`);
  assert.match(html, /<a class="link2" href="#passt">/, `${lang}: hero link to the requirements missing`);
  assert.match(html, /<details id="passt">/, `${lang}: requirements answer missing`);
  // The demo: four tasks, each with its button, its app and its scene. Undo or Send must be real buttons, every result
  // must have its follow-up text, and the whole demo is marked as made up.
  const order = re => [...html.matchAll(re)].map(m => +m[1]);
  assert.deepEqual(order(/<button type="button" class="try" data-s="(\d)"/g), [0, 1, 2, 3], `${lang}: four task buttons in order`);
  assert.deepEqual(order(/<div class="app [a-z]+" data-s="(\d)" role="img" aria-label="[^"]*(?:erfunden|Erfunden|Made-up)/g), [0, 1, 2, 3], `${lang}: each task needs a described, made-up app window`);
  assert.deepEqual(order(/<div class="sc" data-s="(\d)"/g), [0, 1, 2, 3], `${lang}: each task needs its scene`);
  for (const part of html.split('<div class="sc" ').slice(1).map(x => x.split('</section>')[0])) {
    assert.match(part, /class="q"[\s\S]*class="st"[\s\S]*class="a"/, `${lang}: a scene needs question, steps and answer`);
    if (/data-do="undo"/.test(part)) assert.match(part, /class="z"[\s\S]*data-do="again"/, `${lang}: Undo without its result`);
    if (/data-do="send"/.test(part)) assert.match(part, /class="y"[\s\S]*data-do="again"/, `${lang}: Send without its result`);
  }
  // The number of files in the demo is the number Pippa names.
  const files = count(html, /class="f" /g), inFolders = [...html.matchAll(/<em>(\d+)<\/em><em>0<\/em>/g)].reduce((n, m) => n + +m[1], 0);
  assert.equal(files, inFolders, `${lang}: folder counts do not add up to the files`);
  assert.match(t, new RegExp(`${files} (changes saved|Änderungen gespeichert)`), `${lang}: receipt names another number of files`);
  assert.match(html, /<p class="caption">[^<]*(erfunden|made-up)[^<]*<\/p>/, `${lang}: demo not marked as made up`);
  assert.match(html, /<p class="vh" id="say" aria-live="polite"><\/p>/, `${lang}: demo status for screen readers missing`);
  const faqs = count(html, /<details\b/g);
  assert.ok(faqs >= 5 && faqs <= 7, `${lang}: FAQ should have five to seven answers`);
  // Pictures exist and match the page's language.
  for (const m of html.matchAll(/<img src="(?:\.\.\/)?(img\/[^"]+)"/g)) {
    assert.ok(fs.existsSync(path.join(site, m[1])), `${lang}: missing ${m[1]}`);
    assert.ok(m[1].endsWith(`-${lang}.webp`), `${lang}: ${m[1]} is in the other language`);
  }
  // Every download button fetches the DMG; the hero one keeps its id for the visit count.
  for (const m of html.matchAll(/<a class="btn[^"]*\bdl\b[^"]*"[^>]*>/g)) assert.match(m[0], /href="https:\/\/github\.com\/tschnorpfeil\/pippa\/releases\/latest\/download\/Pippa\.dmg"/, `${lang}: download button without the DMG`);
  assert.match(html, /<a class="btn dl" id="heroDl" /, `${lang}: hero download missing`);
  assert.match(html, /class="mob-note"/, `${lang}: phone note missing`);
  // Template punctuation: no middle-dot strings or arrows glued to link text.
  assert.doesNotMatch(t, / · /, `${lang}: middle-dot meta string in copy`);
  assert.doesNotMatch(t, /[→↑]/, `${lang}: arrow in copy`);
  // No emoji in the copy.
  assert.doesNotMatch(t, /\p{Extended_Pictographic}/u, `${lang}: emoji in copy`);
}
// README: its pictures exist.
const readme = fs.readFileSync(path.join(__dirname, '../README.md'), 'utf8');
for (const m of readme.matchAll(/(?:src|srcset)="((?:docs|site)\/[^"]+)"/g)) assert.ok(fs.existsSync(path.join(__dirname, '..', m[1])), `README: missing ${m[1]}`);
console.log('Site checks passed: DE/EN in step, headings, descriptions, demo numbers, pictures, no external resources, no banned promises or emoji.');

// Legal pages: toggle in the header, and the placeholder sentence is gone.
for (const f of ['datenschutz.html', 'impressum.html']) {
  const html = fs.readFileSync(path.join(site, f), 'utf8');
  assert.match(html.match(/<header[\s\S]*?<\/header>/)[0], /class="langsw" href="en\/" hreflang="en" lang="en" data-lang="en"/, `${f}: header language toggle missing`);
  assert.doesNotMatch(html, /getrennt zu beschreiben|Name oder Firma/, `${f}: working note or form label left`);
}
console.log('Legal pages: language toggle present, no working notes.');

const vm = require('node:vm');
(async()=>{
  // The canvas renderer participates in Pause without advancing its saved expression.
  const canvasContext={};vm.createContext(canvasContext);vm.runInContext(fs.readFileSync(path.join(site,'pippaMark.js'),'utf8'),canvasContext);
  const mark=Object.create(canvasContext.PippaMark.prototype);let paints=0,stops=0;
  Object.assign(mark,{reduced:true,canvas:{isConnected:true},_stop(){stops++},_paint(){paints++}});
  mark.setPaused(true);mark._wake();mark._draw(1000);assert.equal(paints,0);assert.equal(stops,2);
  mark.setPaused(false);assert.equal(paints,1);
  console.log('Mark checks passed: a paused canvas does not paint and resumes on request.');
})().catch(error=>{console.error(error);process.exitCode=1});
