// Prints the UDID of an available iPhone simulator on the newest installed iOS runtime (CI helper).
// Usage: xcrun simctl list devices available --json | node ios/tools/pick-simulator.mjs
let input = '';
process.stdin.on('data', chunk => { input += chunk; }).on('end', () => {
  const { devices } = JSON.parse(input);
  const version = key => (/SimRuntime\.iOS-([\d-]+)$/.exec(key)?.[1] ?? '0').split('-').map(Number);
  const newer = (a, b) => {
    const [x, y] = [version(a), version(b)];
    for (let i = 0; i < Math.max(x.length, y.length); i++) if ((x[i] ?? 0) !== (y[i] ?? 0)) return (y[i] ?? 0) - (x[i] ?? 0);
    return 0;
  };
  for (const runtime of Object.keys(devices).filter(key => key.includes('SimRuntime.iOS-')).sort(newer)) {
    const phones = devices[runtime].filter(device => device.isAvailable !== false && device.name.startsWith('iPhone'));
    // Prefer a plain current model (as most people have) over the Pro Max, SE or e variants.
    const pick = phones.find(device => /^iPhone \d+$/.test(device.name)) ?? phones.find(device => /^iPhone \d+ Pro$/.test(device.name)) ?? phones[0];
    if (pick) {
      console.error(`Simulator: ${pick.name} (${runtime.split('.').pop()})`);
      console.log(pick.udid);
      return;
    }
  }
  console.error('No iPhone simulator is available.');
  process.exit(1);
});
