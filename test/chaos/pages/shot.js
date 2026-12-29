// node shot.js STATEFILE URL OUTPREFIX SCOPE [ACTIONS_JSON]
// Opens URL at phone and desktop sizes, light and dark, in WebKit, does the
// actions, measures inside SCOPE as ui-build says, and takes a screenshot.
const { webkit } = require(process.env.PW);
const SCALE = { phone: [14, 16, 18, 20, 24, 30], desktop: [13, 15, 17, 20, 24, 34] };
const measure = (scope) => {
  const root = document.querySelector(scope) || document.body;
  const vis = (el) => {
    const r = el.getBoundingClientRect(); const s = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none';
  };
  const sr = (el) => el.closest('.sr-only') !== null;
  const sizes = {};
  const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let n;
  while ((n = w.nextNode())) {
    if (!n.textContent.trim()) continue;
    const el = n.parentElement;
    if (!el || !vis(el) || sr(el)) continue;
    const k = Math.round(parseFloat(getComputedStyle(el).fontSize) * 10) / 10;
    sizes[k] = (sizes[k] || 0) + 1;
  }
  const de = document.documentElement;
  const name = (el) => (el.id ? '#' + el.id : el.tagName.toLowerCase()) + ' "' + (el.innerText || el.value || '').trim().slice(0, 40) + '"';
  const past = [...root.querySelectorAll('*')].filter((el) => vis(el) && !sr(el) &&
    (el.getBoundingClientRect().right > innerWidth + 0.5 || el.getBoundingClientRect().left < -0.5)).slice(0, 6).map(name);
  const clipped = [...root.querySelectorAll('*')].filter((el) => vis(el) && !sr(el) && el.children.length === 0 &&
    el.scrollWidth - el.clientWidth > 1 && !/truncate/.test(el.className) && !['INPUT', 'TEXTAREA'].includes(el.tagName)).slice(0, 6).map(name);
  const taps = [...root.querySelectorAll('a[href], button, select, textarea, input:not([type=hidden]), [role=button]')]
    .filter((el) => vis(el) && !el.closest('.tap-target') && !el.classList.contains('tap-target') && !el.closest('.prose'))
    .map((el) => (['checkbox', 'radio'].includes(el.type) && el.closest('label')) || el)
    .filter((el, i, all) => all.indexOf(el) === i)
    .map((el) => ({ el, r: el.getBoundingClientRect() }))
    .filter(({ r }) => r.height < 43.5 || r.width < 43.5)
    .map(({ el, r }) => name(el) + ' ' + Math.round(r.width) + 'x' + Math.round(r.height)).slice(0, 8);
  return { innerWidth, overflow: de.scrollWidth - de.clientWidth, sizes, past, clipped, taps,
    emdash: /\u2014/.test(root.innerText), found: !!document.querySelector(scope) };
};
(async () => {
  const [state, url, out, scope, actions] = process.argv.slice(2);
  const browser = await webkit.launch();
  const results = [];
  for (const [w, h, tag, scheme] of [[402, 874, 'phone', 'light'], [402, 874, 'phone-dark', 'dark'], [1440, 900, 'desktop', 'light'], [1440, 900, 'desktop-dark', 'dark']]) {
    const ctx = await browser.newContext({ storageState: state, viewport: { width: w, height: h }, deviceScaleFactor: 2, colorScheme: scheme,
      // A phone is touched: the pointer is coarse, and controls are a finger's height.
      hasTouch: w < 800, isMobile: w < 800 });
    const page = await ctx.newPage();
    let note = null;
    try {
      await page.goto(url, { waitUntil: 'load' });
      await page.waitForSelector('[data-phx-main].phx-connected', { state: 'attached', timeout: 20000 });
      for (const a of JSON.parse(actions || '[]')) {
        if (a.wait) await page.waitForSelector(a.wait, { timeout: a.ms || 60000 });
        if (a.click) await page.locator(a.click).first().click();
        if (a.check) await page.locator(a.check).first().check();
        if (a.uncheck) await page.locator(a.uncheck).first().uncheck();
        if (a.fill) await page.locator(a.fill[0]).first().fill(a.fill[1]);
        if (a.sleep) await page.waitForTimeout(a.sleep);
      }
      await page.waitForTimeout(700);
      const el = await page.$(scope);
      if (el) await el.scrollIntoViewIfNeeded();
      await page.waitForTimeout(200);
    } catch (e) { note = String(e).split('\n')[0].slice(0, 160); }
    const m = await page.evaluate(measure, scope).catch((e) => ({ error: String(e).slice(0, 100) }));
    await page.screenshot({ path: `${out}-${tag}.png` });
    const scale = SCALE[tag.startsWith('phone') ? 'phone' : 'desktop'];
    const off = Object.keys(m.sizes || {}).filter((k) => !scale.includes(Number(k)));
    results.push({ tag, note, innerWidth: m.innerWidth, found: m.found, overflow: m.overflow, sizes: m.sizes, off_scale: off,
      past: m.past, clipped: m.clipped, taps: tag.startsWith('desktop') ? [] : m.taps, emdash: m.emdash });
    await ctx.close();
  }
  await browser.close();
  console.log(JSON.stringify(results));
})().catch((e) => { console.log(JSON.stringify([{ error: String(e).slice(0, 300) }])); process.exit(1); });
