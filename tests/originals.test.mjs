import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { access, mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import test from 'node:test';
import { chromium } from 'playwright';
const run = promisify(execFile);

test('code-drawn companions cycle through distinct idle poses without sprites or gameplay changes', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'bitling-reactions-'));
  const browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
  try {
    const generated = join(dir, 'pet.html');
    await run('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', generated]);
    const anchor = '  // ---------------------------------------------------------------- boot';
    const html = (await readFile(generated, 'utf8')).replace(anchor,
      'window.inspectIdle = { state, pet, ctx, canvas, species, bubble, idleGesture, updateIdleGesture };\n' + anchor);
    const page = await browser.newPage({ viewport: { width: 420, height: 420 }, reducedMotion: 'no-preference' });
    await page.addInitScript(() => {
      window.requestAnimationFrame = () => 0;
      window.webkit = { messageHandlers: { pet: { postMessage() {} } } };
    });
    await page.route('**/*', route => route.request().url() === 'http://pet.test/'
      ? route.fulfill({ contentType: 'text/html', body: html }) : route.abort());
    await page.goto('http://pet.test/');
    for (const id of ['robot', ...Object.keys(SHOTS)]) {
      const report = await page.evaluate(id => {
        window.petNative.setSpecies(id);
        const { state, pet, ctx, canvas, species, bubble, idleGesture, updateIdleGesture } = window.inspectIdle;
        Object.assign(state, { hatched: true, asleep: false, energy: 95, joy: 95 });
        Object.assign(pet, { x: 210, y: 350, t: 1, happy: 0, walking: false, wave: 0, surprise: 0 });
        bubble.hidden = true;
        const images = ctx.drawImage;
        // A pet may copy its own WebGL render into the page; what stays banned is image files.
        ctx.drawImage = function (source, ...rest) { if (!(source instanceof HTMLCanvasElement)) throw Error('Unexpected bitmap for ' + id); return images.call(this, source, ...rest); };
        const seen = [], frames = new Set();
        let last = null;
        for (let i = 0; i < 2400 && seen.length < 6; i++) {
          updateIdleGesture(1 / 30);
          const face = idleGesture.idleFace;
          if (!face || face === last || idleGesture.idleT > face.duration * 0.55) continue;
          last = face;
          seen.push(face.name);
          ctx.clearRect(0, 0, canvas.width, canvas.height);
          species().draw();
          frames.add(canvas.toDataURL());
        }
        ctx.drawImage = images;
        pet.working = true;
        updateIdleGesture(1 / 30);
        pet.working = false;
        return { seen, frames: frames.size, interrupted: idleGesture.idleFace === null, happy: pet.happy };
      }, id);
      assert.equal(new Set(report.seen.slice(0, 5)).size, 5, id);
      assert.equal(report.seen.length, 6, id);
      assert.ok(report.frames >= 4 && report.interrupted && report.happy === 0, JSON.stringify({ id, ...report }));
    }
  } finally {
    await browser.close();
    await rm(dir, { recursive: true, force: true });
  }
});

const SHOTS = { fizz: 'electroball', tock: 'gear', bramble: 'seedpod', cinder: 'ember', marrow: 'bubble', pip: 'dart', tarn: 'thunderring', koji: 'windpalm', rivet: 'hotbolt', skein: 'ribbon', moth: 'paperstar', dash: 'volley', kappa: 'bubble', wukong: 'staffjab', tanuki: 'seedpod', kitsune: 'ember', tengu: 'windpalm', kasa: 'ribbon' };

test('each original pet is registered everywhere a pet has to be', async () => {
  const [page, panel, site, swift] = await Promise.all(['apps/macos/web/bitling.html', 'apps/macos/web/panel.html', 'apps/web/data/pets.ts', 'apps/macos/Sources/Overlay.swift'].map((f) => readFile(f, 'utf8')));
  const roster = page.slice(page.indexOf('const PET_ROSTER'), page.indexOf('function updateSpecialBtn'));
  const balloons = page.slice(page.indexOf('const BALLOONS'), page.indexOf('let balloonKey'));
  const host = swift.match(/enum PetShot: String \{\s*case ([^\n]+)/)[1].split(', ');
  for (const [id, style] of Object.entries(SHOTS)) {
    assert.ok(roster.includes(`id: '${id}'`), `${id} is in the picker`);
    assert.ok(balloons.includes(`${id}: [`), `${id} has its own speech bubble`);
    assert.ok(panel.includes(`    ${id}: 'data:image/png`), `${id} has panel art`);
    assert.ok(site.includes(`id: "${id}"`), `${id} is on the website`);
    assert.ok(host.includes(style) || swift.includes(`b.style == "${style}"`), `the Mac host draws "${style}"`);
    for (const dir of ['apps/macos/Resources', 'apps/macos/web', 'apps/web/public']) await access(`${dir}/avatars/${id}.png`);
  }
});

test('each original pet stays inside its window in every pose, aims its shot from its body, and uses no images', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-originals-'));
  const browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
  try {
    const generated = join(directory, 'pet.html');
    await run('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', generated]);
    const html = (await readFile(generated, 'utf8')).replace('  // ---------------------------------------------------------------- boot',
      `window.__o = { ORIGINAL_ACTIONS, ACT_SECONDS, originalAct, pet, state, update, draw, canvas, ctx, species, petR, petHalfWidth, eyePoints, bubble, line, particles };
  // ---------------------------------------------------------------- boot`);
    for (const [id, style] of Object.entries(SHOTS)) {
      const page = await browser.newPage({ viewport: { width: 420, height: 420 } });
      const errors = [];
      page.on('pageerror', (error) => errors.push(error.message));
      await page.addInitScript((species) => {
        window.requestAnimationFrame = () => 0;
        window.webkit = { messageHandlers: { pet: { postMessage: () => {} } } };
        window.__petSavedState = JSON.stringify({ species, hatched: true, sound: false, born: Date.now(), lastSeen: Date.now(), full: 90, energy: 90, joy: 80 });
      }, id);
      await page.route('**/*', (route) => (route.request().url() === 'http://pet.test/' ? route.fulfill({ contentType: 'text/html', body: html }) : route.abort()));
      await page.goto('http://pet.test/');
      const result = await page.evaluate(() => {
        const o = window.__o, { pet, state, canvas, ctx } = o, scale = canvas.width / innerWidth;
        for (let i = 0; i < 20; i++) o.update(0.05);
        o.bubble.hidden = true;
        o.particles.length = 0; // the sparks from growing up are not part of the body
        let images = 0;
        const drawImage = ctx.drawImage;
        ctx.drawImage = function (...args) { if (!(args[0] instanceof HTMLCanvasElement)) images++; return drawImage.apply(this, args); };
        const extent = () => {
          o.draw();
          const { data } = ctx.getImageData(0, 0, canvas.width, canvas.height);
          let lo = canvas.width, hi = -1, top = canvas.height;
          for (let i = 3; i < data.length; i += 4) if (data[i] > 60) { const p = i >> 2, x = p % canvas.width; lo = Math.min(lo, x); hi = Math.max(hi, x); top = Math.min(top, (p / canvas.width) | 0); }
          return { lo: lo / scale, hi: hi / scale, top: top / scale };
        };
        const base = { asleep: false, walking: false, held: false, happy: 0, zap: 0, zapCharge: 0, thirst: 0 };
        const poses = { idle: {}, asleep: { asleep: true }, walking: { walking: true }, held: { held: true }, happy: { happy: 1 }, charging: { zapCharge: 0.05 }, firing: { zap: 0.2 }, thirsty: { thirst: 1 } };
        const wide = {}, muzzles = [];
        window.petNative.water({ on: false, active: true, minutes: 90 });
        for (const [name, changes] of Object.entries(poses)) {
          const p = { ...base, ...changes };
          state.asleep = p.asleep; state.thirst = p.thirst;
          Object.assign(pet, { walking: p.walking, held: p.held, happy: p.happy, zap: p.zap, zapCharge: p.zapCharge, zapFull: 0.4, zapLocal: false, blink: 0 });
          let worst = 0;
          for (const facing of [1, -1]) for (let i = 0; i < 12; i++) {
            pet.facing = facing; pet.t += 0.21; pet.stride = i * 0.55; pet.zapX = pet.x + facing * 150; pet.zapY = pet.y + (i % 3 - 1) * 60;
            const e = extent();
            worst = Math.max(worst, pet.x - e.lo, e.hi - pet.x);
            if (p.zapCharge || p.zap) {
              const [m] = o.eyePoints();
              if (state.species === 'kasa') {
                // Sample the tongue before the lash is drawn. A target-dependent offset can
                // still be inside the canopy while missing the tongue entirely.
                const pixels = ctx.getImageData(Math.round(m.x * scale) - 2, Math.round(m.y * scale) - 2, 5, 5).data;
                let touchesTongue = false;
                for (let j = 0; j < pixels.length; j += 4) {
                  if (pixels[j] > 210 && pixels[j + 1] < 155 && pixels[j + 2] > 115 && pixels[j + 3] > 200) touchesTongue = true;
                }
                if (!touchesTongue) throw new Error('Kasa lash misses the tongue at ' + pet.zapY + ' facing ' + facing);
              }
              muzzles.push([m.x, m.y].every(Number.isFinite) && m.x > e.lo - 16 && m.x < e.hi + 16 && m.y > e.top - 16 && m.y < pet.y + 8 && (m.x - pet.x) * facing > 0);
            }
          }
          wide[name] = worst;
        }
        Object.assign(pet, { zap: 0, zapCharge: 0, happy: 0 }); state.thirst = 0;
        if (state.species === 'wukong') {
          const actions = o.ORIGINAL_ACTIONS.wukong;
          for (const kind of ['twirl', 'grow', 'clones', 'laugh']) {
            if (!actions.includes(kind)) throw new Error('Missing Wukong action ' + kind);
            const dur = o.ACT_SECONDS[kind];
            if (!(dur >= 1.5 && dur <= 2.5)) throw new RangeError('Invalid Wukong duration for ' + kind);
            Object.assign(o.originalAct, { pet: 'wukong', kind, dur });
            wide[kind] = 0;
            for (const facing of [-1, 1]) for (let i = 1; i < 20; i++) {
              pet.facing = facing;
              o.originalAct.t = dur * i / 20;
              const e = extent();
              wide[kind] = Math.max(wide[kind], pet.x - e.lo, e.hi - pet.x);
              if (pet.y - e.top > o.species().reach() * o.petR() + 2) throw new RangeError(kind + ' exceeds reach');
            }
          }
          o.originalAct.kind = '';
        }
        const began = performance.now();
        for (let i = 0; i < 200; i++) { pet.t += 0.03; o.draw(); }
        ctx.getImageData(0, 0, 1, 1);
        const spec = o.species();
        return { half: o.petHalfWidth(), wide, muzzles, images, ms: (performance.now() - began) / 200, small: spec.attack.resolve(false), boss: spec.attack.resolve(true), hello: o.line('hello') };
      });
      assert.deepEqual(errors, [], `${id} draws without errors`);
      assert.equal(result.images, 0, `${id} is drawn in code, not from images`);
      const over = Object.entries(result.wide).filter(([, reach]) => reach > result.half + 2).map(([pose, reach]) => `${pose} ${reach.toFixed(1)}px`);
      assert.deepEqual(over, [], `${id} declares ${result.half.toFixed(1)}px to each side`);
      assert.ok(result.muzzles.length && result.muzzles.every(Boolean), `${id} fires from its own body, on the side it faces`);
      assert.equal(result.small.style, style);
      assert.ok(result.boss.charge > result.small.charge, `${id} winds up longer for a boss`);
      assert.ok(result.hello, `${id} has a voice`);
      assert.ok(result.ms < 4, `${id} takes ${result.ms.toFixed(2)}ms a frame`);
      console.log(`# ${id}: ${result.ms.toFixed(2)}ms a frame, half ${result.half.toFixed(0)}, widest ${Object.entries(result.wide).map(([k, v]) => `${k} ${v.toFixed(0)}`).join(', ')}`);
      await page.close();
    }
  } finally { await browser.close(); await rm(directory, { recursive: true, force: true }); }
});
