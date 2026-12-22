import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test, { after, before } from 'node:test';
import { chromium } from 'playwright';

let browser, html;
before(async () => {
  html = await readFile('apps/macos/web/panel.html', 'utf8');
  browser = await chromium.launch({ channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome' });
});
after(() => browser?.close());

const MAC_WATCH = {
  repos: 23, roots: 1, ciOn: true, githubLinked: true, claudeActive: 2, gitHooks: true, claudeHooks: false,
  swarm: false, showClaudeQuota: true, showCodexQuota: false, claudeLiveUsage: true, codexLiveUsage: true,
  login: true, dock: true, size: 1.3, petVisible: true, version: '1.9.0',
};
const PET = { species: 'robot', hatched: true, name: 'Pixel', stage: 'Adult', age: '34 days', full: 72, energy: 30, joy: 10, sound: true };

async function openPanel(payload = {}, width = 920) {
  const page = await browser.newPage({ viewport: { width, height: 640 } });
  page.errors = [];
  page.on('pageerror', (error) => page.errors.push(error.message));
  await page.addInitScript(() => {
    window.__sent = [];
    window.webkit = { messageHandlers: { panel: { postMessage: (m) => window.__sent.push(m) } } };
  });
  await page.route('**/*', (route) => (route.request().url() === 'http://panel.test/'
    ? route.fulfill({ contentType: 'text/html', body: html }) : route.abort()));
  await page.goto('http://panel.test/');
  await page.evaluate((next) => window.panel.update(next),
    { pet: PET, today: {}, lifetime: {}, watch: MAC_WATCH, events: [], alarms: [], species: [], ...payload });
  return page;
}
const sent = (page, type) => page.evaluate((t) => window.__sent.filter((m) => m.type === t).map((m) => m.value), type);

test('every host action still has a control, and each one sends exactly its action', async () => {
  const page = await openPanel();
  const actions = ['pat', 'feed', 'play', 'sleep', 'rescan', 'watchFolder', 'githubConnect', 'gitHooks', 'claudeHooks',
    'swarm', 'toggleClaudeQuota', 'toggleCodexQuota', 'toggleClaudeLive', 'toggleCodexLive', 'rename', 'size:0.8',
    'size:1', 'size:1.3', 'size:1.6', 'sound', 'login', 'dock', 'hide', 'bringHere', 'reset', 'repo', 'quit'];
  await page.evaluate((list) => { for (const a of list) document.querySelector(`[data-act="${a}"]`).click(); }, actions);
  assert.deepEqual(await sent(page, 'action'), actions);
  assert.deepEqual(page.errors, []);
  await page.close();
});

test('alarm switches show whether the alarm is on, and flip it', async () => {
  const alarm = { id: 'a', label: 'Lunch <b>', hour: 13, minute: 0, repeat: 'daily', days: [], enabled: true, style: 'glow', icon: '' };
  const page = await openPanel({ alarms: [alarm, { ...alarm, id: 'b', enabled: false }] });
  await page.click('[data-tab="alarms"]');
  const on = page.locator('[data-id="a"] [data-toggle]'), off = page.locator('[data-id="b"] [data-toggle]');
  assert.equal(await on.getAttribute('aria-checked'), 'true');
  assert.equal(await off.getAttribute('aria-checked'), 'false');
  assert.notEqual(await on.evaluate((el) => getComputedStyle(el).backgroundColor), await off.evaluate((el) => getComputedStyle(el).backgroundColor));
  await on.click();
  assert.equal(await on.getAttribute('aria-checked'), 'false');
  assert.equal(JSON.parse((await sent(page, 'alarms')).at(-1)).find((a) => a.id === 'a').enabled, false);
  assert.equal(await page.locator('#alList b').count(), 0, 'alarm labels must be escaped');
  await page.close();
});

test('the alarm form adds, validates, edits and deletes', async () => {
  const page = await openPanel();
  await page.click('[data-tab="alarms"]');
  assert.equal(await page.isVisible('#alForm'), false);
  await page.click('#alNew');
  await page.fill('#alLabel', 'Tea');
  await page.fill('#alTime', '16:15');
  await page.click('[data-kind="days"]');
  await page.click('#alSave');
  assert.equal(await page.isVisible('#alError'), true, 'no day chosen must be refused');
  await page.click('[data-day="2"]');
  await page.click('#alSave');
  let list = JSON.parse((await sent(page, 'alarms')).at(-1));
  assert.deepEqual([list[0].label, list[0].hour, list[0].minute, list[0].repeat, list[0].days], ['Tea', 16, 15, 'days', [2]]);
  assert.equal(await page.isVisible('#alForm'), false);
  await page.click('[data-edit]');
  assert.equal(await page.inputValue('#alLabel'), 'Tea');
  await page.fill('#alLabel', 'Green tea');
  // a host refresh mid-edit must not wipe what is being typed
  await page.evaluate((next) => window.panel.update(next), { pet: PET, today: {}, lifetime: {}, watch: MAC_WATCH, events: [], alarms: list });
  assert.equal(await page.inputValue('#alLabel'), 'Green tea');
  await page.click('#alSave');
  list = JSON.parse((await sent(page, 'alarms')).at(-1));
  assert.equal(list.length, 1);
  assert.equal(list[0].label, 'Green tea');
  await page.click('[data-remove]');
  assert.deepEqual(JSON.parse((await sent(page, 'alarms')).at(-1)), []);
  await page.close();
});

test('controls a host does not support are hidden, as on Windows', async () => {
  const { repos, roots, ciOn, githubLinked, claudeActive, gitHooks, claudeHooks, login, petVisible, version } = MAC_WATCH;
  const page = await openPanel({ watch: { repos, roots, ciOn, githubLinked, claudeActive, gitHooks, claudeHooks, login, petVisible, version } });
  const shown = (act) => page.evaluate((a) => !document.querySelector(`[data-act="${a}"]`).closest('[hidden][data-needs]'), act);
  for (const act of ['swarm', 'dock', 'toggleClaudeQuota', 'toggleCodexLive']) assert.equal(await shown(act), false, act);
  for (const act of ['gitHooks', 'login', 'size:1']) assert.equal(await shown(act), true, act);
  assert.equal(await page.locator('#sizes [aria-pressed="true"]').count(), 0, 'an unknown size must not be shown as Medium');
  await page.close();
});

test('switches and size follow the host state', async () => {
  const page = await openPanel();
  const checked = (act) => page.getAttribute(`[data-act="${act}"]`, 'aria-checked');
  assert.equal(await checked('gitHooks'), 'true');
  assert.equal(await checked('claudeHooks'), 'false');
  assert.equal(await checked('toggleCodexQuota'), 'false');
  assert.equal(await page.getAttribute('[data-act="size:1.3"]', 'aria-pressed'), 'true');
  await page.close();
});

test('activity filters by kind and escapes titles', async () => {
  const now = Date.now();
  const events = [['commit', 'A <i>commit</i>'], ['test-failed', '2 tests failing'], ['claude-done', 'Claude finished'], ['deploy-finished', 'deployed']]
    .map(([kind, title], i) => ({ t: now - (9 - i) * 1000, kind, title, repo: 'bitling' }));
  const page = await openPanel({ events });
  await page.click('[data-tab="activity"]');
  const rows = page.locator('#log .ev');
  assert.equal(await rows.count(), 4);
  assert.equal(await page.locator('#log i').count(), 0);
  await page.click('[data-filter="ship"]');
  assert.equal(await rows.count(), 2);
  await page.click('[data-filter="git"]');
  assert.equal(await rows.count(), 1);
  await page.close();
});

test("Thor's readout uses the fields getThorSnapshot() really sends", async () => {
  const page = await openPanel({ pet: { ...PET, species: 'thor', thor: { commitsToday: 25, weapon: 'stormbreaker', weaponName: 'Stormbreaker', power: 80, lightning: 65, simulated: true, settings: { size: 1.2 } } } });
  const text = (id) => page.textContent(`#${id}`);
  assert.equal(await text('thorWeapon'), 'Stormbreaker');
  assert.equal(await text('thorPower'), '80%');
  assert.equal(await text('thorCommits'), '25 (sim)');
  assert.equal(await text('thorStorm'), '65%');
  assert.equal(await page.inputValue('#thorSize'), '1.2');
  await page.close();
});

test('no tab overflows sideways at the smallest and default window sizes', async () => {
  for (const width of [384, 920]) {
    for (const species of ['goku', 'thor', 'mario', 'dragon', 'olaf']) {
      const page = await openPanel({ pet: { ...PET, species } }, width);
      for (const tab of ['overview', 'activity', 'pets', 'alarms', 'connections', 'settings']) {
        await page.click(`[data-tab="${tab}"]`);
        const over = await page.evaluate(() => [document.documentElement, document.querySelector('main')].map((el) => el.scrollWidth - el.clientWidth));
        assert.deepEqual(over, [0, 0], `${tab} with ${species} at ${width}px`);
      }
      assert.deepEqual(page.errors, []);
      await page.close();
    }
  }
});

test('an unhatched box offers Tap and nothing it cannot do yet', async () => {
  const page = await openPanel({ pet: { hatched: false } });
  assert.equal((await page.textContent('#bPat')).trim(), 'Tap');
  assert.equal(await page.isDisabled('#bFeed'), true);
  assert.equal(await page.isVisible('#box'), true);
  await page.close();
});

// Both hosts split on ":" and read "<pet>:<setting>:<value>" (main.swift, AppController.cs).
// An extra "setting" segment made every Goku and Thor slider do nothing.
test('Goku and Thor sliders send the action shape the hosts parse', async () => {
  const page = await openPanel();
  await page.evaluate(() => {
    for (const id of ['gokuSpeed', 'thorLightning']) {
      const slider = document.getElementById(id);
      slider.value = '1.5';
      slider.dispatchEvent(new Event('input', { bubbles: true }));
    }
    for (const id of ['gokuResetSim', 'thorResetSim']) document.getElementById(id).click();
  });
  // "off" because the Windows host does not know "reset" for Goku.
  assert.deepEqual(await sent(page, 'action'),
    ['goku:speed:1.5', 'thor:lightningIntensity:1.5', 'goku:simulate:off', 'thor:simulate:off']);
  await page.close();
});

// WebKit does not focus a range input when it is dragged, so focus cannot be the guard.
test('a host update does not move a slider while it is being dragged', async () => {
  const goku = { commitsToday: 5, settings: { size: 1, speed: 1 } };
  const payload = { pet: { ...PET, species: 'goku', goku }, watch: MAC_WATCH };
  const page = await openPanel(payload);
  const drag = (id, type, value) => page.evaluate(([i, t, v, next]) => {
    const slider = document.getElementById(i);
    if (v) slider.value = v;
    slider.dispatchEvent(new Event(t, { bubbles: true }));
    window.panel.update(next);
    return slider.value;
  }, [id, type, value, payload]);
  assert.equal(await drag('gokuSpeed', 'input', '1.5'), '1.5');
  assert.equal(await drag('gokuSpeed', 'change'), '1');
  assert.equal(await drag('gokuSimSlider', 'input', '40'), '40');
  assert.equal(await drag('gokuSimSlider', 'pointerup'), '5');
  await page.close();
});
