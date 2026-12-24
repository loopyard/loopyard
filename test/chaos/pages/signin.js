// node signin.js LINKFILE STATEFILE : redeems the throwaway server's own
// sign-in link (read from a file, never printed) and keeps the session.
const { webkit } = require(process.env.PW);
const fs = require('fs');
(async () => {
  const [linkFile, stateFile] = process.argv.slice(2);
  const link = fs.readFileSync(linkFile, 'utf8').trim();
  const browser = await webkit.launch();
  const ctx = await browser.newContext();
  const page = await ctx.newPage();
  await page.goto(link, { waitUntil: 'load' });
  for (let i = 0; i < 4 && page.url().includes('/join/'); i++) {
    const button = page.locator('form button, form input[type=submit]').first();
    if (await button.count()) {
      await Promise.all([page.waitForLoadState('load'), button.click()]);
      await page.waitForTimeout(500);
    } else break;
  }
  const ok = !page.url().includes('/join/') && !page.url().includes('/welcome');
  await ctx.storageState({ path: stateFile });
  await browser.close();
  console.log(JSON.stringify({ signed_in: ok, path: new URL(page.url()).pathname.replace(/[A-Za-z0-9_-]{16,}/g, '…') }));
  process.exit(ok ? 0 : 1);
})().catch(e => { console.log(JSON.stringify({ error: String(e).slice(0, 200) })); process.exit(1); });
