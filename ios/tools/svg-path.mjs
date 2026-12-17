// SVG path data rewritten as absolute M, L, C and Z commands only, so the iOS widgets and notifications
// can draw the coach art with a few lines of Swift (Shared/CoachArt.swift). Arcs become cubic curves.
// ios/tools/check-art.mjs renders both forms in Chromium and compares them pixel by pixel.

const NUMBER = /[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?/y;

export function tokenize(d) {
  const tokens = [];
  for (let i = 0; i < d.length;) {
    const c = d[i];
    if (/[\s,]/.test(c)) { i++; continue; }
    if (/[MmLlHhVvCcSsQqTtAaZz]/.test(c)) { tokens.push(c); i++; continue; }
    NUMBER.lastIndex = i;
    const match = NUMBER.exec(d);
    if (!match) throw Error('Unreadable path data at ' + i + ': ' + d.slice(i, i + 20));
    tokens.push(Number(match[0]));
    i = NUMBER.lastIndex;
  }
  return tokens;
}

/** Cubic segments [x1, y1, x2, y2, x, y] for an SVG elliptical arc (SVG 1.1 implementation notes F.6). */
export function arcToCubics(x1, y1, rx, ry, angle, large, sweep, x2, y2) {
  if (x1 === x2 && y1 === y2) return [];
  rx = Math.abs(rx); ry = Math.abs(ry);
  if (rx === 0 || ry === 0) return [[x1, y1, x2, y2, x2, y2]];
  const phi = angle * Math.PI / 180, cos = Math.cos(phi), sin = Math.sin(phi);
  const dx = (x1 - x2) / 2, dy = (y1 - y2) / 2;
  const xp = cos * dx + sin * dy, yp = -sin * dx + cos * dy;
  const lambda = xp * xp / (rx * rx) + yp * yp / (ry * ry);
  if (lambda > 1) { rx *= Math.sqrt(lambda); ry *= Math.sqrt(lambda); }
  const rx2 = rx * rx, ry2 = ry * ry;
  const numerator = rx2 * ry2 - rx2 * yp * yp - ry2 * xp * xp, denominator = rx2 * yp * yp + ry2 * xp * xp;
  let coef = Math.sqrt(Math.max(0, numerator / denominator));
  if (large === sweep) coef = -coef;
  const cxp = coef * rx * yp / ry, cyp = -coef * ry * xp / rx;
  const cx = cos * cxp - sin * cyp + (x1 + x2) / 2, cy = sin * cxp + cos * cyp + (y1 + y2) / 2;
  const angleBetween = (ux, uy, vx, vy) => {
    const a = Math.acos(Math.max(-1, Math.min(1, (ux * vx + uy * vy) / (Math.hypot(ux, uy) * Math.hypot(vx, vy)))));
    return ux * vy - uy * vx < 0 ? -a : a;
  };
  const start = angleBetween(1, 0, (xp - cxp) / rx, (yp - cyp) / ry);
  let delta = angleBetween((xp - cxp) / rx, (yp - cyp) / ry, (-xp - cxp) / rx, (-yp - cyp) / ry);
  if (!sweep && delta > 0) delta -= 2 * Math.PI;
  if (sweep && delta < 0) delta += 2 * Math.PI;
  const count = Math.max(1, Math.ceil(Math.abs(delta) / (Math.PI / 2) - 1e-9));
  const step = delta / count, k = 4 / 3 * Math.tan(step / 4);
  const point = t => [cx + rx * Math.cos(t) * cos - ry * Math.sin(t) * sin, cy + rx * Math.cos(t) * sin + ry * Math.sin(t) * cos];
  const tangent = t => [-rx * Math.sin(t) * cos - ry * Math.cos(t) * sin, -rx * Math.sin(t) * sin + ry * Math.cos(t) * cos];
  const out = [];
  for (let i = 0, t = start; i < count; i++, t += step) {
    const [ax, ay] = point(t), [bx, by] = point(t + step), [adx, ady] = tangent(t), [bdx, bdy] = tangent(t + step);
    out.push([ax + k * adx, ay + k * ady, bx - k * bdx, by - k * bdy, bx, by]);
  }
  out[out.length - 1][4] = x2;
  out[out.length - 1][5] = y2;
  return out;
}

const f = n => {
  const v = +n.toFixed(3);
  return Object.is(v, -0) ? 0 : v;
};

export function normalizePath(d) {
  const tokens = tokenize(d);
  const out = [];
  let i = 0, command = '', x = 0, y = 0, startX = 0, startY = 0;
  /** Second control point of the previous C or S, and control point of the previous Q or T: S and T reflect them. */
  let lastCubic = null, lastQuad = null;
  const num = () => {
    const value = tokens[i++];
    if (typeof value !== 'number') throw Error('Expected a number in path ' + d);
    return value;
  };
  const flag = () => {
    const value = num();
    if (value !== 0 && value !== 1) throw Error('Arc flags must be 0 or 1 in path ' + d);
    return value;
  };
  const cubic = (x1, y1, x2, y2, x3, y3) => {
    out.push(`C${f(x1)} ${f(y1)} ${f(x2)} ${f(y2)} ${f(x3)} ${f(y3)}`);
    x = x3; y = y3;
  };
  while (i < tokens.length) {
    if (typeof tokens[i] === 'string') command = tokens[i++];
    else if (!command || /[Zz]/.test(command)) throw Error('Path data must start with a command: ' + d);
    const relative = command === command.toLowerCase();
    const ox = relative ? x : 0, oy = relative ? y : 0;
    switch (command.toUpperCase()) {
      case 'M':
        x = startX = num() + ox; y = startY = num() + oy;
        out.push(`M${f(x)} ${f(y)}`);
        command = relative ? 'l' : 'L';
        lastCubic = lastQuad = null;
        break;
      case 'L': case 'H': case 'V': {
        const upper = command.toUpperCase();
        const nx = upper === 'V' ? x : num() + ox, ny = upper === 'H' ? y : num() + oy;
        out.push(`L${f(nx)} ${f(ny)}`);
        x = nx; y = ny;
        lastCubic = lastQuad = null;
        break;
      }
      case 'C': {
        const x1 = num() + ox, y1 = num() + oy, x2 = num() + ox, y2 = num() + oy, x3 = num() + ox, y3 = num() + oy;
        cubic(x1, y1, x2, y2, x3, y3);
        lastCubic = [x2, y2]; lastQuad = null;
        break;
      }
      case 'S': {
        const [x1, y1] = lastCubic ? [2 * x - lastCubic[0], 2 * y - lastCubic[1]] : [x, y];
        const x2 = num() + ox, y2 = num() + oy, x3 = num() + ox, y3 = num() + oy;
        cubic(x1, y1, x2, y2, x3, y3);
        lastCubic = [x2, y2]; lastQuad = null;
        break;
      }
      case 'Q': case 'T': {
        const [qx, qy] = command.toUpperCase() === 'Q' ? [num() + ox, num() + oy]
          : lastQuad ? [2 * x - lastQuad[0], 2 * y - lastQuad[1]] : [x, y];
        const x3 = num() + ox, y3 = num() + oy;
        cubic(x + 2 / 3 * (qx - x), y + 2 / 3 * (qy - y), x3 + 2 / 3 * (qx - x3), y3 + 2 / 3 * (qy - y3), x3, y3);
        lastQuad = [qx, qy]; lastCubic = null;
        break;
      }
      case 'A': {
        const rx = num(), ry = num(), angle = num(), large = flag(), sweep = flag(), x3 = num() + ox, y3 = num() + oy;
        for (const segment of arcToCubics(x, y, rx, ry, angle, large, sweep, x3, y3)) cubic(...segment);
        x = x3; y = y3;
        lastCubic = lastQuad = null;
        break;
      }
      case 'Z':
        out.push('Z');
        x = startX; y = startY;
        lastCubic = lastQuad = null;
        break;
      default:
        throw Error('Unsupported path command ' + command);
    }
  }
  return out.join('');
}
