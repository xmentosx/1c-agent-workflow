// Optional acceptance of the unpacked application. No dependencies in the build.
const { chromium } = require("playwright-core");
const assert = require("node:assert/strict");
const path = require("node:path");
const { spawn } = require("node:child_process");
const { once } = require("node:events");
const fs = require("node:fs");
const readline = require("node:readline");

async function run() {
  const [directory, output, python] = process.argv.slice(2);
  const cwd = path.resolve(directory);
  assert(
    !fs.existsSync(path.join(cwd, "plan.sqlite3")),
    "Unpack into an unused directory",
  );
  fs.mkdirSync(output, { recursive: true });
  const browser = await chromium.launch({
    executablePath: process.env.CHROMIUM_PATH,
  });
  let child;
  const errors = [];
  async function start(port = 0) {
    child = spawn(
      python,
      ["-I", "-S", "-B", "server.py", "--port", String(port)],
      {
        cwd,
        windowsHide: true,
        stdio: ["ignore", "pipe", "inherit"],
        env: { SystemRoot: process.env.SystemRoot, PATH: path.dirname(python) },
      },
    );
    const lines = readline.createInterface({ input: child.stdout });
    const timer = setTimeout(() => child.kill(), 15000);
    try {
      for await (const url of lines) {
        assert.match(url, /^http:\/\/127\.0\.0\.1:\d+$/);
        return url;
      }
      throw Error("Server did not start");
    } finally {
      clearTimeout(timer);
      lines.close();
    }
  }
  async function stop() {
    if (!child || child.exitCode !== null || child.signalCode) return;
    const exit = once(child, "exit");
    child.kill();
    await exit;
    child = undefined;
  }
  try {
    const url = await start();
    async function open() {
      const page = await browser.newPage({
        viewport: { width: 1360, height: 890 },
        locale: "ru-RU",
      });
      page.on("pageerror", (error) => errors.push(String(error)));
      await page.route("**/*", (route) => {
        if (new URL(route.request().url()).origin === url)
          return route.continue();
        errors.push("unexpected origin");
        return route.abort();
      });
      await page.goto(url);
      await page.waitForSelector("main:not([inert]) .bar");
      return page;
    }
    const a = await open();
    const b = await open();
    const range = (page) => page.locator('[data-index="2"] .date').innerText();
    const bar = (page) => page.locator('[data-index="2"] .bar');
    assert.equal(await range(a), "09–12");
    assert.equal(await a.locator(".bar").count(), 8);
    await a.click("#late");
    assert.equal(await a.locator(".bar").count(), 2);
    await a.click("#all");
    const step = (await a.locator(".day").first().boundingBox()).width;
    async function move(locator) {
      const box = await locator.boundingBox();
      const x = box.x + box.width / 2,
        y = box.y + box.height / 2;
      await a.mouse.move(x, y);
      await a.mouse.down();
      await a.mouse.move(x + step, y, { steps: 6 });
      await a.mouse.up();
    }
    await move(bar(a));
    assert.equal(await range(a), "10–13");
    await move(bar(a).locator("i"));
    assert.equal(await range(a), "10–14");
    await a.screenshot({ path: path.join(output, "edit.png"), fullPage: true });
    await stop();
    await a.click("#save");
    await a.getByText(/Сервер недоступен/).waitFor();
    assert.equal(await range(a), "10–14");
    assert.equal(await start(new URL(url).port), url);
    const response = a.waitForResponse((r) => r.request().method() === "PUT");
    await a.click("#save");
    const saved = await response;
    assert.equal(saved.status(), 200);
    assert.deepEqual((await saved.json()).tasks[2].slice(1, 3), [10, 5]);
    await a.getByText("План сохранён", { exact: true }).waitFor();
    await a.screenshot({ path: path.join(output, "plan.png"), fullPage: true });
    await bar(b).press("Shift+ArrowLeft");
    assert.equal(await range(b), "09–11");
    const conflict = b.waitForResponse((r) => r.request().method() === "PUT");
    await b.click("#save");
    assert.equal((await conflict).status(), 409);
    await b.getByText(/в другом окне/).waitFor();
    await a.close();
    await b.close();
    await stop();
    assert.equal(await start(new URL(url).port), url);
    const reopened = await open();
    assert.equal(await range(reopened), "10–14");
    await reopened.click("#reset");
    assert.equal(await range(reopened), "09–12");
    await reopened.click("#undo");
    assert.equal(await range(reopened), "10–14");
    await reopened.setViewportSize({ width: 390, height: 844 });
    assert(
      await reopened.evaluate(
        () => document.documentElement.scrollWidth <= innerWidth,
      ),
    );
    const days = await reopened
      .locator(".head .day")
      .evaluateAll((elements) =>
        elements.map((element) => element.getBoundingClientRect().width),
      );
    assert.equal(days.length, 14);
    assert(days.every((width) => width > 20 && Math.abs(width - days[0]) < 1));
    await reopened.screenshot({
      path: path.join(output, "mobile.png"),
      fullPage: true,
    });
    assert.deepEqual(errors, []);
    console.log(
      JSON.stringify({
        browser: browser.version(),
        before: "09–12",
        after: await range(reopened),
        offlineRetry: true,
        saved: 200,
        staleWrite: 409,
        restart: true,
        errors,
      }),
    );
  } finally {
    await stop();
    await browser.close();
  }
}
run().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
