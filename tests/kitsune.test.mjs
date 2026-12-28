import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import test from 'node:test';
import { chromium } from 'playwright';
const run = promisify(execFile);

test('the fox lights one tail for each hour of the day, up to nine, and starts again the next day', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-kitsune-'));
  const browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
  try {
    const generated = join(directory, 'pet.html');
    await run('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', generated]);
    const html = (await readFile(generated, 'utf8')).replace('  // ---------------------------------------------------------------- boot',
      `window.__fox = { kitsuneTails, state, draw, canvas };
  // ---------------------------------------------------------------- boot`);
    const page = await browser.newPage({ viewport: { width: 360, height: 400 } });
    await page.addInitScript(() => {
      window.requestAnimationFrame = () => 0;
      window.webkit = { messageHandlers: { pet: { postMessage: () => {} } } };
      window.__petSavedState = JSON.stringify({ species: 'kitsune', hatched: true, sound: false, born: Date.now(), lastSeen: Date.now(), full: 90, energy: 90, joy: 50 });
    });
    await page.route('**/*', route => route.request().url() === 'http://pet.test/'
      ? route.fulfill({ contentType: 'text/html', body: html }) : route.abort());
    await page.goto('http://pet.test/');
    const r = await page.evaluate(() => {
      const { kitsuneTails, state, draw, canvas } = window.__fox;
      const hour = 3600000, start = new Date(2026, 0, 5, 8).getTime();
      // Foxfire-blue pixels: more lit tails must paint more of them.
      const blue = () => {
        draw();
        const { data } = canvas.getContext('2d').getImageData(0, 0, canvas.width, canvas.height);
        let n = 0;
        for (let i = 0; i < data.length; i += 4) if (Math.abs(data[i] - 127) < 12 && Math.abs(data[i + 1] - 227) < 12 && Math.abs(data[i + 2] - 232) < 12 && data[i + 3] > 200) n++;
        return n;
      };
      const out = { first: kitsuneTails(start), sameHour: kitsuneTails(start + 0.9 * hour), third: kitsuneTails(start + 2.1 * hour), full: kitsuneTails(start + 12 * hour), nextDay: kitsuneTails(start + 24 * hour) };
      state.foxDay = new Date().toDateString(); state.foxStart = Date.now();
      out.blueOne = blue();
      state.foxStart = Date.now() - 9 * hour;
      out.blueNine = blue();
      return out;
    });
    assert.deepEqual([r.first, r.sameHour, r.third, r.full, r.nextDay], [1, 1, 3, 9, 1]);
    assert.ok(r.blueOne > 0 && r.blueNine > r.blueOne * 3, `one lit tail painted ${r.blueOne} blue pixels, nine painted ${r.blueNine}`);
  } finally { await browser.close(); await rm(directory, { recursive: true, force: true }); }
});
