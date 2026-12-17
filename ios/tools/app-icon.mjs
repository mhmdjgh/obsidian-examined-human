// Renders the app icon (android/res/drawable/portico.xml) as the 1024×1024 opaque PNG iOS asks for.
// Run from the repository root: node ios/tools/app-icon.mjs
import { writeFileSync } from 'node:fs';
import { deflateSync } from 'node:zlib';

const SIZE = 1024, SAMPLES = 4, UNIT = SIZE / 96;
const layers = [
  { color: [0x14, 0x2e, 0x2a], polygons: [[[0, 0], [96, 0], [96, 96], [0, 96]]] },
  // The pediment, with its tympanum cut out (fillType="evenOdd").
  { color: [0xe7, 0xbf, 0x80], polygons: [[[16, 35], [48, 16], [80, 35], [80, 40], [16, 40]], [[26, 34], [70, 34], [48, 22]]] },
  { color: [0xff, 0xf8, 0xe9], polygons: [
    [[25, 45], [32, 45], [32, 67], [25, 67]], [[44, 45], [52, 45], [52, 67], [44, 67]],
    [[64, 45], [71, 45], [71, 67], [64, 67]], [[18, 72], [78, 72], [78, 78], [18, 78]]] },
];

/** Even-odd rule over every polygon of a layer. */
function inside(polygons, x, y) {
  let crossings = 0;
  for (const points of polygons) {
    for (let i = 0, j = points.length - 1; i < points.length; j = i++) {
      const [xi, yi] = points[i], [xj, yj] = points[j];
      if ((yi > y) !== (yj > y) && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) crossings++;
    }
  }
  return crossings % 2 === 1;
}

const rows = [];
for (let py = 0; py < SIZE; py++) {
  const row = Buffer.alloc(1 + SIZE * 3); // filter byte 0, then RGB
  for (let px = 0; px < SIZE; px++) {
    const sum = [0, 0, 0];
    for (let sy = 0; sy < SAMPLES; sy++) for (let sx = 0; sx < SAMPLES; sx++) {
      const x = (px + (sx + 0.5) / SAMPLES) / UNIT, y = (py + (sy + 0.5) / SAMPLES) / UNIT;
      let color = layers[0].color;
      for (const layer of layers) if (inside(layer.polygons, x, y)) color = layer.color;
      for (let c = 0; c < 3; c++) sum[c] += color[c];
    }
    for (let c = 0; c < 3; c++) row[1 + px * 3 + c] = Math.round(sum[c] / (SAMPLES * SAMPLES));
  }
  rows.push(row);
}

const crcTable = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
const crc = (bytes) => { let c = 0xffffffff; for (const b of bytes) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
const chunk = (type, data) => {
  const head = Buffer.alloc(8); head.writeUInt32BE(data.length, 0); head.write(type, 4, 'ascii');
  const tail = Buffer.alloc(4); tail.writeUInt32BE(crc(Buffer.concat([head.subarray(4), data])), 0);
  return Buffer.concat([head, data, tail]);
};
const header = Buffer.alloc(13);
header.writeUInt32BE(SIZE, 0); header.writeUInt32BE(SIZE, 4); header[8] = 8; header[9] = 2; // 8-bit RGB, no alpha
const png = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', header),
  chunk('IDAT', deflateSync(Buffer.concat(rows), { level: 9 })), chunk('IEND', Buffer.alloc(0))]);
const out = new URL('../App/Assets.xcassets/AppIcon.appiconset/icon-1024.png', import.meta.url);
writeFileSync(out, png);
console.log(`Wrote ${out.pathname} (${png.length} bytes).`);
