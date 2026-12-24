import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import test from 'node:test';
import { chromium } from 'playwright';
const run = promisify(execFile);

// Loads the generated pet page with a hatched robot, the way the host runs it, and hands back
// the pieces the water reminder is built from.
async function withPet(body) {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-water-'));
  const browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
  try {
    const generated = join(directory, 'pet.html');
    await run('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', generated]);
    const html = (await readFile(generated, 'utf8')).replace('  // ---------------------------------------------------------------- boot',
      `window.__water = { water, state, pet, update, draw, petTap, drink, canvas, WATER_SHOW, frameGapMs, particles, spawn, SPECIES, WATER_SCENES, waterSquash };
  // ---------------------------------------------------------------- boot`);
    const page = await browser.newPage({ viewport: { width: 360, height: 400 } });
    await page.addInitScript(() => {
      window.requestAnimationFrame = () => 0;
      window.webkit = { messageHandlers: { pet: { postMessage: () => {} } } };
      window.__petSavedState = JSON.stringify({ species: 'robot', hatched: true, sound: false, born: Date.now(), lastSeen: Date.now(), full: 90, energy: 90, joy: 50 });
    });
    await page.route('**/*', route => route.request().url() === 'http://pet.test/'
      ? route.fulfill({ contentType: 'text/html', body: html }) : route.abort());
    await page.goto('http://pet.test/');
    await body(page);
  } finally { await browser.close(); await rm(directory, { recursive: true, force: true }); }
}

// Pixels close to the reminder's water blue, anywhere on the canvas.
const countWater = (page) => page.evaluate(() => {
  const { canvas } = window.__water;
  const { data } = canvas.getContext('2d').getImageData(0, 0, canvas.width, canvas.height);
  let n = 0;
  for (let i = 0; i < data.length; i += 4) {
    if (Math.abs(data[i] - 111) < 14 && Math.abs(data[i + 1] - 202) < 14 && Math.abs(data[i + 2] - 242) < 14 && data[i + 3] > 200) n++;
  }
  return n;
});

test('thirst builds only while switched on and the person is at the computer', () => withPet(async (page) => {
  const r = await page.evaluate(() => {
    const { water, state, update } = window.__water;
    const out = {};
    window.petNative.water({ on: false, active: true, minutes: 90 });
    update(600);
    out.off = state.thirst;
    window.petNative.water({ on: true, active: false, minutes: 90 });
    update(600);
    out.away = state.thirst;
    window.petNative.water({ on: true, active: true, minutes: 90 });
    for (let i = 0; i < 45 * 60; i++) update(1);
    out.halfway = state.thirst;
    state.asleep = true;
    update(600);
    out.asleep = state.thirst;
    state.asleep = false;
    window.petNative.water({ on: true, active: true, minutes: 90, away: true });
    out.afterBreak = state.thirst;
    return out;
  });
  assert.equal(r.off, 0);
  assert.equal(r.away, 0);
  assert.ok(Math.abs(r.halfway - 0.5) < 0.01, `45 minutes of a 90 minute cycle is half: ${r.halfway}`);
  assert.equal(r.asleep, r.halfway, 'a sleeping pet does not get thirstier');
  assert.equal(r.afterBreak, 0, 'a long break starts the count again');
}));

test('the reminder shows on the pet once it is thirsty, and a tap clears it', () => withPet(async (page) => {
  await page.evaluate(() => { window.petNative.water({ on: true, active: true, minutes: 90 }); window.__water.update(0.1); window.__water.draw(); });
  assert.equal(await countWater(page), 0, 'nothing to see while the pet is fine');

  await page.evaluate(() => { const w = window.__water; w.state.thirst = 0.8; w.update(0.5); w.update(0.5); w.draw(); });
  assert.ok(await countWater(page) > 40, 'a thirsty pet shows the water ring');

  const after = await page.evaluate(() => {
    const w = window.__water;
    const joy = w.state.joy;
    w.petTap();
    return { thirst: w.state.thirst, joy: w.state.joy - joy, drinking: w.water.drinkT };
  });
  assert.equal(after.thirst, 0);
  assert.ok(after.joy >= 5, 'drinking cheers the pet up');
  assert.ok(after.drinking > 0, 'the pet gets a drinking animation');

  await page.evaluate(() => window.__water.update(2.5));
  await page.evaluate(() => window.__water.draw());
  assert.equal(await countWater(page) < 5, true, 'the reminder is gone once the drink is over');
}));

test('a pet that is not thirsty is petted as usual, and the menu item always resets', () => withPet(async (page) => {
  const r = await page.evaluate(() => {
    const w = window.__water;
    window.petNative.water({ on: true, active: true, minutes: 90 });
    w.state.thirst = 0.3;
    w.petTap();
    const stillThirsty = w.state.thirst;
    window.petNative.drank();
    return { stillThirsty, afterMenu: w.state.thirst };
  });
  assert.equal(r.stillThirsty, 0.3, 'a tap on a pet that is fine does not touch thirst');
  assert.equal(r.afterMenu, 0);
}));

test('the Water card shows only when the host has it, mirrors its settings and sends its actions', async () => {
  const browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
  try {
    const html = await readFile('apps/macos/web/panel.html', 'utf8');
    const open = async (water) => {
      const page = await browser.newPage({ viewport: { width: 920, height: 640 } });
      page.errors = [];
      page.on('pageerror', (error) => page.errors.push(error.message));
      await page.addInitScript(() => {
        window.__sent = [];
        window.webkit = { messageHandlers: { panel: { postMessage: (m) => window.__sent.push(m) } } };
      });
      await page.route('**/*', (route) => (route.request().url() === 'http://panel.test/'
        ? route.fulfill({ contentType: 'text/html', body: html }) : route.abort()));
      await page.goto('http://panel.test/');
      await page.evaluate((w) => window.panel.update({
        pet: { species: 'robot', hatched: true, name: 'Pixel', stage: 'Adult', age: '1 day', full: 70, energy: 70, joy: 70, sound: true },
        today: {}, lifetime: {}, events: [], alarms: [], species: [],
        watch: { repos: 1, version: '1.0.0', ...(w ? { water: w } : {}) },
      }), water);
      return page;
    };

    const without = await open(null);
    assert.equal(await without.locator('[data-needs="water"]').evaluate((el) => el.hidden), true, 'a host without reminders shows no card');
    await without.close();

    const page = await open({ on: true, minutes: 120, hours: '10-20' });
    assert.equal(await page.locator('[data-needs="water"]').evaluate((el) => el.hidden), false);
    assert.equal(await page.locator('[data-act="water:on"]').getAttribute('aria-checked'), 'true');
    assert.equal(await page.locator('[data-act="water:minutes:120"]').getAttribute('aria-pressed'), 'true');
    assert.equal(await page.locator('[data-act="water:minutes:90"]').getAttribute('aria-pressed'), 'false');
    assert.equal(await page.locator('[data-act="water:hours:10-20"]').getAttribute('aria-pressed'), 'true');
    await page.evaluate(() => { for (const a of ['water:on', 'water:minutes:60', 'water:hours:0-24', 'water:drank']) document.querySelector(`[data-act="${a}"]`).click(); });
    const actions = await page.evaluate(() => window.__sent.filter((m) => m.type === 'action').map((m) => m.value));
    assert.deepEqual(actions, ['water:on', 'water:minutes:60', 'water:hours:0-24', 'water:drank']);
    assert.deepEqual(page.errors, []);
    await page.close();
  } finally { await browser.close(); }
});

test('the host keeps its settings, takes only valid panel actions, and tells at-the-desk from away', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-water-swift-'));
  try {
    const probe = join(directory, 'main.swift');
    await writeFile(probe, `
import Foundation
let defaults = UserDefaults(suiteName: "bitling.water.test")!
defaults.removePersistentDomain(forName: "bitling.water.test")
var s = WaterSettings.load(from: defaults)
print("default", s.isOn, s.minutes, s.startHour, s.endHour)
print("on", s.apply("on"), s.isOn)
print("minutes", s.apply("minutes:60"), s.minutes, s.apply("minutes:45"), s.minutes)
print("hours", s.apply("hours:10-20"), s.startHour, s.endHour, s.apply("hours:3-4"), s.startHour)
print("junk", s.apply("nonsense"), s.apply("minutes"), s.apply("minutes:60:1"))
s.save(to: defaults)
let back = WaterSettings.load(from: defaults)
print("saved", back == s)
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "UTC")!
func at(_ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: hour, minute: 30))! }
print("work", s.isWorkTime(at(9), calendar: calendar), s.isWorkTime(at(10), calendar: calendar), s.isWorkTime(at(19), calendar: calendar), s.isWorkTime(at(20), calendar: calendar))
_ = s.apply("hours:0-24")
print("allday", s.isWorkTime(at(0), calendar: calendar), s.isWorkTime(at(23), calendar: calendar))
for (idle, locked) in [(5.0, false), (599.0, false), (601.0, false), (1199.0, false), (1201.0, false), (5.0, true)] {
    let p = WaterPresence.state(idle: idle, locked: locked)
    print("presence", Int(idle), locked, p.active, p.away)
}
`);
    const binary = join(directory, 'probe');
    await run('swiftc', ['-O', '-swift-version', '5', 'apps/macos/Sources/Water.swift', probe, '-o', binary]);
    const out = (await run(binary)).stdout.trim().split('\n');
    assert.deepEqual(out, [
      'default true 90 9 19',
      'on true false',
      'minutes true 60 false 60',
      'hours true 10 20 false 10',
      'junk false false false',
      'saved true',
      'work false true true false',
      'allday true true',
      'presence 5 false true false',
      'presence 599 false true false',
      'presence 601 false false false',
      'presence 1199 false false false',
      'presence 1201 false false true',
      'presence 5 true false false',
    ]);
  } finally { await rm(directory, { recursive: true, force: true }); }
});

test('the page redraws at full rate only while the pet is held', () => withPet(async (page) => {
  const gaps = await page.evaluate(() => {
    const w = window.__water;
    const out = {};
    w.state.species = 'robot';
    w.particles.length = 0;
    w.pet.held = false; w.pet.pressing = false;
    out.calm = w.frameGapMs();
    w.state.asleep = true;
    out.asleep = w.frameGapMs();
    w.state.asleep = false;
    w.spawn('heart', 100, 100, 3);
    out.particles = w.frameGapMs();
    w.particles.length = 0;
    w.pet.held = true;
    out.held = w.frameGapMs();
    w.pet.held = false;
    w.pet.mode = 'fly';
    out.hovering = w.frameGapMs();
    w.pet.mode = 'ground';
    return out;
  });
  assert.ok(Math.abs(gaps.calm - 1000 / 30) < 0.01, 'a calm pet is drawn at 30 fps');
  assert.ok(gaps.asleep > gaps.calm, 'a sleeping pet is drawn even less often');
  assert.ok(Math.abs(gaps.particles - 1000 / 30) < 0.01, 'hearts and sparks are fine at 30 too');
  assert.equal(gaps.held, 0);
  assert.ok(Math.abs(gaps.hovering - 1000 / 30) < 0.01, 'a hovering pet is still calm');
}));

test('every pet asks for water its own way, on either side, and tidies up after the drink', () => withPet(async (page) => {
  page.on('pageerror', (error) => assert.fail(error.message));
  const species = await page.evaluate(() => Object.keys(window.__water.SPECIES));
  assert.ok(species.length >= 12);
  for (const id of species) {
    await page.evaluate((s) => {
      const w = window.__water;
      window.petNative.setSpecies(s);
      window.petNative.water({ on: true, active: true, minutes: 90 });
      w.state.asleep = false; w.state.thirst = 0; w.water.drinkT = 0;
      for (let i = 0; i < 40; i++) w.update(0.05);
      w.draw();
    }, id);
    const before = await countWater(page);
    const shown = await page.evaluate((s) => {
      const w = window.__water;
      const own = w.WATER_SCENES[s];
      w.state.thirst = 1;
      for (const [x, facing] of [[40, 1], [320, -1], [180, 1]]) { w.pet.x = x; w.pet.facing = facing; w.draw(); }
      return { lines: own ? own.line.length : 0 };
    }, id);
    assert.ok(shown.lines > 0, `${id} has no water scene of its own`);
    let blue = await countWater(page) - before;
    if (blue <= 20) {
      await page.evaluate(() => { window.__water.pet.t += 1.6; window.__water.draw(); });
      blue = Math.max(blue, await countWater(page) - before);
    }
    assert.ok(blue > 20 || id === 'ironman', `${id} shows no water when thirsty`);
    const shape = await page.evaluate(() => {
      const w = window.__water;
      window.petNative.drank();
      for (let i = 0; i < 60; i++) { w.update(0.05); w.draw(); }
      return { drinkT: w.water.drinkT, squash: w.waterSquash() };
    });
    assert.deepEqual(shape, { drinkT: 0, squash: [1, 1] }, `${id} did not recover`);
  }
}));

test('Olaf melts as thirst grows and freezes back up after a drink', () => withPet(async (page) => {
  const r = await page.evaluate(() => {
    const w = window.__water;
    window.petNative.setSpecies('olaf');
    window.petNative.water({ on: true, active: true, minutes: 90 });
    const height = (thirst) => { w.state.thirst = thirst; return w.waterSquash()[1]; };
    const out = { fine: height(0.4), some: height(0.75), full: height(1) };
    w.state.asleep = true; out.asleep = w.waterSquash()[1]; w.state.asleep = false;
    w.drink(); out.justDrank = w.waterSquash()[1];
    w.water.drinkT = 0; out.after = w.waterSquash()[1];
    return out;
  });
  assert.ok(r.fine === 1 && r.some < 1 && r.full < r.some, JSON.stringify(r));
  assert.ok(Math.abs(r.justDrank - r.full) < 0.001, 'he refreezes from where he had melted to, without a jump');
  assert.ok(r.asleep === 1 && r.after === 1);
}));

test('the armoured pet says in words when to drink', () => withPet(async (page) => {
  const words = await page.evaluate(() => {
    const { water, state, draw, canvas } = window.__water;
    const ctx = canvas.getContext('2d'), fillText = ctx.fillText, drawn = [];
    ctx.fillText = function (text, ...rest) { drawn.push(text); return fillText.call(this, text, ...rest); };
    const read = (thirst, drinkT) => { state.thirst = thirst; water.drinkT = drinkT; drawn.length = 0; draw(); return drawn.join(' '); };
    window.petNative.setSpecies('ironman');
    window.petNative.water({ on: true, active: true, minutes: 90 });
    return [read(0.69, 0), read(0.72, 0), read(1, 0), read(0, 1.2)];
  });
  assert.deepEqual(words, ['', 'DRINK SOON', 'DRINK WATER', 'WATER LOGGED']);
}));
