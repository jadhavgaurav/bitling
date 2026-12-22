import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import test from 'node:test';
import { chromium } from 'playwright';

const run = promisify(execFile);

function extractQuotedSet(source, marker) {
  const idx = source.indexOf(marker);
  assert.ok(idx >= 0, `Could not find ${marker}`);
  const braceStart = source.indexOf('{', idx);
  const parenStart = source.indexOf('(', idx);
  const start = marker.includes('Set([') ? parenStart : braceStart;
  const endChar = marker.includes('Set([') ? ')' : '}';
  const end = source.indexOf(endChar, start);
  assert.ok(start >= 0 && end > start, `Could not parse list for ${marker}`);
  return [...source.slice(start, end).matchAll(/"([^"]+)"/g)].map((m) => m[1]).sort();
}

test('Olaf species registration, macOS/Windows parity, audio synthesis, and panel controls', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-olaf-static-'));
  try {
    const generated = join(directory, 'pet.html');
    await run('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', generated]);
    const [html, panel, swift, winCtrl, winSnap, winPet] = await Promise.all([
      readFile(generated, 'utf8'),
      readFile('apps/macos/web/panel.html', 'utf8'),
      readFile('apps/macos/Sources/main.swift', 'utf8'),
      readFile('apps/windows/Bitling.Windows/AppController.cs', 'utf8'),
      readFile('apps/windows/Bitling.Windows/Models/PetSnapshot.cs', 'utf8'),
      readFile('apps/windows/Bitling.Windows/Windows/PetWindow.xaml.cs', 'utf8'),
    ]);

    assert.ok(html.includes("id: 'olaf'"), 'Olaf species must be registered');
    assert.ok(html.includes("name: 'Olaf'"), 'Olaf display name must be set');
    assert.ok(html.includes("drawOlaf()"), 'drawOlaf must be wired');
    assert.ok(html.includes("drawOlafSnowOverlay()"), 'Snow overlay must be wired');
    assert.ok(html.includes("state.hatched && state.species === 'olaf' && typeof olafHit === 'function'"), 'Desktop hover must guard hatched + olafHit');
    assert.ok(html.includes("getOlafScale()"), 'Desktop resize must keep Olaf properly scaled');
    assert.ok(html.includes("olafChime(") && html.includes("olafSneeze(") && html.includes("olafBlizzard("), 'Olaf audio synths must be present');
    assert.ok(html.includes("I like warm hugs!"), 'Classic Olaf voice line must be present');

    assert.ok(panel.includes('id="olafControls" hidden'), 'Panel olafControls must be enabled on both macOS and Windows');
    assert.ok(panel.includes('role="group" aria-label="Christmas &amp; Outfit"'), 'Panel toggle group must have accessibility role and label');
    assert.ok(panel.includes("olaf: 'data:image/png;base64,"), 'Panel PET_ART must include Olaf avatar');
    assert.ok(panel.includes("['olaf', 'olaf']"), 'Panel renderSpecies must handle olaf');
    assert.ok(panel.includes('aria-pressed="true" id="olafToggleOutfit"'), 'Panel outfit toggle must default pressed');

    assert.ok(swift.includes('snap.species == "olaf"'), 'macOS host must enable desktop stage for Olaf');
    assert.ok(swift.includes('action.hasPrefix("olaf:")'), 'macOS host must handle olaf:* actions');
    assert.ok(swift.includes('"olaf": snapshot.olaf'), 'macOS panel payload must include Olaf snapshot');
    assert.ok(swift.includes('window.ignoresMouseEvents = false'), 'Exiting desktop stage must reset ignoresMouseEvents');

    assert.ok(winSnap.includes('public JsonObject Olaf'), 'Windows PetSnapshot must expose Olaf');
    assert.ok(winCtrl.includes('["olaf"] = snapshot.Olaf.DeepClone()'), 'Windows panel payload must include Olaf snapshot');
    assert.ok(winCtrl.includes('DispatchOlafAction'), 'Windows AppController must dispatch olaf:* actions');
    assert.ok(winPet.includes('public void OlafSetting(') && winPet.includes('public void OlafAction('), 'Windows PetWindow must forward Olaf calls');

    // Verify exact allow-list parity between macOS Swift and Windows C#
    const swiftActions = extractQuotedSet(swift, 'let allowedActions = Set([');
    const winActions = extractQuotedSet(winCtrl, 'var allowedActions = new HashSet<string>');
    assert.deepEqual(winActions, swiftActions, 'macOS and Windows allowedActions must match identically');

    const swiftSettings = extractQuotedSet(swift, 'let allowedSettings = Set([');
    const winSettings = extractQuotedSet(winCtrl, 'var allowedSettings = new HashSet<string>');
    assert.deepEqual(winSettings, swiftSettings, 'macOS and Windows allowedSettings must match identically');
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});

async function withOlafPage(check, reducedMotion = 'no-preference') {
  const directory = await mkdtemp(join(tmpdir(), 'bitling-olaf-browser-'));
  const browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
  try {
    const generated = join(directory, 'pet.html');
    await run('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', generated]);
    const rawHtml = await readFile(generated, 'utf8');
    const anchor = '  // ---------------------------------------------------------------- boot';
    assert.equal(rawHtml.split(anchor).length - 1, 1, 'Expected boot anchor exactly once');
    const html = rawHtml.replace(
      anchor,
      `window.__olafTest = { pet, state, draw, update, olafState, olafHit, olafBugPos, throwOlafSnowball, triggerOlafAction, setOlafSetting, getOlafSnapshot, resetOlafState, bugs, releaseBugs, SPECIES, shenron, ctx, canvas, petR, drawOlaf, updateOlaf, bubble, pointer, frameGapMs, snack, drop };
  // ---------------------------------------------------------------- boot`
    );

    const page = await browser.newPage({ viewport: { width: 1280, height: 800 }, deviceScaleFactor: 1, reducedMotion });
    const errors = [];
    page.on('pageerror', (err) => errors.push(err.message));

    await page.addInitScript(() => {
      window.requestAnimationFrame = () => 0;
      window.__hostMessages = [];
      window.webkit = { messageHandlers: { pet: { postMessage: (m) => window.__hostMessages.push(m) } } };
      window.__petSavedState = JSON.stringify({
        v: 1, name: 'Olaf', species: 'olaf', hatched: true, sound: false, asleep: false,
        born: Date.now() - 86400000, lastSeen: Date.now(),
        full: 90, energy: 90, joy: 90, care: 40,
      });
    });

    await page.route('**/*', (route) => (
      route.request().url() === 'http://bitling.test/'
        ? route.fulfill({ contentType: 'text/html', body: html })
        : route.abort()
    ));

    await page.goto('http://bitling.test/');
    await check(page);
    assert.deepEqual(errors, [], `Page errors: ${errors.join('; ')}`);
  } finally {
    await browser.close();
    await rm(directory, { recursive: true, force: true });
  }
}

test('Olaf shows distinct facial reactions at the same scale and gaze', async () => {
  await withOlafPage(async (page) => {
    const faces = await page.evaluate(() => {
      const { pet, state, ctx, olafState, resetOlafState, updateOlaf, drawOlaf, petR, bubble, pointer } = window.__olafTest;
      state.olafSettings.christmasOutfit = 0;
      const sample = (changes = {}, timers = {}, options = {}) => {
        resetOlafState();
        Object.assign(pet, { x: 600, y: 500, t: 0, facing: 1, sq: 0, tilt: 0, happy: 0, surprise: 0,
          screenT: 0, screenTint: '', working: false, deploying: false, yawn: 0, chew: 0, ...changes });
        Object.assign(olafState, { blinkT: 4, blinking: 0, ...timers });
        state.asleep = !!options.asleep;
        state.joy = options.joy ?? 90;
        state.energy = options.energy ?? 90;
        pointer.over = !!options.cursor;
        pointer.x = pet.x + petR() * 5;
        pointer.y = pet.y - petR() * 2;
        pointer.lastT = 0;
        bubble.hidden = !options.talk;
        for (let i = 0; i < 15; i++) updateOlaf(1 / 60);
        // Freeze movement and sample just the facial features, away from arms and effects.
        olafState.lookX = 0;
        olafState.lookY = 0;
        pet.t = 0;
        ctx.save();
        ctx.clearRect(0, 0, 320, 400);
        ctx.translate(160, 350);
        ctx.scale(100 / petR(), 100 / petR());
        ctx.translate(-pet.x, -pet.y);
        drawOlaf();
        ctx.restore();
        const dark = (y, height, x = 122, width = 76) => {
          const { data } = ctx.getImageData(x, y, width, height);
          let count = 0;
          for (let i = 0; i < data.length; i += 4) {
            if (data[i] < 112 && data[i + 1] < 130 && data[i + 3] > 160) count++;
          }
          return count;
        };
        // At this scale the exposed enamel sits below the smile, surrounded by shaded snow.
        const tooth = ctx.getImageData(147, 177, 26, 11).data;
        let enamel = 0, leftEnamel = 0;
        for (let i = 0; i < tooth.length; i += 4) {
          if (tooth[i] >= 248 && tooth[i + 1] >= 249 && tooth[i + 2] >= 249 && tooth[i + 3] > 240) {
            enamel++;
            if ((i / 4) % 26 < 13) leftEnamel++;
          }
        }
        const { lift, slope, skew } = olafState.face;
        return {
          eyes: dark(124, 22), leftEye: dark(124, 22, 122, 38), mouth: dark(166, 48),
          lowCorner: lift - Math.abs(skew), slope, enamel, leftEnamel,
        };
      };
      return {
        smile: sample(), happy: sample({ happy: 1 }), laugh: sample({}, { danceT: 1 }),
        hug: sample({}, { hugT: 1 }), wink: sample({}, { winkT: 0.45 }),
        startled: sample({ surprise: 1 }), focused: sample({ working: true }),
        hopeful: sample({}, {}, { joy: 10 }), encouraging: sample({ screenTint: 'error', screenT: 1 }),
        deploying: sample({ deploying: true }),
        curious: sample({}, {}, { cursor: true }), sleep: sample({}, { hugT: 1 }, { asleep: true }),
        sleepy: sample({}, {}, { energy: 15 }), mirrored: sample({ facing: -1 }),
        blinking: sample({}, { blinkT: 0.18 }), summer: sample({}, { summerT: 2 }),
        speaking: sample({ t: 0.1 }, {}, { talk: true }), chewing: sample({ chew: 0.5 }), yawn: sample({ yawn: 0.6 }),
      };
    });
    const { smile, happy, hug, wink, sleep, speaking, chewing, yawn, startled } = faces;
    for (const name of ['smile', 'happy', 'focused', 'deploying', 'curious', 'hopeful', 'encouraging', 'sleepy', 'speaking']) {
      const face = faces[name];
      assert.ok(face.lowCorner >= 0.05 && face.slope >= 0, `${name} should have lifted smile corners and friendly brows`);
      assert.ok(face.enamel > 30, `${name} should show a tooth under the lip, got ${face.enamel} bright pixels`);
    }
    for (const pose of [smile, faces.mirrored, happy, faces.focused, faces.blinking]) {
      const leftShare = pose.leftEye / pose.eyes;
      assert.ok(leftShare > 0.42 && leftShare < 0.58, 'Both eyes should face the viewer ' + JSON.stringify(pose));
      assert.ok(pose.leftEnamel > 15 && pose.enamel - pose.leftEnamel > 15, 'The tooth should straddle the center of the face');
    }
    assert.ok(smile.mouth < 150 && happy.mouth > 500, JSON.stringify(faces));
    assert.ok(faces.laugh.mouth > happy.mouth && faces.laugh.eyes < happy.eyes);
    assert.ok(hug.eyes < smile.eyes * 0.72 && wink.eyes < smile.eyes * 0.9);
    assert.ok(faces.focused.eyes > smile.eyes * 0.8 && faces.curious.mouth < happy.mouth);
    assert.ok(sleep.eyes < smile.eyes * 0.7 && sleep.mouth < 150 && sleep.enamel > 30);
    assert.ok(speaking.mouth > smile.mouth + 100 && chewing.enamel > 30);
    assert.ok(yawn.mouth > sleep.mouth + 100 && startled.mouth < happy.mouth);
    assert.ok(faces.sleepy.eyes < smile.eyes * 0.85 && faces.blinking.eyes < smile.eyes * 0.7);
    assert.ok(faces.summer.eyes > smile.eyes * 1.5, 'Sunglasses cover both eyes');
    assert.ok(Math.abs(faces.mirrored.mouth - smile.mouth) < 30);
  });
});

test('Olaf varies his idle smiles and yields immediately to speech, work and sleep', async () => {
  await withOlafPage(async (page) => {
    const result = await page.evaluate(() => {
      const { pet, state, olafState: o, resetOlafState, updateOlaf, bubble, pointer } = window.__olafTest;
      Object.assign(pet, { x: 600, y: 500, t: 0, working: false, deploying: false, wave: 0, happy: 0 });
      state.asleep = false;
      state.olafSettings.sprinkleRate = 0;
      pointer.over = false;
      bubble.hidden = true;
      const step = () => {
        pet.t += 1 / 30;
        updateOlaf(1 / 30);
        return o.expression;
      };
      const observe = (energy, seed) => {
        state.energy = energy;
        const baseline = energy < 25 ? 'sleepy' : 'smile';
        const names = [], pauses = [], durations = [];
        let active = 0, rest = 0;
        const random = Math.random;
        try {
          Math.random = () => {
            seed = (Math.imul(1664525, seed) + 1013904223) >>> 0;
            return seed / 4294967296;
          };
          resetOlafState();
          for (let i = 0; i < 90 * 30 && durations.length < 10; i++) {
            const name = step();
            if (name === baseline) {
              if (active > 0) durations.push(active);
              active = 0;
              rest++;
            } else {
              if (!active) {
                names.push(name);
                pauses.push(rest);
              }
              active++;
              rest = 0;
            }
          }
        } finally {
          Math.random = random;
        }
        return { names, pauses, durations, action: o.activeAction, silent: bubble.hidden };
      };
      const awake = observe(90, 123);
      const tired = observe(0, 456);
      state.energy = 90;
      resetOlafState();
      const interruptions = [];
      for (const key of ['speech', 'work', 'sleep', 'reset']) {
        for (let i = 0; i < 240 && o.expression === 'smile'; i++) step();
        const before = o.expression;
        bubble.hidden = key !== 'speech';
        pet.working = key === 'work';
        state.asleep = key === 'sleep';
        if (key === 'reset') resetOlafState();
        const during = step();
        bubble.hidden = true;
        pet.working = false;
        state.asleep = false;
        interruptions.push({ before, during, after: step() });
      }
      return { awake, tired, interruptions };
    });
    const choices = ['curious', 'happy', 'hug', 'laugh', 'wink'];
    for (const sequence of [result.awake, result.tired]) {
      const { names, durations, pauses } = sequence;
      assert.equal(names.length, 10, 'Expect regular spontaneous smiles while awake');
      assert.deepEqual(names.slice(0, 5).sort(), choices);
      assert.deepEqual(names.slice(5).sort(), choices);
      assert.ok(names.every((name, i) => name !== names[i - 1]));
      assert.ok(durations.every((frames) => frames >= 15 && frames <= 60));
      assert.ok(pauses.every((frames) => frames >= 30 && frames <= 210));
      assert.ok(new Set(pauses).size > 2);
      assert.equal(sequence.action, 'idle');
      assert.ok(sequence.silent);
    }
    assert.notDeepEqual(result.awake.names, result.tired.names);
    assert.ok(result.interruptions.every(({ before, after }) => choices.includes(before) && after === 'smile'));
    assert.deepEqual(result.interruptions.map(({ during }) => during), ['smile', 'focused', 'sleep', 'smile']);
  });
});

test('Olaf respects reduced motion during quiet time', async () => {
  await withOlafPage(async (page) => {
    const expressions = await page.evaluate(() => {
      const { olafState, updateOlaf, bubble, pet } = window.__olafTest;
      bubble.hidden = true;
      const seen = new Set();
      for (let frame = 0; frame < 360; frame++) {
        pet.t += 1 / 30;
        updateOlaf(1 / 30);
        seen.add(olafState.expression);
      }
      return [...seen];
    });
    assert.deepEqual(expressions, ['smile']);
  }, 'reduce');
});

test('Olaf hit testing and the sneeze burst follow the painted face', async () => {
  await withOlafPage(async (page) => {
    const result = await page.evaluate(() => {
      const { pet, state, ctx, canvas, olafState, resetOlafState, olafHit, updateOlaf, drawOlaf, petR } = window.__olafTest;
      state.olafSettings.christmasOutfit = 0;
      state.olafSettings.sprinkleRate = 0;
      const r = petR();
      Object.assign(pet, { x: 600, y: 500, t: 0, facing: 1, tilt: 0.42, sq: 0 });
      resetOlafState();
      Object.assign(olafState, { headOffY: -r, headRot: 0.23 });
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      drawOlaf();
      // Find the carrot in the rendered, tilted head rather than repeating the pose math.
      const { data, width } = ctx.getImageData(550, 330, 180, 120);
      let painted = 0, hits = 0;
      for (let i = 0; i < data.length; i += 4) {
        if (data[i] < 180 || data[i + 1] >= 160 || data[i + 2] > 65 || data[i + 3] < 180) continue;
        painted++;
        if (olafHit(550 + (i / 4) % width, 330 + Math.floor(i / 4 / width))) hits++;
      }

      resetOlafState();
      pet.tilt = 0;
      olafState.sneezeT = 1.16;
      // Center the random scatter to measure the exact origin at the release frame.
      const random = Math.random;
      try {
        Math.random = () => 0.5;
        updateOlaf(0.011);
      } finally {
        Math.random = random;
      }
      const burst = olafState.sprinkles[0];
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      drawOlaf();
      const pixel = ctx.getImageData(Math.round(burst.x), Math.round(burst.y), 1, 1).data;
      return { painted, hits, color: [...pixel] };
    });
    assert.ok(result.painted > 30 && result.painted === result.hits, JSON.stringify(result));
    const [red, green, blue] = result.color;
    assert.ok(red > 150 && green < 155 && blue < 70, `Burst missed the carrot: ${result.color}`);
  });
});

test('desktop Olaf renders all poses, gags, collisions, mouse interactions, guards, and bounds cleanly', async () => {
  await withOlafPage(async (page) => {
    const report = await page.evaluate(() => {
      const api = window.__olafTest;
      const problems = [];

      if (api.SPECIES.olaf?.kind !== 'float') problems.push('Olaf must float');
      if (api.olafBugPos({ x: null, y: null }, true) !== null) problems.push('olafBugPos must reject null coords');
      if (api.olafBugPos({ x: '', y: false }, true) !== null) problems.push('olafBugPos must reject non-number coords');

      window.petNative.advance(1.5);
      if (api.olafState.snowflakes.length !== 0) problems.push('Screen snow must be off until it is asked for');
      window.petNative.olafSetting('screenSnow', 1);
      window.petNative.advance(1.5);
      if (api.olafState.snowflakes.length === 0) problems.push('Ambient snow should spawn when switched on');
      if (api.olafState.snowflakes.length > 160) problems.push('Ambient snow exceeded max cap');

      if (!api.olafHit(api.pet.x, api.pet.y - 40)) problems.push('olafHit must return true on Olaf torso');
      if (api.olafHit(10, 10)) problems.push('olafHit must return false on empty sky');
      if (window.petNative.debug().r > 95) problems.push(`Olaf radius too large on 1280px desktop stage`);

      // Mouse tracking + warm hug anticipation
      window.petNative.cursor(api.pet.x + 110, api.pet.y - 70);
      window.petNative.advance(0.6);
      if (api.olafState.lookX <= 0.1) problems.push('Eyes should track cursor to the right');
      if (api.olafState.hugReach <= 0.2) problems.push('Arms should open toward nearby cursor for a warm hug');

      // Stage drag moves Olaf smoothly & clamps inside screen
      const startX = api.pet.x;
      window.petNative.stageDrag(180, -120);
      if (api.pet.x <= startX) problems.push('stageDrag must move Olaf horizontally');
      window.petNative.stageDrag(99999, -99999);
      if (api.pet.x >= 1280 || api.pet.y < 0) problems.push('stageDrag must clamp Olaf inside display');

      // All signature gags run cleanly
      for (const gag of ['hug', 'sneeze', 'headpop', 'snowball', 'blizzard', 'summer', 'sprinkle', 'dance']) {
        window.petNative.olafAction(gag);
        window.petNative.advance(gag === 'sneeze' ? 0.55 : 0.35);
      }

      // Sneeze detached nose + boomerang recovery + non-clobbering activeAction
      window.petNative.olafAction('sneeze');
      window.petNative.advance(0.18);
      if (api.olafState.expression !== 'sneeze') problems.push('Eyes should squeeze shut in the windup');
      window.petNative.advance(0.27);
      const detachedDuringSneeze = api.olafState.noseDetached;
      if (api.olafState.expression !== 'surprise') problems.push('Missing surprised face after nose release');
      window.petNative.olafAction('summer');
      window.petNative.advance(0.58);
      if (api.olafState.expression !== 'happy') problems.push('Olaf should beam when the nose returns');
      window.petNative.advance(0.72);
      if (!detachedDuringSneeze) problems.push('Carrot nose must detach during sneeze');
      if (api.olafState.noseDetached) problems.push('Carrot nose must return after sneeze');
      if (api.olafState.activeAction !== 'summer') problems.push(`Sneeze expiry clobbered activeAction: ${api.olafState.activeAction}`);

      // Sleep cancels all active gags and ignores olafSnowball
      window.petNative.olafAction('blizzard');
      window.petNative.olafAction('headpop');
      api.state.asleep = true;
      window.petNative.advance(0.2);
      if (api.olafState.expression !== 'sleep') problems.push('Sleep must override active expressions');
      if (api.olafState.blizzardT !== 0 || api.olafState.headPopT !== 0) problems.push('Sleep must cancel active gags');
      const countWhileAsleep = api.state.olafStats.snowballs;
      window.petNative.olafSnowball(300, 300);
      if (api.state.olafStats.snowballs !== countWhileAsleep) problems.push('olafSnowball must be ignored while asleep');
      api.state.asleep = false;

      // Local bugs (no .y property!) never produce NaN snowballs or NaN roam targets
      api.olafState.snowballs.length = 0;
      api.releaseBugs(2, ['bug-a', 'bug-b']);
      window.petNative.olafAction('snowball');
      window.petNative.olafAction('blizzard');
      window.petNative.advance(0.45);
      if (!api.olafState.snowballs.length) problems.push('Blizzard must spawn active snowballs');
      for (const b of api.olafState.snowballs) {
        if (!Number.isFinite(b.x) || !Number.isFinite(b.y) || !Number.isFinite(b.vx) || !Number.isFinite(b.vy) || !Number.isFinite(b.maxLife)) {
          problems.push('Snowball contains non-finite values');
          break;
        }
      }
      if (!Number.isFinite(api.olafState.ty) || !Number.isFinite(api.pet.y)) problems.push('Olaf Y became non-finite targeting local bugs');

      // Real snowball collision hits & squashes a moving local bug and leaves a splat decal (without NaN opts crash)
      api.bugs.length = 0;
      api.olafState.snowballs.length = 0;
      api.olafState.splats.length = 0;
      api.releaseBugs(1, ['target-bug']);
      const targetBug = api.bugs[0];
      targetBug.x = api.pet.x + 120;
      targetBug.vx = 0;
      const targetPos = api.olafBugPos(targetBug, false);
      api.throwOlafSnowball(targetPos.x, targetPos.y, null);
      api.throwOlafSnowball(targetPos.x, targetPos.y, { speed: NaN, gravity: NaN, size: 'bad' });
      api.throwOlafSnowball(targetPos.x, targetPos.y, { speed: 700, gravity: 120 });
      window.petNative.advance(0.6);
      if (targetBug.alive) problems.push('Arcing snowball should collide with and squash local bug');
      if (api.olafState.splats.length < 1) problems.push('Snowball impact on bug should leave a snow splat decal');
      for (const sp of api.olafState.splats) {
        if (!Number.isFinite(sp.x) || !Number.isFinite(sp.y) || !Number.isFinite(sp.r)) problems.push('Splat decal contains non-finite values');
      }

      // Valid 0 coordinate must not be replaced by fallback
      api.olafState.snowballs.length = 0;
      window.petNative.olafSnowball(0, 0);
      if (!api.olafState.snowballs.length || api.olafState.snowballs[0].tx !== 0 || api.olafState.snowballs[0].ty !== 0) {
        problems.push('olafSnowball must preserve valid 0 coordinates');
      }

      // Dance & sprinkle effects
      window.petNative.olafAction('dance');
      if (api.olafState.danceT <= 0) problems.push('Dance did not activate danceT');
      window.petNative.olafAction('sprinkle');
      if (api.olafState.sprinkles.length < 10) problems.push('Sprinkle burst did not spawn sparkles');

      // stageSize updates BOTH Olaf and Shenron so switching between desktop-stage pets preserves host size
      const rBefore = window.petNative.debug().r;
      window.petNative.stageSize(1.3);
      const rAfter = window.petNative.debug().r;
      if (rAfter <= rBefore) problems.push('stageSize must resize Olaf');
      if (Math.abs(api.shenron.size - 1.3) > 0.01) problems.push('stageSize must keep shenron.size in sync for desktop-stage species switches');
      window.petNative.stageSize(1.0);

      // Head pop returns cleanly
      window.petNative.olafAction('headpop');
      window.petNative.advance(0.2);
      const poppedUp = api.olafState.headOffY < -5;
      window.petNative.advance(2.5);
      if (!poppedUp) problems.push('Head must pop upward on headpop');
      if (Math.abs(api.olafState.headOffY) >= 2) problems.push('Head must bounce back onto shoulders');

      // Snowballs cap + NaN guard
      api.throwOlafSnowball(NaN, Infinity);
      for (let i = 0; i < 40; i++) window.petNative.olafSnowball(api.pet.x + 220, api.pet.y);
      if (api.olafState.snowballs.length > 24) problems.push('Snowballs exceeded cap');

      // attackFreq scales charge time
      window.petNative.olafSetting('attackFreq', 0.5);
      const slowCharge = api.SPECIES.olaf.attack.resolve(true).charge;
      window.petNative.olafSetting('attackFreq', 2.0);
      const fastCharge = api.SPECIES.olaf.attack.resolve(true).charge;
      if (!(fastCharge < slowCharge)) problems.push('attackFreq must speed up Olaf charge time');

      // Settings clamping, NaN preservation, unknown key rejection, and string booleans
      window.petNative.olafSetting('snowIntensity', 999);
      if (api.state.olafSettings.snowIntensity !== 2.5) problems.push('snowIntensity must clamp to 2.5');
      window.petNative.olafSetting('snowIntensity', -5);
      if (api.state.olafSettings.snowIntensity !== 0) problems.push('snowIntensity must clamp lower bound to 0');
      window.petNative.olafSetting('snowIntensity', NaN);
      if (api.state.olafSettings.snowIntensity !== 0) problems.push('NaN snowIntensity must preserve previous value (0)');
      window.petNative.olafSetting('unknownKey', 42);
      if ('unknownKey' in api.state.olafSettings) problems.push('Unknown setting key must be ignored');
      window.petNative.olafSetting('screenSnow', 0);
      window.petNative.olafSetting('christmasOutfit', 0);
      window.petNative.olafSetting('personalFlurry', 0);
      window.petNative.olafSetting('christmasMode', true);
      let snap = api.getOlafSnapshot();
      if (snap.screenSnow !== false || snap.outfit !== false || snap.flurry !== false || snap.christmasMode !== true) {
        problems.push('Snapshot toggles did not reflect updated settings');
      }
      window.petNative.olafSetting('christmasMode', 'false');
      snap = api.getOlafSnapshot();
      if (snap.christmasMode !== false) problems.push("christmasMode 'false' should turn it off");

      // Switching away resets Olaf state AND pet.zap*
      window.petNative.olafAction('hug');
      api.pet.zapStyle = 'blizzard';
      api.pet.zap = 0.2;
      window.petNative.setSpecies('robot');
      if (api.olafState.expression !== 'smile' || api.olafState.blinking) problems.push('Switching should clear the last expression');
      if (api.olafState.hugT !== 0 || api.olafState.snowballs.length !== 0 || api.olafState.activeAction !== 'idle' || api.pet.zap !== 0 || api.pet.zapStyle !== '') {
        problems.push('Switching away from Olaf must reset Olaf gags, projectiles, and pet.zap*');
      }
      window.petNative.setSpecies('olaf');

      // Latest pushed state must reflect updated Olaf settings
      const latest = [...window.__hostMessages].reverse().find((m) => m.type === 'state' && m.olaf);
      if (!latest || latest.olaf.screenSnow !== false || latest.olaf.outfit !== false || latest.olaf.flurry !== false) {
        problems.push('Pushed host state did not reflect updated Olaf toggle settings');
      }

      if (snap.hugs < 1 || snap.snowballs < 1 || snap.sneezes < 1 || snap.pops < 1 || snap.summerDreams < 1) {
        problems.push(`Expected all Olaf gag counters >= 1, got ${JSON.stringify(snap)}`);
      }
      return { problems };
    });

    assert.deepEqual(report.problems, [], `Olaf checks failed: ${report.problems.join('; ')}`);
  });
});

test('panel.html Olaf controls default ON and resist stale toggle snap-back', async () => {
  const browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
  try {
    const html = await readFile('apps/macos/web/panel.html', 'utf8');
    const page = await browser.newPage({ viewport: { width: 920, height: 700 } });
    const errors = [];
    page.on('pageerror', (err) => errors.push(err.message));
    await page.addInitScript(() => {
      window.__sent = [];
      window.webkit = { messageHandlers: { panel: { postMessage: (m) => window.__sent.push(m) } } };
    });
    await page.route('**/*', (route) => (
      route.request().url() === 'http://panel.test/'
        ? route.fulfill({ contentType: 'text/html', body: html })
        : route.abort()
    ));
    await page.goto('http://panel.test/');

    const result = await page.evaluate(() => {
      const p = (olaf) => ({
        pet: { name: 'Olaf', stage: 'Adult', age: '2d', full: 90, energy: 90, joy: 90, hatched: true, asleep: false, sound: true, species: 'olaf', olaf },
        today: { commits: 0, pushes: 0, prompts: 0, tools: 0, zapped: 0 },
        lifetime: { commits: 0, pushes: 0, bugs: 0 },
        watch: { repos: 1, roots: 0, claudeActive: 0, login: false, ci: 'CI', ciOn: false, ciDetail: '', githubLinked: false, claudeHooks: false, gitHooks: false, swarm: false, petVisible: true, version: '1.0' },
        species: [{ id: 'olaf', name: 'Olaf', blurb: 'Snowman', kind: 'float', accent: '#7dd3fc' }],
        alarms: [], events: [],
      });
      window.panel.update(p({}));
      const outfit = document.querySelector('#olafToggleOutfit');
      const initialPressed = outfit.getAttribute('aria-pressed');
      outfit.click();
      const afterClick = outfit.getAttribute('aria-pressed');
      // Simulate stale refresh arriving right after click before JS acknowledges
      window.panel.update(p({ outfit: true, screenSnow: true, flurry: true, christmasMode: false }));
      const afterStaleRefresh = outfit.getAttribute('aria-pressed');
      // Simulate confirmed refresh matching new value
      window.panel.update(p({ outfit: false, screenSnow: true, flurry: true, christmasMode: false }));
      const afterConfirmed = outfit.getAttribute('aria-pressed');
      return { initialPressed, afterClick, afterStaleRefresh, afterConfirmed, sent: window.__sent.slice(-1)[0] };
    });

    assert.deepEqual(errors, []);
    assert.equal(result.initialPressed, 'true', 'Empty olaf snapshot should default outfit toggle ON');
    assert.equal(result.afterClick, 'false', 'Click should flip outfit toggle OFF');
    assert.equal(result.afterStaleRefresh, 'false', 'Stale refresh must NOT snap optimistic toggle back ON');
    assert.equal(result.afterConfirmed, 'false', 'Confirmed refresh should keep toggle OFF');
    assert.deepEqual(result.sent, { type: 'action', value: 'olaf:christmasOutfit:0' });
  } finally {
    await browser.close();
  }
});

test('Olaf mostly hovers in place, and is drawn at 15 frames a second while he does', async () => {
  await withOlafPage(async (page) => {
    const seen = await page.evaluate(() => {
      const { pet, olafState, frameGapMs } = window.__olafTest;
      let resting = 0, moving = 0, farthest = 0;
      const seconds = 300, start = { x: pet.x, y: pet.y };
      let from = start, wasMoving = false;
      for (let i = 0; i < seconds * 10; i++) {
        window.petNative.advance(0.1);
        const now = Math.hypot(olafState.vx, olafState.vy) > 8;
        if (Math.round(frameGapMs()) === 67) resting += 0.1;
        if (now && !wasMoving) from = { x: pet.x, y: pet.y };
        if (now) { moving += 0.1; farthest = Math.max(farthest, Math.hypot(pet.x - from.x, pet.y - from.y)); }
        wasMoving = now;
      }
      return { share: moving / seconds, resting: resting / seconds, farthest };
    });
    assert.ok(seen.share > 0, 'he still drifts now and then');
    assert.ok(seen.share < 0.15, `flying ${Math.round(seen.share * 100)}% of the time`);
    assert.ok(seen.resting > 0.7, `at rest only ${Math.round(seen.resting * 100)}% of the time, left to himself`);
    assert.ok(seen.farthest < 300, `one drift covered ${Math.round(seen.farthest)}px`);

    const gaps = await page.evaluate(() => {
      const { pet, olafState, frameGapMs, state } = window.__olafTest;
      Object.assign(olafState, { vx: 0, vy: 0, danceT: 0, spinT: 0, tossT: 0, hugT: 0, sneezeT: 0, headPopT: 0, noseDetached: false });
      olafState.sprinkles.length = 0; olafState.snowflakes.length = 0; pet.wave = 0; state.asleep = false;
      const hovering = frameGapMs();
      olafState.vx = 60;
      return { hovering, flying: frameGapMs() };
    });
    assert.equal(Math.round(gaps.hovering), 67);
    assert.equal(Math.round(gaps.flying), 33);
  });
});

test('commits and food reach every pet that lives in the air, wherever it is on the screen', async () => {
  await withOlafPage(async (page) => {
    const left = await page.evaluate(() => {
      const { pet, snack, drop, state, olafState } = window.__olafTest;
      const out = [];
      for (const species of ['olaf', 'spiderman', 'dragon']) {
        window.petNative.setSpecies(species);
        window.petNative.advance(1);
        for (const [x, y] of [[200, 260], [1000, 600]]) {
          pet.x = x; pet.y = y;
          // Flying flat out across the screen, which once left the commit trailing behind him.
          olafState.tx = x < 600 ? 1200 : 100; olafState.ty = y; olafState.nextRoam = 60; olafState.vx = x < 600 ? 125 : -125;
          window.petNative.gitEvent({ kind: 'commit', message: 'a normal commit', hash: 'b25dafc0' });
          const shown = drop.active;
          state.full = 50;
          window.petNative.action('feed');
          const fed = snack.active;
          window.petNative.advance(2.5);
          out.push({ species, shown, fed, dropLeft: drop.active, snackLeft: snack.active });
        }
      }
      return out;
    });
    for (const one of left) {
      assert.ok(one.shown && one.fed, `nothing appeared: ${JSON.stringify(one)}`);
      assert.ok(!one.dropLeft && !one.snackLeft, `left lying on the screen: ${JSON.stringify(one)}`);
    }
  });
});

test('Olaf watches the bug he is throwing at, not the cursor on his other side', async () => {
  await withOlafPage(async (page) => {
    const look = await page.evaluate(() => {
      const { pet, olafState, bugs, releaseBugs, updateOlaf, bubble } = window.__olafTest;
      bubble.hidden = true;
      const aim = (at) => { for (let i = 0; i < 40; i++) { window.petNative.cursor(at, pet.y - 60); updateOlaf(1 / 30); } return { x: olafState.lookX, facing: pet.facing }; };
      pet.x = 640; pet.y = 500;
      const idle = aim(pet.x + 400);
      releaseBugs(1);
      Object.assign(bugs[0], { x: 200, vx: 0, alive: true });
      const hunting = aim(pet.x + 400);
      bugs.length = 0; olafState.snowballs.length = 0;
      const after = aim(pet.x + 400);
      return { idle, hunting, after };
    });
    assert.ok(look.idle.x > 0.5 && look.after.x > 0.5, `ignored the cursor at rest: ${JSON.stringify(look)}`);
    assert.ok(look.hunting.x < -0.5 && look.hunting.facing === -1, `looked away from the bug: ${JSON.stringify(look)}`);
  });
});
