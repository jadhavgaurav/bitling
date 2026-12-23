import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import test from 'node:test';
import { chromium } from 'playwright';
const run = promisify(execFile);

test('each species has a distinct petting reaction profile and visual state', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-petting-'));
  const browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
  try {
    const generated = join(directory, 'pet.html');
    await run('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', generated]);
    const html = (await readFile(generated, 'utf8')).replace('  // ---------------------------------------------------------------- boot',
      `window.__petting = { pet, state, petTap, update, SPECIES, PETTING, particles, pointer, water, drawPet, ctx, canvas, bubble, petR, species, stageOf, endPointer };
  // ---------------------------------------------------------------- boot`);
    const page = await browser.newPage({ viewport: { width: 360, height: 400 } });
    await page.addInitScript(() => {
      window.requestAnimationFrame = () => 0;
      window.webkit = { messageHandlers: { pet: { postMessage: () => {} } } };
      window.__petSavedState = JSON.stringify({ species: 'robot', hatched: true, sound: false, born: Date.now(), lastSeen: Date.now(), full: 90, energy: 90, joy: 90 });
    });
    await page.route('**/*', route => route.request().url() === 'http://pet.test/'
      ? route.fulfill({ contentType: 'text/html', body: html }) : route.abort());
    await page.goto('http://pet.test/');
    const reactions = await page.evaluate(() => {
      const { pet, state, petTap, update, SPECIES } = window.__petting;
      const output = {};
      for (const id of Object.keys(SPECIES)) {
        state.species = id; pet.reaction = ''; pet.reactionT = 0; pet.happy = 0; pet.surprise = 0; pet.tilt = 0; pet.knee = 0;
        petTap();
        output[id] = { reaction: pet.reaction, duration: pet.reactionT, happy: pet.happy, surprise: pet.surprise, tilt: pet.tilt, knee: pet.knee };
        update(0.2);
      }
      return output;
    });
    const distinctIds = Object.keys(reactions).slice();
    const names = distinctIds.map(id => reactions[id].reaction);
    assert.equal(new Set(names).size, distinctIds.length, 'every reaction must be distinct');
    const checks = await page.evaluate(() => {
      const { pet, state, petTap, SPECIES, PETTING, particles, pointer, water, drawPet, ctx, canvas, bubble, petR, species, stageOf, endPointer, update } = window.__petting;
      const problems = [], pictures = new Map(), widths = {};
      bubble.hidden = true;
      const rest = () => { Object.assign(pet, { reaction: '', reactionT: 0, pressing: false, zap: 0, zapCharge: 0, walking: false, petPower: 1 }); pointer.over = false; state.asleep = false; state.thirst = 0; };
      const rub = (from, to, steps, passes) => {
        for (let i = 0; i < passes; i++) for (let k = 0; k <= steps; k++) {
          const f = k / steps, x = i % 2 ? to + (from - to) * f : from + (to - from) * f;
          Object.assign(pointer, { over: true, x: pet.x + x * petR(), y: pet.y - petR() * 0.8, lastT: pet.t });
          update(0.02);
        }
      };
      for (const id of Object.keys(SPECIES)) {
        if (!PETTING[id]) { problems.push(`${id} has no petting reaction`); continue; }
        window.petNative.setSpecies(id); rest(); particles.length = 0;
        const top = species().reach(stageOf(state)) * petR(), [lo, hi] = PETTING[id].spot;
        const press = (h) => { rest(); Object.assign(pet, { pressing: true, pressX: pet.x, pressY: pet.y - top * h }); endPointer(); return pet.petPower; };
        if (press((lo + hi) / 2) <= 1) problems.push(`${id} ignores its favourite spot`);
        if (press(lo - 0.2) !== 1) problems.push(`${id} treats everywhere as its favourite spot`);
        if (particles.some((p) => p.type === 'heart')) problems.push(`${id} still throws hearts`);
        const [x, y, lean, sx, sy] = PETTING[id].move(1, 1);
        for (const start of [PETTING[id].move(0, 1), [x, y, lean, sx, sy]]) if (Math.hypot(start[0], start[1], start[2], start[3] - 1, start[4] - 1) > 0.02) problems.push(`${id} jumps at the ends of its reaction`);
        // Only the effect: the body is blanked, so matching effects cannot hide behind the art.
        const draw = SPECIES[id].draw; SPECIES[id].draw = () => {};
        rest(); Object.assign(pet, { reaction: PETTING[id].name, reactionT: 0.8, petPower: 1.5 });
        ctx.clearRect(0, 0, canvas.width, canvas.height); drawPet();
        const { data } = ctx.getImageData(0, 0, canvas.width, canvas.height);
        let hash = 0, painted = 0;
        for (let i = 3; i < data.length; i += 4) if (data[i] > 40) { painted++; hash = Math.imul(hash ^ (i + data[i - 3]), 16777619); }
        SPECIES[id].draw = draw;
        if (painted < 60) problems.push(`${id} shows no effect (${painted} pixels)`);
        if (pictures.has(hash)) problems.push(`${id} looks the same as ${pictures.get(hash)}`);
        pictures.set(hash, id);
      }
      window.petNative.setSpecies('robot'); rest();
      rub(-3, 3, 12, 1);
      if (pet.reactionT > 0) problems.push('a cursor passing over must not count as stroking');
      rest(); rub(-0.6, 0.6, 5, 6);
      if (pet.reaction !== 'nod' || pet.petPower <= 1) problems.push('rubbing back and forth must stroke the pet');
      rest(); water.on = true; state.thirst = 1; 
      rub(-0.6, 0.6, 5, 6);
      if (state.thirst < 0.9 || water.drinkT > 0) problems.push('stroking a thirsty pet must not log a drink');
      rest(); water.on = false; state.asleep = true; rub(-0.6, 0.6, 5, 6);
      if (pet.reactionT > 0) problems.push('stroking must not disturb a sleeping pet');
      return problems;
    });
    assert.deepEqual(checks, []);
    for (const [id, reaction] of Object.entries(reactions)) {
      assert.ok(reaction.duration > 0, `${id} reaction must have a duration`);
      assert.ok(reaction.happy > 0 || reaction.surprise > 0 || reaction.tilt !== 0 || reaction.knee !== 0, `${id} needs visible feedback`);
    }
  } finally { await browser.close(); await rm(directory, { recursive: true, force: true }); }
});
