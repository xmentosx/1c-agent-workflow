// Optional Playwright smoke. Use a project's existing installation or NODE_PATH.
const { chromium } = require('playwright-core');
const { pathToFileURL } = require('node:url');
const path = require('node:path');
const assert = require('node:assert/strict');

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH || undefined });
  try {
    const page = await browser.newPage({ viewport: { width: 1280, height: 755 }, locale: 'ru-RU' });
    const errors = [];
    page.on('pageerror', (e) => errors.push(String(e)));
    await page.goto(pathToFileURL(path.resolve(__dirname, 'dist/page.html')).href);
    const get = (s) => page.locator(s),
      bar = get('[data-index="2"] .bar'),
      duration = get('#duration'),
      date = get('#start');
    const w = (await get('.day').first().boundingBox()).width;
    async function drag(delta, resize) {
      const { x, y, width, height } = await bar.boundingBox();
      const px = x + (resize ? width - 5 : width / 2);
      await page.mouse.move(px, y + height / 2);
      await page.mouse.down();
      await page.mouse.move(px + w * delta, y + height / 2, { steps: 10 });
      await page.mouse.up();
    }
    assert.equal(await get('.bar.overdue').count(), 2);
    if (process.env.PLAN_PREVIEW)
      await page.screenshot({ path: process.env.PLAN_PREVIEW, fullPage: true });
    assert.equal(
      await page.evaluate(() =>
        window.itlPlanOpen(JSON.stringify({ protocol: 1, revision: 0, periods: null })),
      ),
      true,
    );
    await drag(2, false);
    assert.equal(await date.inputValue(), '2026-12-11');
    await drag(1, true);
    assert.equal(await duration.inputValue(), '5');
    await get('#save').click();
    const request = await page.evaluate(() => JSON.parse(window.itlPlanTake()));
    assert.deepEqual(request.periods[2], [11, 5]);
    assert(await get('#save').isDisabled());
    const ack = async (n) =>
      page.evaluate(
        (request) => window.itlPlanAck(JSON.stringify({ protocol: 1, request, revision: 1 })),
        n,
      );
    assert.equal(await ack(0), false);
    // The response can arrive while a different drag still has pointer capture.
    const box = await bar.boundingBox();
    const center = box.x + box.width / 2;
    await page.mouse.move(center, box.y + 12);
    await page.mouse.down();
    await page.mouse.move(center + w, box.y + 12, { steps: 4 });
    assert.equal(await ack(request.request), true);
    await page.mouse.move(center + 2 * w, box.y + box.height * 2, { steps: 4 });
    await page.mouse.up();
    assert.equal(await ack(request.request), false);
    assert.equal(await date.inputValue(), '2026-12-13');
    await drag(-1, false);
    assert.equal(await date.inputValue(), '2026-12-12');
    assert(await get('#save').isEnabled());
    await get('#undo').click();
    assert.equal(await date.inputValue(), '2026-12-11');
    await get('#late').click();
    assert.equal(await get('.bar').count(), 1);
    await get('#reset').click();
    await bar.focus();
    await bar.press('ArrowRight');
    assert.equal(await date.inputValue(), '2026-12-10');
    await page.setViewportSize({ width: 410, height: 860 });
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    assert.deepEqual(errors, []);
    console.log(
      'PASS pointer drag, resize, overdue filter, stale & duplicate ACK, concurrent edit, undo, keyboard, 410px, no JS errors',
    );
  } finally {
    await browser.close();
  }
})().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
