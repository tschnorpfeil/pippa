/// More page scripts for Pippa's browser. Like those in WKBrowserSession.swift they run in the isolated content world, so a
/// page can neither read nor change them; what they return is still what a page says about itself.
enum BrowserPageScripts {
    /// Goes before the snapshot and the action script: finding elements also in open shadow roots, and what the structure of
    /// an element says a click does (`BrowserElementFacts`). The Swift side decides what that is worth.
    static let structure = #"""
    // Every open shadow root under `root`, outermost first.
    const rootsIn = (root) => {
      const found = [root];
      for (let i = 0; i < found.length && found.length < 400; i += 1) {
        for (const el of found[i].querySelectorAll('*')) if (el.shadowRoot) found.push(el.shadowRoot);
      }
      return found;
    };
    // In the order a person reads them: a shadow root's elements stand where its host stands.
    const deep = (selector) => {
      const roots = rootsIn(document);
      if (roots.length === 1) return Array.from(document.querySelectorAll(selector));
      const out = [];
      const walk = (root) => {
        for (const el of root.querySelectorAll('*')) {
          if (el.matches(selector)) out.push(el);
          if (el.shadowRoot) walk(el.shadowRoot);
        }
      };
      walk(document);
      return out;
    };
    // `closest` that also leaves a shadow root through its host.
    const above = (el, selector) => {
      for (let node = el; node;) {
        const hit = node.closest(selector);
        if (hit) return hit;
        const root = node.getRootNode();
        node = root instanceof ShadowRoot ? root.host : null;
      }
      return null;
    };
    // A checkbox or radio drawn by its label is there for the person although the input itself is hidden.
    const usable = (el) => visible(el)
      || (['checkbox', 'radio'].includes(typeOf(el)) && Array.from(el.labels || []).some((label) => visible(label)));
    const onScreen = (el) => {
      const box = (visible(el) ? el : el.labels?.[0] ?? el).getBoundingClientRect();
      return box.bottom > 0 && box.right > 0 && box.top < innerHeight && box.left < innerWidth;
    };
    // The refusal of consent tools that name it themselves, each only inside that tool's own notice.
    const refusals = [
      ['#onetrust-consent-sdk', '#onetrust-reject-all-handler, .ot-pc-refuse-all-handler'],
      ['#CybotCookiebotDialog', '#CybotCookiebotDialogBodyButtonDecline, #CybotCookiebotDialogBodyLevelButtonLevelOptinDeclineAll'],
      ['#usercentrics-root, #usercentrics-cmp-ui', '[data-testid="uc-deny-all-button"], button#deny, .uc-deny-button'],
      ['#didomi-host', '#didomi-notice-disagree-button, .didomi-continue-without-agreeing'],
      ['.fc-consent-root', '.fc-cta-do-not-consent'],
      ['.cmplz-cookiebanner', '.cmplz-deny'],
      ['.klaro', '.cn-decline, .cm-btn-decline'],
      ['#BorlabsCookieBox', '[data-cookie-refuse]'],
      ['#cmpbox', '#cmpwelcomebtnno, #cmpwelcomebtnno a, .cmpboxbtnno'],
      ['#truste-consent-track', '#truste-consent-required'],
      ['.cky-consent-container', '.cky-btn-reject'],
      ['#iubenda-cs-banner', '.iubenda-cs-reject-btn'],
      ['.osano-cm-window', '.osano-cm-denyAll'],
      ['.cookiefirst-root', '[data-cookiefirst-action="reject"]'],
    ];
    const byID = (el, ids) => String(ids || '').split(/\s+/).filter(Boolean).map((id) => el.getRootNode().getElementById?.(id) ?? document.getElementById(id));
    const controlOf = (el) => {
      if (['INPUT', 'SELECT', 'TEXTAREA', 'OPTION', 'LABEL'].includes(el.tagName) || el.isContentEditable) return null;
      if (refusals.some(([notice, handle]) => el.matches(handle) && above(el, notice) !== null && above(el, notice) !== el)) return 'refusal';
      if (el.getAttribute('role') === 'tab' && el.hasAttribute('aria-selected')) {
        const list = above(el, '[role=tablist]');
        const within = (tab) => above(tab, '[role=tablist]') === list;
        if (list && Array.from(el.getRootNode().querySelectorAll('[role=tab]')).filter(within).length > 1) return 'tab';
      }
      if (el.tagName === 'SUMMARY') {
        const details = el.parentElement;
        return details?.tagName === 'DETAILS' && details.querySelector(':scope > summary') === el ? 'disclosure' : null;
      }
      if (['true', 'false'].includes(el.getAttribute('aria-expanded'))) {
        if (['true', 'menu', 'listbox', 'tree'].includes(el.getAttribute('aria-haspopup'))) return 'menu';
        const parts = byID(el, el.getAttribute('aria-controls'));
        if (parts.length && parts.every((part) => part && part !== el)) return 'disclosure';
      }
      const isButton = (node) => node.tagName === 'BUTTON' || (node.tagName !== 'A' && node.getAttribute('role') === 'button');
      if (isButton(el)) {
        const nav = above(el, 'nav, [role=navigation]');
        if (nav && Array.from(nav.querySelectorAll('[aria-current="page"]')).some((node) => node !== el && isButton(node))) return 'paging';
      }
      return null;
    };
    const targetOf = (el) => {
      const link = el.closest('a[href]');
      return link ? (link.getAttribute('target') ?? document.querySelector('base[target]')?.getAttribute('target') ?? '') : '';
    };
    // The field or the button of a search: a form that asks for a page (GET), or a search field without a form.
    const searches = (el) => {
      const field = 'input[type=search], [role=searchbox], input[name=q], input[name=query], input[name=search], input[name=suche]';
      if (!el.form) return el.matches(field);
      const method = String(el.form.getAttribute('method') || 'get').toLowerCase();
      return method === 'get' && !el.hasAttribute('formmethod') && (el.form.querySelector(field) !== null || above(el, 'search, [role=search]') !== null)
        && el.form.querySelector('input[type=password], textarea') === null;
    };
    const factsOf = (el) => ({
      control: controlOf(el),
      inForm: Boolean(el.form || (el.closest('form') !== null) || above(el, 'form') !== null || el.hasAttribute('formaction') || el.hasAttribute('form')),
      opensWindow: !['', '_self', '_top', '_parent'].includes(targetOf(el).toLowerCase()),
      downloads: el.closest('a[download]') !== null,
      sendsTo: el.form ? resolvedFormAction(el) : null,
      searches: searches(el),
    });
    // An icon says what it is in its picture.
    const pictureName = (el) => {
      const image = Array.from(el.querySelectorAll('img[alt], [role=img][aria-label], svg')).find((node) =>
        node.getAttribute('alt') || node.getAttribute('aria-label') || node.querySelector?.('title'));
      return image ? (image.getAttribute('alt') || image.getAttribute('aria-label') || image.querySelector('title')?.textContent || '') : '';
    };
    // Things that only a script makes clickable. Boxes around other controls, or around half the page, are none.
    const clickable = '[onclick], [tabindex="0"]';
    const controls = 'a[href], button, input, select, textarea, summary, [contenteditable=""], [contenteditable=true], [role=button], [role=link], [role=textbox], '
      + '[role=searchbox], [role=checkbox], [role=radio], [role=switch], [role=combobox], [role=tab], [role=menuitem], [role=menuitemradio], [role=menuitemcheckbox], '
      + '[role=option], [aria-expanded], [aria-haspopup]';
    const isTarget = (el) => el.matches(controls)
      || (el.querySelector(controls) === null && el.closest(controls) === null && !el.shadowRoot && (el.innerText || '').trim().length > 0 && (el.innerText || '').length <= 200);
    // Text in shadow roots: `innerText` of the page leaves it out.
    const shadowText = () => rootsIn(document).slice(1).filter((root) => visible(root.host))
      .map((root) => Array.from(root.children).filter((el) => !['STYLE', 'SCRIPT', 'SLOT', 'LINK'].includes(el.tagName)).map((el) => el.innerText || '').join('\n')).join('\n');
    """#

    /// Counts what changes in the page, so Swift can wait until it is quiet. A page's own timers may sleep while nobody sees
    /// the page; this is asked from outside. Changes of `style` are left out: a moving picture is not news.
    static let pulse = #"""
    if (!window.__pippaPulse) {
      const pulse = { n: 0 };
      const watch = new MutationObserver((list) => { pulse.n += list.length; });
      const options = { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['class', 'hidden', 'open', 'aria-expanded', 'aria-selected', 'aria-hidden', 'aria-busy'] };
      watch.observe(document, options);
      for (const el of document.querySelectorAll('*')) if (el.shadowRoot) watch.observe(el.shadowRoot, options);
      window.__pippaPulse = pulse;
    }
    const seen = (el) => { const box = el.getBoundingClientRect(); return box.width > 0 && box.height > 0 && box.bottom > 0 && box.top < innerHeight; };
    const busy = Array.from(document.querySelectorAll('[aria-busy="true"], progress:not([value]), [role=progressbar]:not([aria-valuenow])')).some(seen);
    return { n: window.__pippaPulse.n, busy };
    """#

    /// Scrolls the page, or the list `ref` belongs to; a page that does not scroll itself hands over to its largest list.
    static let scroll = #"""
    const scrolls = (el) => el.scrollHeight > el.clientHeight + 8 && ['auto', 'scroll', 'overlay'].includes(getComputedStyle(el).overflowY);
    const page = document.scrollingElement || document.documentElement;
    let box = null;
    if (ref) {
      const el = window.__pippaSnapshot === snapshotId ? window.__pippaRefs?.get(ref) : null;
      if (!el || !el.isConnected) return { error: 'stale' };
      for (let node = el; node && !box; node = node.parentElement ?? (node.getRootNode() instanceof ShadowRoot ? node.getRootNode().host : null)) {
        if (node !== page && node !== document.body && scrolls(node)) box = node;
      }
    } else if (page.scrollHeight <= page.clientHeight + 8 || getComputedStyle(page).overflowY === 'hidden') {
      const area = (el) => { const b = el.getBoundingClientRect(); return Math.max(0, Math.min(b.right, innerWidth) - Math.max(b.left, 0)) * Math.max(0, Math.min(b.bottom, innerHeight) - Math.max(b.top, 0)); };
      const boxes = Array.from(document.querySelectorAll('*')).filter((el) => el !== page && scrolls(el));
      box = boxes.sort((a, b) => area(b) - area(a))[0] ?? null;
    }
    const target = box ?? page;
    const height = box ? box.clientHeight : innerHeight;
    const before = target.scrollTop;
    const top = { down: before + height * 0.85, up: before - height * 0.85, top: 0, end: target.scrollHeight }[to];
    target.scrollTo({ top, behavior: 'instant' });
    window.__pippaScroller = target;
    return { ok: true, moved: Math.abs(target.scrollTop - before) > 1 };
    """#

    /// The text on screen in the part that was scrolled last. What stays in place there (a sticky header, a cookie notice)
    /// comes last: it was there before, and it must not take the room of what is new.
    static let view = #"""
    const target = window.__pippaScroller?.isConnected ? window.__pippaScroller : (document.scrollingElement || document.documentElement);
    const isPage = target === document.scrollingElement || target === document.documentElement;
    const area = isPage ? { top: 0, bottom: innerHeight, left: 0, right: innerWidth } : target.getBoundingClientRect();
    const top = Math.max(0, area.top), bottom = Math.min(innerHeight, area.bottom);
    const inside = (box) => box.width > 0 && box.height > 0 && box.bottom > top + 2 && box.top < bottom - 2 && box.right > 0 && box.left < innerWidth;
    const styles = new Map();
    const style = (el) => { if (!styles.has(el)) { const s = getComputedStyle(el); styles.set(el, { display: s.display, fixed: ['fixed', 'sticky'].includes(s.position), hidden: s.visibility === 'hidden' }); } return styles.get(el); };
    const stays = (el) => { for (let node = el; node && node !== target; node = node.parentElement ?? (node.getRootNode() instanceof ShadowRoot ? node.getRootNode().host : null)) if (style(node).fixed) return true; return false; };
    const blockOf = (el) => { let node = el; while (node.parentElement && /^(inline|contents|table-cell)/.test(style(node).display)) node = node.parentElement; return node; };
    const moving = [], staying = [];
    const range = document.createRange();
    const read = (root) => {
      const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        if (node.nodeType === 1) { if (node.shadowRoot) read(node.shadowRoot); continue; }
        const parent = node.parentElement;
        if (!parent || !node.data.trim() || ['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE'].includes(parent.tagName) || style(parent).hidden) continue;
        range.selectNodeContents(node);
        const box = range.getBoundingClientRect();
        if (!inside(box)) continue;
        let text = node.data;
        if (box.height > (bottom - top) * 0.6 && text.length > 400) {
          // One long text: only the lines on screen.
          text = '';
          for (let at = 0; at < node.data.length; at += 80) {
            range.setStart(node, at); range.setEnd(node, Math.min(node.data.length, at + 80));
            if (inside(range.getBoundingClientRect())) text += node.data.slice(at, at + 80);
          }
        }
        (stays(parent) ? staying : moving).push([blockOf(parent), text]);
      }
    };
    read(document.body);
    const join = (parts) => parts.reduce((out, [block, text], i) => out + (i === 0 ? '' : parts[i - 1][0] === block ? ' ' : '\n') + text, '')
      .replace(/[ \t\f\v\u00a0]+/g, ' ').replace(/\s*\n\s*/g, '\n').trim();
    const height = isPage ? innerHeight : target.clientHeight;
    return { text: [join(moving), join(staying)].filter(Boolean).join('\n').slice(0, limit), atEnd: target.scrollTop + height >= target.scrollHeight - 4 };
    """#

    /// Follows one element and reports where it is, also while the page scrolls or moves it. Only the place leaves the page:
    /// the frame itself is drawn by the app, above the web view. `token` tells one watch from the next.
    static let watch = #"""
    window.__pippaWatch = token;
    const el = window.__pippaSnapshot === snapshotId ? window.__pippaRefs?.get(ref) : null;
    if (!el) return null;
    const measured = () => {
      if (!el.isConnected) return null;
      const own = el.getBoundingClientRect();
      // A checkbox drawn by its label: the frame goes around what the person sees.
      const box = own.width > 1 && own.height > 1 && getComputedStyle(el).opacity !== '0' ? own : (el.labels?.[0] ?? el).getBoundingClientRect();
      const x = box.left + box.width / 2, y = box.top + box.height / 2;
      const isIn = x > 0 && y > 0 && x < innerWidth && y < innerHeight;
      let hit = isIn ? document.elementFromPoint(x, y) : null;
      while (hit?.shadowRoot?.elementFromPoint(x, y) && hit.shadowRoot.elementFromPoint(x, y) !== hit) hit = hit.shadowRoot.elementFromPoint(x, y);
      const label = el.labels?.[0];
      const covered = isIn && hit !== null && hit !== el && !el.contains(hit) && !hit.contains(el) && !(label && (label === hit || label.contains(hit)));
      return { token, x: box.left, y: box.top, w: box.width, h: box.height, page: innerWidth, covered };
    };
    if (reveal) {
      const box = el.getBoundingClientRect();
      if (box.top < 0 || box.bottom > innerHeight) el.scrollIntoView({ block: 'center', behavior: 'instant' });
    }
    let last = '';
    const follow = () => {
      if (window.__pippaWatch !== token) return;
      const place = measured();
      const now = JSON.stringify(place);
      if (now !== last) { last = now; window.webkit?.messageHandlers?.pippaPlace?.postMessage(place ?? { token, gone: true }); }
      if (place) requestAnimationFrame(follow);
    };
    requestAnimationFrame(follow);
    return measured();
    """#

    /// The readable part of the page as plain blocks. For the person's eyes only: the app draws them as text, and nothing
    /// of it reaches the AI.
    static let reader = #"""
    const text = (el) => (el.innerText || '').replace(/[ \t\u00a0]+/g, ' ').replace(/\s*\n\s*/g, '\n').trim();
    const shown = (el) => el.getClientRects().length > 0;
    const weight = (el) => Array.from(el.querySelectorAll('p')).filter(shown).reduce((sum, p) => sum + text(p).length, 0);
    const named = Array.from(document.querySelectorAll('article, main, [role=main]')).filter(shown);
    let best = named.sort((a, b) => weight(b) - weight(a))[0] ?? null;
    const all = weight(document.body);
    // A marked part that holds little of the page's text is a teaser, not the article.
    if (!best || weight(best) < 200 || weight(best) < all * 0.35) {
      // Without a marked article: the box that holds most of the paragraphs directly.
      const scores = new Map();
      for (const p of Array.from(document.querySelectorAll('p')).filter(shown)) {
        const box = p.parentElement?.closest('section, div, td, body') ?? document.body;
        scores.set(box, (scores.get(box) ?? 0) + text(p).length);
      }
      const top = Array.from(scores).sort((a, b) => b[1] - a[1])[0];
      if (top && top[1] > (best ? weight(best) : 0)) best = top[0];
      if (best && weight(best) < all * 0.35) best = document.body;
    }
    if (!best) best = document.body;
    const skip = 'nav, aside, footer, form, button, [role=navigation], [role=complementary], [aria-hidden=true], .mw-editsection, .noprint, sup.reference';
    const kinds = { H1: 'title', H2: 'heading', H3: 'subheading', H4: 'subheading', H5: 'subheading', P: 'text', LI: 'item', BLOCKQUOTE: 'quote', PRE: 'code', FIGCAPTION: 'note', DT: 'subheading', DD: 'text', TR: 'row' };
    const out = [];
    let length = 0;
    const own = Array.from(best.querySelectorAll(Object.keys(kinds).join(',')));
    for (const el of own) {
      if (out.length >= 600 || length > 150000) break;
      if (!shown(el) || el.closest(skip)) continue;
      // A paragraph in a quote or a list entry belongs to that block.
      if (own.length && el.parentElement?.closest('li, blockquote, pre, tr, dd') && best.contains(el.parentElement.closest('li, blockquote, pre, tr, dd')) && el.tagName !== 'LI') continue;
      let words = el.tagName === 'TR' ? Array.from(el.cells).map(text).filter(Boolean).join('  ·  ') : el.tagName === 'PRE' ? (el.innerText || '').trimEnd() : text(el);
      if (el.tagName === 'LI') {
        const inner = el.querySelector('ul, ol');
        if (inner) words = Array.from(el.childNodes).filter((n) => !['UL', 'OL'].includes(n.nodeName)).map((n) => n.textContent || '').join(' ').replace(/\s+/g, ' ').trim();
      }
      if (!words) continue;
      out.push({ kind: kinds[el.tagName], text: words.slice(0, 8000) });
      length += words.length;
    }
    return { title: String(document.title || '').slice(0, 300), blocks: out };
    """#
}
