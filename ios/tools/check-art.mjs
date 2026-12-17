// Checks the coach art exported for Swift (ios/build/shared/coach-art.json: absolute M/L/C/Z paths, stacked
// in the page's layer order) against android/web/coach-art.ts as the page paints it (coach-view.ts):
// every outline must stay within 0.05 units of the original, and a 4x rendering of every coach, mood and
// lamp must match pixel for pixel apart from edge antialiasing. Run `node ios/web-build.mjs` first.
// Needs Playwright: EH_PLAYWRIGHT names playwright-core and EH_CHROMIUM a Chrome or Chromium executable,
// as for android/smoke.mjs.
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { root } from '../../android/web-bundle.mjs';

const { chromium } = await import(process.env.EH_PLAYWRIGHT ? pathToFileURL(resolve(process.env.EH_PLAYWRIGHT, 'index.mjs')).href : 'playwright-core');
const art = await import('../../android/web/coach-art.ts');
const exported = JSON.parse(await readFile(resolve(root, 'ios/build/shared/coach-art.json'), 'utf8'));
const layered = (shapes, order) => order.flatMap(part => shapes.filter(s => s.part === part));
const cases = [];
for (const id of art.COACH_IDS) for (const mood of art.MOODS) cases.push({ name: `${id} ${mood}`, box: [200, 200],
  a: layered(art.coachShapes(id, mood), ['prop', 'body', 'head', 'blush', 'eyes', 'brows', 'mouth']), b: exported.coaches[id][mood] });
for (const state of ['lit', 'ember', 'out']) cases.push({ name: `lamp ${state}`, box: [120, 104],
  a: layered(art.lampShapes(state), ['glow', 'body', 'flame', 'smoke']), b: exported.lamps[state] });

const browser = await chromium.launch({ executablePath: process.env.EH_CHROMIUM });
try {
  const page = await browser.newPage();
  const results = await page.evaluate(list => {
    const SCALE = 4;
    const draw = (shapes, [w, h]) => {
      // willReadFrequently keeps both renderings on the CPU rasterizer, so GPU differences cannot show up.
      const canvas = new OffscreenCanvas(w * SCALE, h * SCALE), context = canvas.getContext('2d', { willReadFrequently: true });
      context.scale(SCALE, SCALE);
      for (const s of shapes) {
        const path = new Path2D(s.d);
        context.globalAlpha = s.alpha ?? 1;
        if (s.fill && s.fill !== 'none') { context.fillStyle = s.fill; context.fill(path); }
        if (s.stroke) {
          context.strokeStyle = s.stroke; context.lineWidth = s.width ?? 2; context.lineCap = 'round'; context.lineJoin = 'round';
          context.stroke(path);
        }
      }
      return context.getImageData(0, 0, w * SCALE, h * SCALE).data;
    };
    const element = d => {
      const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
      path.setAttribute('d', d);
      return path;
    };
    const outline = d => {
      const path = element(d), length = path.getTotalLength(), points = [];
      for (let at = 0; at <= length; at += 0.1) { const p = path.getPointAtLength(at); points.push([p.x, p.y]); }
      return { points, length };
    };
    /** Furthest any point of one outline lies from the other outline; anything past one grid cell counts as Infinity. */
    const deviation = (from, to) => {
      const CELL = 0.5, grid = new Map(), key = (i, j) => i + ',' + j;
      for (const [u, v] of to) {
        const k = key(Math.floor(u / CELL), Math.floor(v / CELL));
        if (!grid.has(k)) grid.set(k, []);
        grid.get(k).push([u, v]);
      }
      let worst = 0;
      for (const [x, y] of from) {
        let nearest = Infinity;
        const i = Math.floor(x / CELL), j = Math.floor(y / CELL);
        for (let di = -1; di <= 1; di++) for (let dj = -1; dj <= 1; dj++) {
          for (const [u, v] of grid.get(key(i + di, j + dj)) ?? []) nearest = Math.min(nearest, Math.hypot(x - u, y - v));
        }
        worst = Math.max(worst, nearest);
      }
      return worst;
    };
    return list.map(({ name, box, a, b }) => {
      let shapeError = a.length === b.length ? 0 : Infinity, colours = 0;
      a.forEach((s, i) => {
        const t = b[i];
        if (!t) return;
        if ((s.fill ?? null) !== (t.fill ?? null) || (s.stroke ?? null) !== (t.stroke ?? null) || (s.alpha ?? null) !== (t.alpha ?? null)
          || (s.stroke && (s.width ?? 2) !== t.width)) colours++;
        const [x, y] = [outline(s.d), outline(t.d)];
        // 0.1-unit sampling leaves up to 0.05 units between neighbouring samples.
        shapeError = Math.max(shapeError, Math.abs(x.length - y.length) > 0.05 ? Infinity : Math.max(deviation(y.points, x.points), deviation(x.points, y.points)) - 0.05);
      });
      const [x, y] = [draw(a, box), draw(b, box)];
      let pixels = 0, worst = 0, painted = 0;
      for (let i = 0; i < x.length; i += 4) {
        if (x[i + 3]) painted++;
        // Premultiplied: the colour of an almost transparent pixel is noise, not a visible difference.
        const d = Math.max(Math.abs(x[i + 3] - y[i + 3]), ...[0, 1, 2].map(k => Math.abs(x[i + k] * x[i + 3] - y[i + k] * y[i + 3]) / 255));
        worst = Math.max(worst, d);
        if (d > 128) pixels++;
      }
      return { name, shapeError, colours, pixels, worst, painted };
    });
  }, cases);
  const failed = results.filter(r => r.colours || r.shapeError > 0.05 || r.pixels > 0 || r.painted < 4000);
  for (const r of failed) console.error(`${r.name}: ${r.colours} colour mismatches, outline off by ${r.shapeError.toFixed(3)}, ${r.pixels} pixels differ, ${r.painted} painted`);
  if (failed.length) process.exit(1);
  console.log(`Coach art for Swift matches the page in all ${results.length} drawings: outlines within ${Math.max(0, ...results.map(r => r.shapeError)).toFixed(3)} units, `
    + `antialiasing differences up to ${Math.max(...results.map(r => r.worst))}/255.`);
} finally {
  await browser.close();
}
