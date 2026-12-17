// Bundles the shared mobile UI (android/web plus the plugin's engine in src/) for one app shell.
// android/web-build.mjs and ios/web-build.mjs call it with their own folder, platform and engine target.
import { build } from 'esbuild';
import { mkdir, readFile, writeFile, rm } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { resolve } from 'node:path';

export const root = fileURLToPath(new URL('../', import.meta.url));
const STYLES = ['android/web/app.css', 'styles.css', 'android/web/obsidian-host.css', 'android/web/practice.css',
  'android/web/dashboards.css', 'android/web/calendar.css', 'android/web/controls.css'];

/**
 * Writes app.js, worker.js and analysis.js (or only worker.js), then the page, its styles, the notices and
 * coach-lines.json. A full build starts from an empty folder, so nothing stale can reach a release.
 * @param {{outDir:string, platform:'android'|'ios', version:string, target:string[], workerOnly?:boolean,
 *   extraStyles?:string[], page?:(html:string)=>string}} options
 */
export async function bundleMobileWeb({ outDir, platform, version, target, workerOnly = false, extraStyles = [], page = html => html }) {
  // analysis.js holds the chart libraries for Custom dashboards; the page loads it only when one is shown.
  const entries = workerOnly ? ['worker'] : ['app', 'worker', 'analysis'];
  if (!workerOnly) await rm(outDir, { recursive: true, force: true });
  await mkdir(outDir, { recursive: true });
  const options = { absWorkingDir: root, bundle: true, platform: 'browser', format: 'iife', target,
    minify: true, metafile: true, loader: { '.wasm': 'binary', '.sql': 'text' } };
  const analytics = await build({ ...options, entryPoints: ['src/analytics/worker.ts'], write: false });
  const shared = { name: 'analytics', setup(b) {
    b.onResolve({ filter: /^eh:analytics-worker$/ }, () => ({ path: 'worker', namespace: 'analytics' }));
    b.onLoad({ filter: /.*/, namespace: 'analytics' }, () => ({ contents: analytics.outputFiles[0].text, loader: 'text' }));
  } };
  for (const name of entries) {
    const { metafile } = await build({ ...options, entryPoints: ['android/web/' + name + '.ts'], outfile: resolve(outDir, name + '.js'),
      plugins: [shared], define: { __EH_APP_VERSION__: JSON.stringify(version), __EH_PLATFORM__: JSON.stringify(platform),
        ...(name === 'worker' ? { 'window.setTimeout': 'self.setTimeout', 'window.clearTimeout': 'self.clearTimeout' } : {}) } });
    for (const file of Object.keys(metafile.inputs)) {
      if (/obsidian|src\/mcp\/|logger\/persistence\/vault-database/.test(file)) throw Error('Host dependency in the mobile bundle: ' + file);
    }
    if (name !== 'worker' && Object.keys(metafile.inputs).some(path => path.includes('logger-service.ts') || path.includes('sql-wasm'))) {
      throw Error('Only the worker may load SQLite or the writer.');
    }
  }
  if (workerOnly) return;
  // Native widgets and notifications use the same lines as the page.
  const art = await import('./web/coach-art.ts');
  const { LINES } = await import('./web/coach-lines.ts');
  const coaches = Object.fromEntries(Object.values(art.COACHES).map(({ id, name, short, title, accent, tint, persona }) =>
    [id, { id, name, short, title, accent, tint, persona }]));
  await writeFile(resolve(outDir, 'coach-lines.json'), JSON.stringify({ coaches, lines: LINES }));
  await writeFile(resolve(outDir, 'index.html'), page(await readFile(resolve(root, 'android/web/index.html'), 'utf8')));
  const css = await Promise.all([...STYLES, ...extraStyles].map(n => readFile(resolve(root, n), 'utf8')));
  await writeFile(resolve(outDir, 'app.css'), css.join('\n'));
  const license = await Promise.all(['LICENSE', 'THIRD_PARTY_NOTICES.md'].map(n => readFile(resolve(root, n), 'utf8')));
  await writeFile(resolve(outDir, 'notices.txt'), license.join('\n\n'));
  return { art };
}
