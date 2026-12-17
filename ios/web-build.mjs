// Builds the shared mobile UI (android/web) for the iOS app: the page into ios/build/web, and the coach's
// lines and art for the native widgets and notifications into ios/build/shared. Xcode copies both
// folders into the app (see project.yml); run this before building in Xcode.
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { bundleMobileWeb, root } from '../android/web-bundle.mjs';
import { normalizePath } from './tools/svg-path.mjs';

const spec = await readFile(resolve(root, 'ios/project.yml'), 'utf8');
const version = /MARKETING_VERSION:\s*"?(\d+\.\d+\.\d+)"?/.exec(spec)?.[1];
if (!version) throw Error('ios/project.yml must declare MARKETING_VERSION.');
const web = resolve(root, 'ios/build/web'), shared = resolve(root, 'ios/build/shared');
const page = html => {
  // iOS: its own stylesheet hook, and no zoom when a field takes focus (text stays readable with Larger text).
  const out = html.replace('class="is-mobile"', 'class="is-mobile is-ios"').replace('initial-scale=1,', 'initial-scale=1,maximum-scale=1,');
  if (!out.includes('is-mobile is-ios') || !out.includes('maximum-scale=1')) throw Error('android/web/index.html changed: update ios/web-build.mjs.');
  return out;
};
const { art } = await bundleMobileWeb({ outDir: web, platform: 'ios', version, target: ['safari17'], extraStyles: ['ios/web/ios.css'], page });
await rm(shared, { recursive: true, force: true });
await mkdir(shared, { recursive: true });
await rename(resolve(web, 'coach-lines.json'), resolve(shared, 'coach-lines.json'));
const shape = s => ({ d: normalizePath(s.d), ...(s.fill ? { fill: s.fill } : {}), ...(s.stroke ? { stroke: s.stroke, width: s.width ?? 2 } : {}),
  ...(s.alpha != null ? { alpha: s.alpha } : {}) });
// The page paints one layer per part (coach-view.ts), so shapes are stacked in that order, not as listed.
const layered = (shapes, order) => order.flatMap(part => shapes.filter(s => s.part === part)).map(shape);
const COACH_LAYERS = ['prop', 'body', 'head', 'blush', 'eyes', 'brows', 'mouth'], LAMP_LAYERS = ['glow', 'body', 'flame', 'smoke'];
const coaches = Object.fromEntries(art.COACH_IDS.map(id => [id, Object.fromEntries(art.MOODS.map(mood =>
  [mood, layered(art.coachShapes(id, mood), COACH_LAYERS)]))]));
const lamps = Object.fromEntries(['lit', 'ember', 'out'].map(state => [state, layered(art.lampShapes(state), LAMP_LAYERS)]));
for (const [id, moods] of Object.entries(coaches)) for (const [mood, list] of Object.entries(moods)) {
  if (list.length !== art.coachShapes(id, mood).length) throw Error(`Coach art for ${id} (${mood}) has a part the iOS export does not layer.`);
}
await writeFile(resolve(shared, 'coach-art.json'), JSON.stringify({ coachBox: [200, 200], lampBox: art.LAMP_VIEWBOX.split(' ').slice(2).map(Number), coaches, lamps }));
console.log('iOS web ' + version + ' built into ios/build/web and ios/build/shared.');
