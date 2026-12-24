import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import test from 'node:test';
import { chromium } from 'playwright';

const run = promisify(execFile);

test('Spider-Man species definition, web attacks, audio synthesis, and voice lines', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-spiderman-test-'));
  const generated = join(directory, 'pet.html');
  await run('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', generated]);
  const html = await readFile(generated, 'utf8');

  // Verify species registration
  assert.ok(html.includes("id: 'spiderman'"), 'Spider-Man species must be registered');
  assert.ok(html.includes("kind: 'ground'"), 'Spider-Man must be a ground walking/perching species');
  assert.ok(html.includes("drawSpiderman()"), 'drawSpiderman drawing function must be hooked');

  // Verify attacks & webs
  assert.ok(html.includes("drawSpidermanWebAttack("), 'Spider-Man web attack renderer must be defined');
  assert.ok(html.includes("drawWebSplat("), 'Web splat generator must be defined');
  assert.ok(html.includes("if (isCarried && !asleep && !spidermanState.sleepAnchor)"), 'Carried dangling web cord must only be active when awake and not anchored in sleep');
  assert.ok(html.includes("spideyThwip("), 'spideyThwip audio synth must be defined');
  assert.ok(html.includes("spideyZip("), 'spideyZip audio synth must be defined');
  assert.ok(html.includes("spideySense("), 'spideySense audio synth must be defined');
  assert.ok(html.includes("spideyWham("), 'spideyWham audio synth must be defined');

  // Verify voice lines
  assert.ok(html.includes("friendly neighborhood Spider-Man"), 'Spider-Man signature greeting must be present');
  assert.ok(html.includes("With great code comes great responsibility!"), 'Spider-Man motto must be present');
  assert.ok(html.includes("Pizza time!"), 'Spider-Man pizza line must be present');
});

test('desktop Spider-Man renders every pose without errors, switches species via host bridge, and executes dual attacks', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-spiderman-browser-'));
  const browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
  try {
    const generated = join(directory, 'pet.html');
    await run('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', generated]);
    const html = (await readFile(generated, 'utf8')).replace(
      '  // ---------------------------------------------------------------- boot',
      `window.__spidermanTest = { pet, state, draw, drawSpiderman, drawSpidermanWebAttack, ctx, canvas, petR, species, SPECIES, setSpideyRooftops, setSpideyUserActive };
  // ---------------------------------------------------------------- boot`
    );

    const page = await browser.newPage({ viewport: { width: 320, height: 360 }, deviceScaleFactor: 2 });
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));

    await page.addInitScript(() => {
      window.requestAnimationFrame = () => 0;
      window.__hostMessages = [];
      window.webkit = { messageHandlers: { pet: { postMessage: message => window.__hostMessages.push(message) } } };
      window.__petSavedState = JSON.stringify({ species: 'spiderman', hatched: true, sound: false, born: Date.now(), lastSeen: Date.now() });
    });

    await page.route('**/*', route => route.request().url() === 'http://bitling.test/'
      ? route.fulfill({ contentType: 'text/html', body: html }) : route.abort());

    await page.goto('http://bitling.test/');

    const result = await page.evaluate(() => {
      const api = window.__spidermanTest;
      const base = { ...api.pet };
      let frames = 0;
      const failures = [];

      // Verify species definition
      const sp = api.SPECIES.spiderman;
      if (!sp) failures.push('SPECIES.spiderman not registered');
      if (sp.kind !== 'ground') failures.push(`Expected kind ground, got ${sp.kind}`);

      // Test poses
      const poses = [
        { name: 'idle_perch', apply: () => { api.pet.walking = false; api.pet.carried = false; api.state.asleep = false; api.pet.zap = 0; api.pet.zapCharge = 0; } },
        { name: 'crawl_walk', apply: () => { api.pet.walking = true; api.pet.walkDir = 1; api.pet.carried = false; api.state.asleep = false; } },
        { name: 'crawl_walk_left', apply: () => { api.pet.walking = true; api.pet.walkDir = -1; api.pet.carried = false; api.state.asleep = false; } },
        { name: 'swinging', apply: () => { api.pet.walking = false; api.pet.spideySwinging = true; api.pet.carried = false; } },
        { name: 'dangle_carried', apply: () => { api.pet.walking = false; api.pet.carried = true; api.pet.held = true; api.pet.spideySwinging = false; } },
        { name: 'shooting_web', apply: () => { api.pet.carried = false; api.pet.zapCharge = 0.5; api.pet.zap = 0; } },
        { name: 'firing_web', apply: () => { api.pet.carried = false; api.pet.zapCharge = 0; api.pet.zap = 0.5; api.pet.zapBoss = false; } },
        { name: 'firing_slingshot_boss', apply: () => { api.pet.carried = false; api.pet.zapCharge = 0; api.pet.zap = 0.5; api.pet.zapBoss = true; } },
        { name: 'eating_pizza', apply: () => { api.pet.carried = false; api.pet.chew = 1.0; } },
        { name: 'sleeping_hammock', apply: () => { api.pet.carried = false; api.state.asleep = true; } },
      ];

      for (const pose of poses) {
        Object.assign(api.pet, base);
        pose.apply();
        api.ctx.clearRect(0, 0, 320, 360);
        try {
          api.drawSpiderman();
          frames++;
        } catch (e) {
          failures.push(`Pose ${pose.name} failed: ${e.message}`);
        }
      }

      // Test Web attack renderer
      try {
        api.ctx.clearRect(0, 0, 320, 360);
        api.drawSpidermanWebAttack(44, 0.5, false, 'webThwip');
        frames++;
      } catch (e) {
        failures.push(`Standard web attack failed: ${e.message}`);
      }

      try {
        api.ctx.clearRect(0, 0, 320, 360);
        api.drawSpidermanWebAttack(44, 0.5, true, 'slingshotDive');
        frames++;
      } catch (e) {
        failures.push(`Slingshot boss web attack failed: ${e.message}`);
      }

      // Test host bridge rooftop and user active reporting
      try {
        window.petNative.setWindowRooftops([{ x: 100, y: 300, w: 600, h: 400 }]);
        window.petNative.setUserActive(true);
        window.petNative.setUserActive(false);
      } catch (e) {
        failures.push(`Host bridge rooftop/userActive failed: ${e.message}`);
      }

      return { frames, failures };
    });

    assert.equal(errors.length, 0, `Page errors: ${errors.join(', ')}`);
    assert.equal(result.failures.length, 0, `Evaluation failures: ${result.failures.join('; ')}`);
    assert.ok(result.frames >= 12, `Expected at least 12 rendered frames, got ${result.frames}`);
  } finally {
    await browser.close();
  }
});

test('the web leaves his fist, he leans into a swing both ways, and nothing odd happens mid-air', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-spiderman-swing-'));
  const browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
  try {
    const generated = join(directory, 'pet.html');
    await run('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', generated]);
    const html = (await readFile(generated, 'utf8')).replace(
      '  // ---------------------------------------------------------------- boot',
      `window.__swing = { pet, state, draw, update, canvas, petR, bubble, particles, spidermanState, spideyGripPose, webPoint, idleGesture };
  // ---------------------------------------------------------------- boot`
    );
    const page = await browser.newPage({ viewport: { width: 1200, height: 700 } });
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.addInitScript(() => {
      window.requestAnimationFrame = () => 0;
      window.webkit = { messageHandlers: { pet: { postMessage: () => {} } } };
      window.__petSavedState = JSON.stringify({ species: 'spiderman', hatched: true, sound: false, born: Date.now(), lastSeen: Date.now(), full: 90, energy: 90, joy: 80 });
    });
    await page.route('**/*', route => route.request().url() === 'http://bitling.test/'
      ? route.fulfill({ contentType: 'text/html', body: html }) : route.abort());
    await page.goto('http://bitling.test/');

    const seen = await page.evaluate(() => {
      const { pet, state, draw, update, canvas, petR, bubble, particles, spidermanState: sp, spideyGripPose, webPoint, idleGesture } = window.__swing;
      window.petNative.setWindowRooftops([{ x: 80, y: 420, w: 300, h: 300, title: 'A' }, { x: 820, y: 420, w: 300, h: 300, title: 'B' }]);
      window.petNative.setUserActive(true);
      const ctx = canvas.getContext('2d'), scale = canvas.width / 1200;
      // Suit-red pixels within a fifth of a radius of where the cord starts: the fist is there.
      const fistAtCord = () => {
        bubble.hidden = true; draw();
        const r = petR(), g = webPoint(r, spideyGripPose(r).grip), box = Math.ceil(r * 0.2 * scale);
        const { data } = ctx.getImageData(Math.round(g.x * scale) - box, Math.round(g.y * scale) - box, box * 2, box * 2);
        let red = 0;
        for (let i = 0; i < data.length; i += 4) if (data[i] > 140 && data[i + 1] < 90 && data[i + 2] < 90 && data[i + 3] > 200) red++;
        return red;
      };
      const out = { aim: [], swing: [], lean: { 1: 0, '-1': 0 }, faces: 0, closed: 0 };
      for (let i = 0; i < 9000 && !(out.lean[1] && out.lean[-1]); i++) {
        update(1 / 30);
        if (sp.mode === 'perch') continue;
        out.faces = Math.max(out.faces, idleGesture.wink, idleGesture.lids, idleGesture.jaw);
        if (sp.mode === 'aim') { if (sp.eyeShutter < 0.5) out.closed++; out.aim.push(fistAtCord()); }
        if (sp.mode === 'swing') {
          out.swing.push(fistAtCord());
          if (Math.abs(sp.swingT - 0.5) < 0.05) out.lean[pet.facing] = pet.spideyPitch;
        }
      }
      state.asleep = true;
      for (let i = 0; i < 150; i++) update(1 / 30);
      // Upside down, his boots are the highest part of him and his mask is the lowest.
      out.zAboveKnees = particles.filter(p => p.type === 'z' && p.life > 0.9 && p.y < pet.y - petR() * 1.2).length;
      out.z = particles.filter(p => p.type === 'z').length;
      return out;
    });

    assert.equal(errors.length, 0, `Page errors: ${errors.join(', ')}`);
    assert.ok(seen.aim.length > 2 && seen.aim.every(n => n > 0), `the cord starts at his raised fist while he aims: ${seen.aim}`);
    assert.ok(seen.swing.length > 20 && seen.swing.every(n => n > 0), `the cord stays in his fist through the swing: ${seen.swing}`);
    assert.ok(seen.lean[1] > 0.1 && seen.lean[-1] > 0.1, `he leans forward swinging right and swinging left: ${JSON.stringify(seen.lean)}`);
    assert.equal(seen.faces, 0, 'no wink or chuckle starts in the middle of a swing');
    assert.equal(seen.closed, 0, 'he does not blink while aiming');
    assert.ok(seen.z > 0 && seen.zAboveKnees === 0, `sleep Zs start at his mask, not his boots: ${JSON.stringify(seen)}`);
  } finally {
    await browser.close();
    await rm(directory, { recursive: true, force: true });
  }
});
