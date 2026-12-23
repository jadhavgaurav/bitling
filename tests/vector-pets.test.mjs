import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { execFile } from 'node:child_process';
import { chromium } from 'playwright';

const ids = ['ironman', 'ronaldo', 'naruto', 'thor', 'spiderman', 'dragon'];

test('six procedural pets paint shaded poses without drawing bitmaps', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'bitling-vector-'));
  const browser = await chromium.launch({channel: process.env.BITLING_BROWSER_CHANNEL || 'chrome'});
  try {
    const file = join(dir, 'pet.html');
    await promisify(execFile)('python3', ['packages/pet-engine/scripts/make_pet_html.py', 'apps/macos/web/bitling.html', file]);
    const source = await readFile(file, 'utf8');
    for (const id of ['goku', 'pikachu', 'mario']) {
      assert.ok(source.includes("drawPosedSprite('" + id + "'"), id + ' should use its original poses');
    }
    const html = source.replace('  // ---------------------------------------------------------------- boot',
      'window.vectorTest = {pet,state,ctx,canvas,bubble,species,petR,spidermanState};\n  // ---------------------------------------------------------------- boot');
    const p = await browser.newPage({viewport:{width:740,height:600}});
    const errors = [];
    p.on('pageerror', error => errors.push(error.message));
    await p.addInitScript(() => {
      window.requestAnimationFrame = () => 0;
      window.webkit = {messageHandlers:{pet:{postMessage(){}}}};
    });
    await p.route('**/*', route => route.request().url() === 'http://pet.test/' ? route.fulfill({body:html,contentType:'text/html'}) : route.abort());
    await p.goto('http://pet.test/');
    for (const id of ids) {
      const result = await p.evaluate(id => {
        window.petNative.setSpecies(id);
        const { pet,state,ctx,canvas,bubble,species,spidermanState } = window.vectorTest;
        Object.assign(state, { hatched:true, asleep:false, energy:90, joy:90 });
        bubble.hidden = true;
        const oldDraw = ctx.drawImage;
        ctx.drawImage = () => { throw Error('Bitmap in ' + id); };
        const frames = new Set();
        const radial = ctx.createRadialGradient;
        let highlights = 0;
        ctx.createRadialGradient = function(...args) {
          highlights++;
          return radial.apply(this, args);
        };
        for (let i = 0; i < 8; i++) {
          Object.assign(pet, {x:370,y:420,t:1,stride:1,walking:i===1,held:i===2, zapCharge:i===3?0.2:0,zap:i===4?0.15:0,zapX:610,zapY:325,happy:i===5?1:0,facing:i===7?-1:1});
          state.asleep = i===6;
          if (id === 'spiderman') spidermanState.mode = i===1?'swing':i===2?'flip':'idle';
          ctx.clearRect(0,0,canvas.width,canvas.height);
          species().draw();
          if (i === 0 && highlights < 5) throw Error(id + ' lacks layered surface lighting');
          const pixels = ctx.getImageData(0,0,canvas.width,canvas.height).data;
          let count=0, hash=0;
          for(let j=3;j<pixels.length;j+=4) if(pixels[j]>100) {
            count++;
            hash = Math.imul(hash ^ (j + pixels[j-3]), 16777619);
          }
          if(count<150) throw Error(id+' missing pose '+i);
          frames.add(hash);
        }
        ctx.createRadialGradient = radial;
        ctx.drawImage=oldDraw;
        return frames.size;
      },id);
      assert.ok(result>=4,id+' needs distinct visual reactions, got '+result);
    }
    assert.deepEqual(errors,[]);
  } finally { await browser.close(); await rm(dir,{recursive:true,force:true}); }
});
