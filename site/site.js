/* The homepage script, shared by both languages. All words live in the HTML. */
(() => {
  'use strict';
  const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
  const root = document.documentElement, de = root.lang === 'de';
  const motion = !matchMedia('(prefers-reduced-motion: reduce)').matches;
  const clamp = v => Math.min(1, Math.max(0, v)), ease = t => t * t * (3 - 2 * t);
  let seed = 11; const random = () => (seed = seed * 16807 % 2147483647) / 2147483647, spread = n => (random() * 2 - 1) * n;

  /* Pippa's face: blue while she waits and works, green when things are tidy, red for a moment when you say no. */
  const mark = $('#islMark') && window.PippaMark ? new PippaMark($('#islMark'), { size: 34, state: 'ruht' }) : { setState() {} };
  let sulk = 0, writing = false;
  const face = state => { if (performance.now() > sulk) mark.setState(writing && isl.classList.contains('away') ? 'schreibt' : state); };
  const no = after => { mark.setState('fehler'); sulk = performance.now() + 1100; setTimeout(() => { sulk = 0; face(after); }, 1120); };

  /* The first screen: the page is a messy desktop. Files lie wherever headline, buttons and Pippa leave room. */
  const isl = $('#isl'), pin = $('#top'), desk = $('#desk'), dirs = $('#dirs'), say = $('#say'), go = $('#go');
  const files = $$('.f', desk).map(el => ({ el, goal: +el.dataset.t })), folders = $$('.d', desk);
  let count = 0;
  const lay = () => {
    const W = desk.clientWidth, H = desk.clientHeight, narrow = W < 761 && H > W, small = W < 861 || H < 640, b = isl.offsetTop + 1, base = desk.getBoundingClientRect();
    desk.classList.toggle('small-files', small); seed = 11;
    const w = small ? 84 : 96, h = small ? 74 : 88, w0 = W - 12 - 2 * b, cols = Math.floor(w0 / (w + (small ? 4 : 12))), cw = w0 / cols, ch = h + (small ? 5 : 18);
    const box = (e, dy, p) => { const r = e.getBoundingClientRect(); return [r.left - p, r.top + dy - p, r.right + p, r.bottom + dy + p]; };
    /* The crooked words reach a little beyond the headline's box. Pippa may be small right now: reserve her full width. */
    const taken = [box($('.hero h1'), -base.top, 14), ...[$('.swap'), $('.hero .act'), $('#hand')].filter(e => e.offsetWidth).map(e => box(e, -base.top, 8)),
      ...$$('.site-head a').filter(e => e.offsetWidth).map(e => box(e, scrollY, 8)), [W / 2 - Math.min(285, W / 2 - 10), 0, W / 2 + Math.min(285, W / 2 - 10), 82 + b]];
    /* A phone has no room beside the headline: fill the strips above and below it. */
    const strips = narrow ? [[116 + b, taken[0][1]], [taken[2][3], H - 6 - b]] : [[8 + b, H - 6 - b]], free = [], jx = Math.max(0, (cw - w) / 2 - 3);
    for (const [from, to] of strips) {
      const rows = Math.floor((to - from) / ch), rh = (to - from) / rows, jy = Math.max(0, (rh - h) / 2 - 4);
      for (let y = 0; y < rows; y++) for (let x = 0; x < cols; x++) {
        const l = 6 + b + x * cw + (cw - w) / 2 + spread(jx), t = from + y * rh + (rh - h) / 2 + spread(Math.min(jy, 26));
        if (!taken.some(b => l < b[2] && l + w > b[0] && t < b[3] && t + h > b[1])) free.push([l, t]);
      }
    }
    for (let i = free.length - 1; i > 0; i--) { const j = random() * (i + 1) | 0; [free[i], free[j]] = [free[j], free[i]]; }
    const to = folders.map(d => [dirs.offsetLeft - dirs.offsetWidth / 2 + d.offsetLeft + d.offsetWidth / 2, dirs.offsetTop + $('svg', d).clientHeight / 2]);
    count = 0;
    files.forEach((f, i) => {
      f.on = !!free[i]; f.el.classList.toggle('on', f.on); if (!f.on) return; count++;
      [f.x, f.y] = free[i]; f.r = spread(13); f.arc = spread(90); f.tx = to[f.goal][0] - w / 2; f.ty = to[f.goal][1] - h / 2;
    });
  };
  /* p = 0 is the mess, p = 1 is tidy. Everything between is a frame of the same movement, in both directions. */
  let shown = -1, wasTidy = false, now = '';
  const words = key => { if (now === key) return; now = key; say.textContent = say.dataset[key].replace('#', count); };
  const tidy = (p, force) => {
    if (p === shown && !force) return; shown = p;
    files.forEach((f, i) => {
      if (!f.on) return;
      const q = clamp(p * 1.5 - i / files.length * .5), t = ease(q), bow = Math.sin(t * Math.PI);
      f.el.style.transform = `translate(${(f.x + (f.tx - f.x) * t + f.arc * bow).toFixed(1)}px,${(f.y + (f.ty - f.y) * t - 50 * bow).toFixed(1)}px) rotate(${(f.r * (1 - t) + f.arc * bow * .3).toFixed(1)}deg) scale(${(1 - .7 * t * t).toFixed(3)})`;
      f.el.style.opacity = q > .96 ? 0 : 1;
    });
    folders.forEach((d, i) => { d.style.transform = `translateY(${((1 - ease(clamp(p * 4 - i * .3))) * (H() - dirs.offsetTop + 20)).toFixed(1)}px)`; });
    desk.style.setProperty('--k', (1 - ease(clamp(p * 2.2))).toFixed(3));
    desk.classList.toggle('tidy', p >= .5); desk.classList.toggle('full', p > .72);
    if (p > 0) { desk.classList.add('tried'); root.classList.remove('nudge'); }
    const done = p > .985, back = p < .01;
    go.textContent = go.dataset[p >= .5 ? 'done' : 'ask'];
    if (done) { words('done'); face('offen'); wasTidy = true; }
    else if (!back) { words('work'); face('arbeitet'); }
    else if (wasTidy) { wasTidy = false; words('undone'); no('ruht'); }
    else if (now !== 'undone') { words('ask'); face('ruht'); }
  };
  const H = () => desk.clientHeight;

  /* Everything further down arrives crooked and straightens as it moves up the screen. */
  const crooked = [];
  if (motion) {
    root.classList.add('fx');
    $$('.sec h2').forEach(h => [...h.childNodes].filter(n => n.nodeType === 3 && n.data.trim()).forEach(n => {
      n.replaceWith(...n.data.split(/( )/).map(w => w.trim() ? Object.assign(document.createElement('i'), { textContent: w }) : w));
    }));
    const add = (sel, r, x, y, from = .98, to = .62) => $$(sel).forEach((el, i) => {
      const side = i % 2 ? 1 : -1;
      el.dataset.m = ''; el.style.cssText += `;--p:0;--mr:${(side * r * (.6 + random() * .4)).toFixed(1)}deg;--mx:${(spread(x)).toFixed(0)}px;--my:${(random() * y).toFixed(0)}px`;
      crooked.push({ el, from, to, p: -1 });
    });
    add('.sec h2 i', 7, 0, 14); add('.slips li', 6, 60, 0); add('.card', 6, 0, 60);
    add('.rows svg', 70, 130, 60); add('.cols li', 3, 20, 0); add('.steps li', 5, 40, 0); add('.spec', 5, 0, 50);
    $$('.win').forEach(el => { el.style.setProperty('--p', 0); crooked.push({ el, from: .8, to: .42, p: -1, keys: $('.keys') }); });
  }
  /* offsetTop ignores transforms, so a crooked thing is measured where it will end up. */
  const measure = () => crooked.forEach(c => {
    let e = c.el.closest('svg') ? c.el.parentNode : c.el, t = 0; for (; e; e = e.offsetParent) t += e.offsetTop;
    c.top = t; c.sec = c.el.closest('.sec').offsetTop;
  });

  /* One loop for all of it. It follows the scroll position a little softly, so a mouse wheel does not jerk. */
  const touch = matchMedia('(pointer: coarse)').matches; /* a finger scrolls smoothly already */
  let y = scrollY, running = 0;
  const frame = () => {
    /* The first screen's height stays the same when a phone folds its address bar away; innerHeight does not. */
    const vh = Math.min(innerHeight, H()), end = root.scrollHeight - innerHeight, run = pin.offsetHeight - H();
    y += (scrollY - y) * (touch ? .5 : .2); if (Math.abs(scrollY - y) < .5) y = scrollY;
    tidy(clamp(y / (run * .8)));
    const away = y > run + H() * .45; isl.classList.toggle('away', away); if (away) isl.classList.add('moved'); root.classList.toggle('past', away);
    let busy = false;
    crooked.forEach(c => {
      /* Things near the end of the page must be straight by the time you cannot scroll further. */
      /* What fits on the section's first screen is straight once the section fills the screen. */
      const stop = Math.min(c.top - vh * c.to, end - 4, c.top - c.sec < vh * .9 ? c.sec - vh * .1 : Infinity), start = Math.min(c.top - vh * c.from, stop - vh * .25), p = clamp((y - start) / (stop - start));
      if (p > 0 && p < 1) busy = true;
      if (p === c.p) return; c.p = p; c.el.style.setProperty('--p', ease(p).toFixed(3));
      c.keys?.classList.toggle('down', p > .02 && p < .5);
    });
    if (away) face(busy && y !== scrollY ? 'arbeitet' : 'offen');
    running = y === scrollY ? 0 : requestAnimationFrame(frame);
  };
  const wake = () => { if (!running) running = requestAnimationFrame(frame); };

  /* Pippa's button moves the page to the tidy end and back. Touching wheel or screen takes over. */
  let ride = 0;
  const travel = to => {
    const from = scrollY, start = performance.now(), ms = 1500;
    cancelAnimationFrame(ride);
    const step = t => { const k = clamp((t - start) / ms); scrollTo({ top: from + (to - from) * ease(k), behavior: 'instant' }); if (k < 1) ride = requestAnimationFrame(step); };
    ride = requestAnimationFrame(step);
  };
  ['wheel', 'touchstart', 'keydown'].forEach(n => addEventListener(n, () => cancelAnimationFrame(ride), { passive: true }));
  go.addEventListener('click', () => {
    if (motion) travel(shown < .5 ? (pin.offsetHeight - H()) * .84 : 0);
    else tidy(shown < .5 ? 1 : 0);
  });

  const fit = () => { lay(); measure(); if (motion) { tidy(Math.max(0, shown), true); wake(); } else tidy(Math.max(0, shown), true); };
  fit();
  document.fonts?.ready.then(fit);
  let width = innerWidth, height = desk.clientHeight; /* a phone resizes when its address bar hides; the desktop does not */
  addEventListener('resize', () => { if (innerWidth === width && H() === height) return; width = innerWidth; height = H(); fit(); });
  if (motion) {
    addEventListener('scroll', wake, { passive: true });
    if ('ResizeObserver' in window) new ResizeObserver(() => { measure(); wake(); }).observe(document.body);
    setTimeout(() => { if (!desk.classList.contains('tried')) root.classList.add('nudge'); }, 2600);
  }

  /* The question before sending. */
  const card = $('#card'), hers = window.PippaMark ? new PippaMark($('#cardMark'), { size: 40, state: 'ruht' }) : { setState() {} };
  /* She writes the reply when the card comes into view: word by word, with the handwriting she has in the app. */
  const letter = [];
  let pen = 0;
  const write = () => {
    clearTimeout(pen); writing = true; card.classList.add('writing'); hers.setState('schreibt'); face('schreibt');
    letter.forEach(w => w.classList.add('off'));
    let i = 0;
    const next = () => {
      if (i < letter.length) { letter[i++].classList.remove('off'); pen = setTimeout(next, 110 + Math.random() * 130); return; }
      writing = false; card.classList.remove('writing'); hers.setState('ruht'); face('offen');
    };
    pen = setTimeout(next, 800);
  };
  if (motion && 'IntersectionObserver' in window) {
    $$('.letter p:not(:first-child)', card).forEach(p => [...p.childNodes].filter(n => n.nodeType === 3).forEach(n => {
      n.replaceWith(...n.data.split(/(\s+)/).map(w => {
        if (!w.trim()) return w;
        const word = Object.assign(document.createElement('span'), { className: 'w off', textContent: w }); letter.push(word); return word;
      }));
    }));
    card.classList.add('writing');
    const seen = new IntersectionObserver(e => { if (e.some(x => x.isIntersecting)) { seen.disconnect(); write(); } }, { threshold: .45 });
    seen.observe(card);
  }
  card.addEventListener('click', e => {
    const what = e.target.closest('button')?.dataset.do; if (!what) return;
    card.dataset.st = what === 'again' ? 'ask' : what;
    if (what === 'no') no('offen');
    if (what === 'again' && motion) { write(); card.tabIndex = -1; card.focus({ preventScroll: true }); return; }
    $(what === 'again' ? '.ask-st button' : '.end-st button', card).focus({ preventScroll: true });
  });

  /* On a phone or iPad there is nothing to install: the download buttons share or mail the link for the Mac. */
  if (/iPhone|iPad|iPod|Android/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)) {
    root.classList.add('mob');
    const url = 'https://heypippa.app' + location.pathname, title = de ? 'Pippa für den Mac' : 'Pippa for the Mac';
    $$('a.dl').forEach(a => {
      a.href = 'mailto:?subject=' + encodeURIComponent(title) + '&body=' + encodeURIComponent(url);
      a.textContent = a.closest('.isl') ? (de ? 'Link teilen' : 'Share link') : (de ? 'Link für den Mac teilen' : 'Share the download link');
      a.addEventListener('click', e => { if (!navigator.share) return; e.preventDefault(); navigator.share({ title, url }).catch(() => {}); });
    });
    fit();
  }

  /* Cookieless visit count (GoatCounter): only the page view and clicks on the download buttons, no third-party script.
     Skipped for Do Not Track, local servers and files opened from disk. */
  if (navigator.doNotTrack !== '1' && location.protocol !== 'file:' && !/^(localhost|127\.)/.test(location.hostname)) {
    const hit = (p, event) => { new Image().src = 'https://heypippa.goatcounter.com/count?p=' + encodeURIComponent(p) + '&t=' + encodeURIComponent(document.title) + (event ? '&e=true' : '') + '&rnd=' + Math.random().toString(36).slice(2); };
    hit(location.pathname);
    $$('a.dl').forEach(a => a.addEventListener('click', () => {
      if (/\.dmg$/.test(a.href)) hit('download-' + (a.id === 'heroDl' ? 'hero' : a.closest('.isl') ? 'island' : 'end') + (de ? '' : '-en'), true);
    }));
  }
})();
