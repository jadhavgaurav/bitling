import assert from 'node:assert/strict';
import test from 'node:test';
import { existsSync, readFileSync } from 'node:fs';
import { chromium } from 'playwright';

const root = new URL('../', import.meta.url);
const demo = readFileSync(new URL('docs/demo.html', root), 'utf8');

test('the website lists every pet in the app and has a picture for each', () => {
  const roster = demo.slice(demo.indexOf('const PET_ROSTER = ['));
  const ids = [...roster.slice(0, roster.indexOf('\n  ];')).matchAll(/\{ id: '(\w+)'/g)].map((m) => m[1]);
  const listed = [...readFileSync(new URL('apps/web/data/pets.ts', root), 'utf8').matchAll(/^ {4}id: "(\w+)"/gm)].map((m) => m[1]);
  assert.ok(ids.length > 0);
  assert.deepEqual([...listed].sort(), [...ids].sort());
  for (const id of ids) {
    for (const folder of ['apps/web/public', 'docs']) assert.ok(existsSync(new URL(`${folder}/avatars/${id}.png`, root)), `${folder} has no picture of ${id}`);
  }
});

test('the demo header never overlaps the pet picker', async () => {
  const browser = await chromium.launch({ channel: 'chrome' });
  try {
    for (const [width, height] of [[1280, 900], [900, 700], [800, 700], [390, 844], [320, 640]]) {
      const page = await browser.newPage({ viewport: { width, height } });
      await page.route('http://demo.test/**', (route) => new URL(route.request().url()).pathname === '/'
        ? route.fulfill({ contentType: 'text/html', body: demo }) : route.abort());
      await page.goto('http://demo.test/');
      // Picking a pet unboxes it, which shows the meters and makes the name card taller.
      await page.locator('.pet-chip').first().click();
      await page.locator('#meters').waitFor({ state: 'visible' });
      const boxes = await page.evaluate(() => ['.who', '.tools', '#petBar'].map((s) => {
        const { left, right, top, bottom } = document.querySelector(s).getBoundingClientRect();
        return { s, left, right, top, bottom };
      }));
      for (const [i, a] of boxes.entries()) {
        assert.ok(a.left >= 0 && a.right <= width, `${a.s} leaves the page at ${width}px`);
        for (const b of boxes.slice(i + 1)) {
          assert.ok(a.right <= b.left || b.right <= a.left || a.bottom <= b.top || b.bottom <= a.top, `${a.s} overlaps ${b.s} at ${width}px`);
        }
      }
      await page.close();
    }
  } finally {
    await browser.close();
  }
});
