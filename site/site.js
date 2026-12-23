/* The homepage script, shared by both languages. All words live in the HTML. */
(() => {
  'use strict';
  const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
  const root = document.documentElement, de = root.lang === 'de';
  const motion = !matchMedia('(prefers-reduced-motion: reduce)').matches;
  const mark = (canvas, size, state) => canvas && window.PippaMark ? new PippaMark(canvas, { size, state }) : { setState() {} };

  /* The first screen: the page is a messy desktop. Files lie wherever headline, buttons and Pippa leave room. */
  const desk = $('#top'), say = $('#say'), go = $('#go'), files = $$('.f', desk), face = mark($('#islMark'), 34, 'ruht');
  let count = 0, busy = 0;
  const words = key => { say.textContent = say.dataset[key].replace('#', count); };
  const lay = () => {
    const W = desk.clientWidth, H = desk.clientHeight, small = W < 861, base = desk.getBoundingClientRect();
    const w = small ? 84 : 96, h = small ? 78 : 88, cols = Math.floor((W - 12) / (w + (small ? 4 : 12))), cw = (W - 12) / cols, ch = h + (small ? 10 : 18);
    let seed = 11; const random = () => (seed = seed * 16807 % 2147483647) / 2147483647;
    const shuffle = a => { for (let i = a.length - 1; i > 0; i--) { const j = random() * (i + 1) | 0; [a[i], a[j]] = [a[j], a[i]]; } return a; };
    /* Offsets ignore the crooked words' rotation, so leave extra room around them. */
    const taken = [...$$('.hero h1, .hero .swap, .hero .act, .mob-note', desk), $('#isl'), $('#hand'), ...$$('.site-head a')].filter(e => e.offsetWidth).map(e => {
      const r = e.getBoundingClientRect(), p = e.tagName === 'H1' ? 16 : 10;
      return [r.left - base.left - p, r.top - base.top - p, r.right - base.left + p, r.bottom - base.top + p];
    });
    /* A phone has no room beside the headline: fill the strips above and below it. */
    const free = [], jx = Math.max(0, (cw - w) / 2 - 3);
    for (const [from, to] of small ? [[taken.at(-1)[3] - 6, taken[0][1]], [Math.max(...taken.map(b => b[3])) + 4, H - 8]] : [[8, H - 8]]) {
      const rows = Math.max(1, Math.floor((to - from) / ch)), rh = (to - from) / rows, jy = Math.max(0, (rh - h) / 2 - 4);
      for (let y = 0; y < rows; y++) for (let x = 0; x < cols; x++) {
        const l = 6 + x * cw + (cw - w) / 2 + (random() * 2 - 1) * jx, t = from + y * rh + (rh - h) / 2 + (random() * 2 - 1) * jy;
        if (!taken.some(b => l < b[2] && l + w > b[0] && t < b[3] && t + h > b[1])) free.push([l, t]);
      }
    }
    shuffle(free);
    const to = $$('.d svg', desk).map(d => [d.parentNode.offsetLeft + $('#dirs').offsetLeft - $('#dirs').offsetWidth / 2 + d.parentNode.offsetWidth / 2, H - (small ? 78 : 110)]);
    count = 0;
    files.forEach((f, i) => {
      const at = free[i]; f.classList.toggle('on', !!at); if (!at) return; count++;
      const s = f.style, goal = to[+f.dataset.t];
      s.setProperty('--n', i); s.setProperty('--r', (random() * 26 - 13).toFixed(1) + 'deg');
      s.setProperty('--x', at[0].toFixed(1) + 'px'); s.setProperty('--y', at[1].toFixed(1) + 'px');
      s.setProperty('--tx', (goal[0] - w / 2).toFixed(1) + 'px'); s.setProperty('--ty', (goal[1] - h / 2).toFixed(1) + 'px');
    });
  };
  const still = f => { root.classList.remove('fx'); f(); void desk.offsetWidth; if (motion) root.classList.add('fx'); };
  still(lay);
  document.fonts?.ready.then(() => still(lay));
  let width = innerWidth; /* phones resize when the address bar hides */
  addEventListener('resize', () => { if (innerWidth === width && innerWidth < 861) return; width = innerWidth; still(lay); if (desk.classList.contains('tidy')) words('done'); });

  go.addEventListener('click', () => {
    if (busy) return;
    desk.classList.add('tried'); desk.classList.remove('nudge');
    const tidy = !desk.classList.contains('tidy');
    root.classList.toggle('back', !tidy);
    if (!tidy) { desk.classList.remove('tidy'); words('undone'); face.setState('ruht'); go.textContent = go.dataset.ask; return; }
    const done = () => { busy = 0; words('done'); face.setState('offen'); go.textContent = go.dataset.done; go.style.visibility = ''; if (document.activeElement === document.body) go.focus({ preventScroll: true }); };
    if (!motion) { desk.classList.add('tidy'); done(); return; }
    words('work'); face.setState('arbeitet'); go.style.visibility = 'hidden';
    busy = setTimeout(() => { desk.classList.add('tidy'); busy = setTimeout(done, 1250); }, 650);
  });
  if (motion) setTimeout(() => { if (!desk.classList.contains('tried')) desk.classList.add('nudge'); }, 2600);

  /* Emails straighten up when they come into view. */
  const mails = $('#mails');
  if (motion && 'IntersectionObserver' in window) {
    mails.classList.add('wait');
    new IntersectionObserver((es, o) => { if (es[0].isIntersecting) { o.disconnect(); setTimeout(() => mails.classList.remove('wait'), 350); } }, { threshold: .55 }).observe($('#slips'));
  }

  /* The question before sending. */
  const card = $('#card');
  card.addEventListener('click', e => {
    const what = e.target.closest('button')?.dataset.do; if (!what) return;
    card.dataset.st = what === 'again' ? 'ask' : what;
    $(what === 'again' ? '.ask-st button' : '.end-st button', card).focus({ preventScroll: true });
  });

  mark($('#endMark'), 96, 'offen');

  /* On a phone or iPad there is nothing to install: the download buttons share or mail the link for the Mac. */
  if (/iPhone|iPad|iPod|Android/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)) {
    root.classList.add('mob');
    const url = 'https://heypippa.app' + location.pathname, title = de ? 'Pippa für den Mac' : 'Pippa for the Mac';
    $$('a.btn.dl').forEach(a => {
      a.href = 'mailto:?subject=' + encodeURIComponent(title) + '&body=' + encodeURIComponent(url);
      a.textContent = de ? 'Link an deinen Mac schicken' : 'Send the link to your Mac';
      a.addEventListener('click', e => { if (!navigator.share) return; e.preventDefault(); navigator.share({ title, url }).catch(() => {}); });
    });
    still(lay);
  }

  /* Cookieless visit count (GoatCounter): only the page view and clicks on the download buttons, no third-party script.
     Skipped for Do Not Track, local servers and files opened from disk. */
  if (navigator.doNotTrack !== '1' && location.protocol !== 'file:' && !/^(localhost|127\.)/.test(location.hostname)) {
    const hit = (p, event) => { new Image().src = 'https://heypippa.goatcounter.com/count?p=' + encodeURIComponent(p) + '&t=' + encodeURIComponent(document.title) + (event ? '&e=true' : '') + '&rnd=' + Math.random().toString(36).slice(2); };
    hit(location.pathname);
    $$('a.btn.dl').forEach(a => a.addEventListener('click', () => {
      if (/\.dmg$/.test(a.href)) hit('download-' + (a.id === 'heroDl' ? 'hero' : 'end') + (de ? '' : '-en'), true);
    }));
  }

  /* A link to a question opens its answer. */
  const open = () => { let d; try { d = location.hash && document.getElementById(decodeURIComponent(location.hash.slice(1))); } catch { return; } if (d && d.tagName === 'DETAILS') d.open = true; };
  addEventListener('hashchange', open); open();
})();
