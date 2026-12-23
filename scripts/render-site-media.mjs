// Renders the pictures that come from the website's own first screen, in headless Chrome:
//   site/og.jpg, site/og-en.jpg   link previews, 1200x630, the messy desktop
//   docs/images/demo-undo.gif     the README animation: tidy up, then Undo (English)
//   node scripts/render-site-media.mjs
// Needs Google Chrome, python3 and ffmpeg; no packages. After a change to the previews, look at them at about 500 px
// wide and bump ?v= on the og and twitter image URLs in both pages.
import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';

const root = path.join(import.meta.dirname, '..'), work = mkdtempSync(path.join(tmpdir(), 'pippa-media-'));
const web = 8700 + Math.floor(Math.random() * 90), debug = web + 1000;
const sleep = ms => new Promise(r => setTimeout(r, ms));
const server = spawn('python3', ['-m', 'http.server', String(web), '--directory', path.join(root, 'site')], { stdio: 'ignore' });
const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  ['--headless=new', '--hide-scrollbars', '--no-first-run', `--remote-debugging-port=${debug}`, `--user-data-dir=${path.join(work, 'chrome')}`, 'about:blank'], { stdio: 'ignore' });
try {
  let tab;
  for (let i = 0; i < 60 && !tab; i++) { await sleep(200); try { tab = (await (await fetch(`http://127.0.0.1:${debug}/json`)).json()).find(t => t.type === 'page'); } catch {} }
  const ws = new WebSocket(tab.webSocketDebuggerUrl); await new Promise(r => { ws.onopen = r; });
  let id = 0; const waiting = new Map();
  ws.onmessage = e => { const m = JSON.parse(e.data); waiting.get(m.id)?.(m.result); waiting.delete(m.id); };
  const send = (method, params = {}) => new Promise(r => { waiting.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
  const run = expression => send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  const shot = async (file, format = 'png', quality) => writeFileSync(file, Buffer.from((await send('Page.captureScreenshot', { format, ...(quality ? { quality } : {}) })).data, 'base64'));
  const open = async (page, width, height, scale, still) => {
    await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: scale, mobile: false });
    await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: still ? 'reduce' : 'no-preference' }] });
    await send('Page.navigate', { url: `http://127.0.0.1:${web}/${page}` }); await sleep(1200);
  };
  const style = css => run(`document.head.append(Object.assign(document.createElement('style'),{textContent:${JSON.stringify(css)}}))`);
  await send('Page.enable');

  // Link previews: the first screen without the navigation.
  const bare = '.site-head,.sec,.site-foot,.hero .act{display:none!important}body{overflow:hidden}';
  // The page places the files again only when its size really changes, so go one pixel taller after adding the styles.
  const layout = (width, height) => send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false });
  for (const [page, out] of [['', 'og.jpg'], ['en/', 'og-en.jpg']]) {
    await open(page, 1200, 629, 1, true);
    await style(`${bare}.desk{padding:74px 24px 70px}.hero h1{font-size:122px}.lede{font-size:27px;max-width:760px}.hand{display:none}`);
    await layout(1200, 630); await sleep(300);
    for (const q of [90, 84, 78, 70]) { const file = path.join(root, 'site', out); await shot(file, 'jpeg', q); if (execFileSync('stat', ['-f', '%z', file]) < 150_000) break; }
  }

  // The README animation, 12 frames a second in real time.
  await open('en/', 1100, 719, 1, false);
  await style(`${bare}.hand{display:none}.nudge #go{animation:none}`);
  await layout(1100, 720); await sleep(300);
  const start = Date.now(), frames = [], clicks = [1500, 6500];
  while (Date.now() - start < 9500) {
    const at = Date.now() - start;
    if (at > clicks[0]) { clicks.shift(); await run('document.querySelector("#go").click()'); }
    const file = path.join(work, `f${String(frames.length).padStart(4, '0')}.png`); await shot(file); frames.push([file, at]);
    await sleep(Math.max(0, 80 - (Date.now() - start - at)));
  }
  writeFileSync(path.join(work, 'list.txt'), frames.map(([f, at], i) => `file '${f}'\nduration ${(((frames[i + 1]?.[1] ?? at + 80) - at) / 1000).toFixed(3)}`).join('\n'));
  execFileSync('ffmpeg', ['-v', 'error', '-y', '-f', 'concat', '-safe', '0', '-i', path.join(work, 'list.txt'), '-vf',
    'fps=12,scale=960:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=200:stats_mode=full[p];[b][p]paletteuse=dither=none:diff_mode=rectangle', path.join(root, 'docs/images/demo-undo.gif')]);
  ws.close();
  console.log(`Link previews and docs/images/demo-undo.gif written (${frames.length} frames).`);
} finally { chrome.kill(); server.kill(); await sleep(300); rmSync(work, { recursive: true, force: true }); }
