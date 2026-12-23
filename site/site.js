/* The homepage script, shared by both languages. All words live in the HTML. */
(() => {
  'use strict';
  const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
  const root = document.documentElement;
  const mark = (canvas, size) => canvas && window.PippaMark ? new PippaMark(canvas, { size, state: 'ruht', alive: false }) : { setState() {} };
  $$('canvas[data-mark]').forEach(c => mark(c, +c.dataset.mark));
  const head = $('#head'), scrolled = () => head.toggleAttribute('data-scrolled', scrollY > 8);
  scrolled(); addEventListener('scroll', scrolled, { passive: true });

  /* The demo: Pippa Island on a made-up desktop. It plays the first task once, then waits for the visitor.
     Without motion every task shows its finished state; Undo and Send still work. */
  const stage = $('#stage'), isl = $('#isl'), inner = $('.isl-in', isl), say = $('#say'), tries = $$('.try');
  const motion = !matchMedia('(prefers-reduced-motion: reduce)').matches;
  const face = mark($('#islMark'), 22);
  let timers = [], s = 0;
  const wait = (f, ms) => timers.push(setTimeout(f, ms));
  const scene = () => $(`.sc[data-s="${s}"]`, isl);
  const fit = () => { isl.style.height = inner.offsetHeight + 'px'; };
  const state = st => { stage.dataset.st = st; fit(); };
  /* The app window's description follows Undo: it would otherwise still describe the finished task. */
  const describe = done => $$('.app', stage).forEach(a => { const full = a.dataset.full || (a.dataset.full = a.getAttribute('aria-label')); a.setAttribute('aria-label', done || +a.dataset.s !== s ? full : say.textContent); });
  const speak = sel => { const p = $$(`${sel} > p:not(.rc)`, scene()); say.textContent = p.map(x => x.textContent).join(' '); };

  /* Where each file flies: to the middle of its folder. Measured with the files at rest. */
  const aim = () => {
    const moved = stage.classList.contains('moved'), fx = root.classList.contains('fx');
    root.classList.remove('fx'); stage.classList.remove('moved');
    const to = $$('.d svg', stage).map(d => d.getBoundingClientRect());
    $$('.f', stage).forEach(f => {
      const a = $('svg', f).getBoundingClientRect(), b = to[+f.dataset.t];
      f.style.setProperty('--dx', (b.left + b.width / 2 - a.left - a.width / 2).toFixed(1) + 'px');
      f.style.setProperty('--dy', (b.top + b.height / 2 - a.top - a.height / 2).toFixed(1) + 'px');
    });
    stage.classList.toggle('moved', moved); void stage.offsetWidth; root.classList.toggle('fx', fx);
  };

  const choose = i => {
    timers.forEach(clearTimeout); timers = [];
    $$('.q', isl).forEach(q => { if (q.dataset.full) q.textContent = q.dataset.full; });
    s = i; stage.dataset.s = i; stage.classList.remove('sent', 'typing', 'hint');
    $('[data-app]', stage).textContent = scene().dataset.app;
    tries.forEach((b, k) => b.setAttribute('aria-pressed', String(k === i)));
  };
  const finish = () => { stage.classList.add('moved', 'hint'); state('done'); face.setState('offen'); speak('.a'); describe(true); };

  const play = i => {
    choose(i);
    if (!motion) return finish();
    root.classList.remove('fx'); stage.classList.remove('moved'); void stage.offsetWidth; root.classList.add('fx');
    const q = $('.q', scene()), steps = $$('.st li', scene()), text = q.dataset.full || (q.dataset.full = q.textContent);
    steps.forEach(l => l.classList.remove('on', 'ok'));
    q.textContent = ''; stage.classList.add('typing'); state('ask'); face.setState('ruht');
    const key = 24, t = 250 + text.length * key;
    for (let k = 1; k <= text.length; k++) wait(() => { q.textContent = text.slice(0, k); fit(); }, 250 + k * key);
    wait(() => { stage.classList.remove('typing'); steps[0].classList.add('on'); state('work'); face.setState('arbeitet'); }, t + 260);
    wait(() => { steps[0].classList.add('ok'); steps[1].classList.add('on'); stage.classList.add('moved'); }, t + 1150);
    wait(() => { steps[1].classList.add('ok'); finish(); }, t + 2600);
  };

  if (stage) {
    isl.addEventListener('click', e => {
      const b = e.target.closest('button'); if (!b) return;
      const what = b.dataset.do;
      stage.classList.remove('hint');
      if (what === 'undo') { if (s !== 3) stage.classList.remove('moved'); face.setState('ruht'); state('undone'); speak('.z'); describe(false); $('.z button', scene()).focus({ preventScroll: true }); }
      if (what === 'send') { stage.classList.add('sent'); state('sent'); speak('.y'); describe(false); $('.y button', scene()).focus({ preventScroll: true }); }
      if (what === 'again') play(s);
      if (what === 'next') play(3);
    });
    tries.forEach((b, i) => b.addEventListener('click', () => { started = true; play(i); b.scrollIntoView({ block: 'nearest', inline: 'center', behavior: motion ? 'smooth' : 'auto' }); }));
    let started = false;
    aim(); fit(); face.setState('offen');
    addEventListener('resize', () => { aim(); fit(); });
    if (motion && 'IntersectionObserver' in window) {
      root.classList.add('fx');
      new IntersectionObserver((es, o) => { if (!es[0].isIntersecting) return; o.disconnect(); if (!started) { started = true; play(0); } }, { threshold: .3 }).observe(stage);
    }
  }

  /* On a phone or iPad there is nothing to install: the download buttons share or mail the link for the Mac. */
  const de = root.lang === 'de';
  if (/iPhone|iPad|iPod|Android/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)) {
    root.classList.add('mob');
    const url = 'https://heypippa.app' + location.pathname, title = de ? 'Pippa für den Mac' : 'Pippa for the Mac';
    $$('a.btn.dl').forEach(a => {
      a.href = 'mailto:?subject=' + encodeURIComponent(title) + '&body=' + encodeURIComponent(url);
      a.firstChild.textContent = a.closest('header') ? (de ? 'Link sichern' : 'Save link') : (de ? 'Link an deinen Mac schicken' : 'Send the link to your Mac');
      a.addEventListener('click', e => { if (!navigator.share) return; e.preventDefault(); navigator.share({ title, url }).catch(() => {}); });
    });
  }

  /* Cookieless visit count (GoatCounter): only the page view and clicks on the download buttons, no third-party script.
     Skipped for Do Not Track, local servers and files opened from disk. */
  if (navigator.doNotTrack !== '1' && location.protocol !== 'file:' && !/^(localhost|127\.)/.test(location.hostname)) {
    const count = (p, event) => { new Image().src = 'https://heypippa.goatcounter.com/count?p=' + encodeURIComponent(p) + '&t=' + encodeURIComponent(document.title) + (event ? '&e=true' : '') + '&rnd=' + Math.random().toString(36).slice(2); };
    count(location.pathname);
    $$('a.btn.dl').forEach(a => a.addEventListener('click', () => {
      if (/\.dmg$/.test(a.href)) count('download-' + (a.closest('header') ? 'header' : a.id === 'heroDl' ? 'hero' : 'end') + (de ? '' : '-en'), true);
    }));
  }

  /* A link to a question opens its answer. */
  const open = () => { let d; try { d = location.hash && document.getElementById(decodeURIComponent(location.hash.slice(1))); } catch { return; } if (d && d.tagName === 'DETAILS') d.open = true; };
  addEventListener('hashchange', open); open();
})();
