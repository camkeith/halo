// The live mark at the size of a stage (redesign-website D4): the thick hourglass as a vessel. The stone
// under it is the page's own image; this canvas draws only the gold. While the key is held the gold rises
// from the bottom with the loudness of the voice, under a liquid surface. On release it holds for 150 ms,
// drains, and runs once around the figure eight as a single tapered streak; then it settles in the lower
// lobe while the glass turns over. Those are the floating bar's own states (LiveMarkView), slower where
// the size asks for it. The frame loop runs only while something moves. No color is named here: the gold
// is the brand file's.
import live from '../../../../Design/Brand/Glyphs/halo-live.json';

/** Ms from release until the streak has closed its loop, when the sentence lands. */
export const WRITING = 1300;
const HOLD = 150; // the fill holds this long after release, as in the app
const TURN = 620;
const RIGHT = 160;
const LOWER_LOBE = 0.5;

// halo-mark-thick.svg: a 1024 box, the ribbon from 112 to 912, centered on 512. The live geometry is the
// same ribbon on a 28 unit canvas.
const BOX = 1024;
const TOP = 112;
const TALL = 800;
const SCALE = TALL / 18;

const STEPS = 96; // points per strand
const LENGTH = 0.36; // of the whole loop, streak head to the end of its tail
const WIDTH = 290; // wider than the ribbon, so the ribbon's own edges cut the streak
const NECK = 84; // the same at the crossing, where a wider streak would spill onto the other strand

export interface Hourglass {
  /** Starts listening. `voice` gives the loudness, 0 to 1, at a time in ms since the press. */
  press: (voice: (ms: number) => number) => void;
  release: () => void;
  /** Shows a still: empty, or the lower lobe full. */
  still: (full: boolean) => void;
  dispose: () => void;
}

type Mode = 'still' | 'listening' | 'writing' | 'turning';

const smooth = (x: number): number => {
  const t = Math.min(1, Math.max(0, x));
  return t * t * (3 - 2 * t);
};

/** The surface is three sloshing modes of a vessel, each a damped spring pushed by the voice. Rows are
 * the angular frequency (per second), the damping ratio and how hard a push moves it. */
const MODES = [
  [17, 0.22, 1],
  [25, 0.17, -1.15],
  [33, 0.15, 1.05],
] as const;

/** Evenly spaced points of one strand's centerline, in the 1024 box. */
function strand(d: string): Array<[number, number]> {
  const holder = document.createElement('div');
  holder.innerHTML = '<svg><path/></svg>';
  const path = holder.querySelector('path') as SVGPathElement;
  path.setAttribute('d', d);
  const length = path.getTotalLength();
  return Array.from({ length: STEPS }, (_, i) => {
    const p = path.getPointAtLength((i / STEPS) * length);
    return [512 + (p.x - 14) * SCALE, 512 + (p.y - 14) * SCALE];
  });
}

export function mountHourglass(canvas: HTMLCanvasElement, stone: readonly HTMLElement[], art: HTMLImageElement): Hourglass | null {
  const ctx = canvas.getContext('2d');
  if (!ctx) return null;
  const css = getComputedStyle(document.documentElement);
  const token = (name: string): number => {
    const v = css.getPropertyValue(name).trim();
    return parseFloat(v) * (/[\d.]s$/.test(v) ? 1000 : 1); // the minifier writes 120ms as .12s
  };
  const attack = token('--live-attack');
  const decay = token('--live-release');
  const crest = token('--live-surface-max-amplitude') / 18; // of the ribbon's height, as on the bar

  const sheet = () => document.createElement('canvas');
  const gold = sheet(); // the glossy mark at the canvas's own resolution
  const layer = sheet(); // the streak, one strand at a time
  const masks = [sheet(), sheet()]; // where each strand is in front
  const loop = [...strand(live.front), ...strand(live.back)];

  let size = 0;
  let mode: Mode = 'still';
  let since = 0; // ms into the mode
  let turned = -1; // ms into the half turn, or -1 while the glass is upright
  let righted = 0; // ms into drawing it upright again, once the next hold has begun
  let frame = 0;
  let last = 0;
  let voice: (ms: number) => number = () => 0;
  let heard = 0; // the loudness after the app's 15 ms attack and 120 ms release
  let fill = 0;
  let speed = 0;
  let from = 0; // the fill at release
  const slosh = MODES.map(() => [0, 0]);

  const fit = () => {
    const px = Math.round(canvas.clientWidth * Math.min(window.devicePixelRatio || 1, 2));
    if (!px || px === size || !art.naturalWidth) return;
    size = px;
    for (const c of [canvas, gold, layer, ...masks]) c.width = c.height = px;
    gold.getContext('2d')?.drawImage(art, 0, 0, px, px);
    [live.frontClip, live.backClip].forEach((clip, i) => {
      const m = masks[i].getContext('2d');
      if (!m) return;
      m.scale(px / BOX, px / BOX);
      m.fillRect(492, 90, 40, 160); // the two strands overlap where they meet, so no seam shows
      m.fillRect(492, 774, 40, 160);
      m.translate(512, 512);
      m.scale(SCALE, SCALE);
      m.translate(-14, -14);
      m.fill(new Path2D(clip));
    });
    draw();
  };

  /** The gold up to the liquid surface, inside the ribbon at `angle`. The surface stays level. `upright`
   * is how far the turned ribbon has faded back to the upright one. */
  const liquid = (angle: number, upright: number) => {
    if (fill <= 0.002) return;
    const k = size / BOX;
    ctx.save();
    ctx.beginPath();
    const n = 40;
    // Near an empty or a full ribbon the surface has no room to move.
    const room = smooth(fill / 0.08) * smooth((1 - fill) / 0.08);
    const limit = crest * TALL * room;
    for (let i = 0; i <= n; i++) {
      const u = i / n; // across the ribbon's own width
      const wave = slosh.reduce((sum, [q], m) => sum + q * Math.cos((m + 1) * Math.PI * u), 0);
      const y = TOP + (1 - fill) * TALL - limit * Math.tanh(wave);
      if (i === 0) ctx.moveTo(0, y * k);
      ctx.lineTo((232 + 560 * u) * k, y * k);
      if (i === n) ctx.lineTo(size, y * k);
    }
    ctx.lineTo(size, size);
    ctx.lineTo(0, size);
    ctx.clip();
    ctx.translate(size / 2, size / 2);
    ctx.rotate(angle);
    ctx.drawImage(gold, -size / 2, -size / 2);
    if (upright > 0) {
      ctx.rotate(-angle);
      ctx.globalAlpha = upright;
      ctx.drawImage(gold, -size / 2, -size / 2);
    }
    ctx.restore();
  };

  /** One streak whose head is at `head` loops, `shown` of its length drawn. */
  const streak = (head: number, shown: number) => {
    const l = layer.getContext('2d');
    if (!l) return;
    const count = loop.length;
    const tail = Math.round(LENGTH * count);
    masks.forEach((mask, side) => {
      l.setTransform(1, 0, 0, 1, 0, 0);
      l.globalCompositeOperation = 'source-over';
      l.clearRect(0, 0, size, size);
      l.scale(size / BOX, size / BOX);
      l.lineCap = 'round';
      for (let i = Math.max(0, Math.ceil(tail * (1 - shown))); i < tail; i++) {
        const at = head * count - (tail - i);
        const index = ((Math.floor(at) % count) + count) % count;
        // This strand, and a little past each end of it, but never the other strand's crossing.
        const along = (index - side * STEPS + count + STEPS / 4) % count;
        if (along > STEPS * 1.5) continue;
        const mix = at - Math.floor(at);
        const [a, b, c] = [0, 1, 2].map((step) => loop[(index + step) % count]);
        const clear = smooth(Math.abs((index % STEPS) / STEPS - 0.5) / 0.26);
        l.lineWidth = Math.max(0.5, (NECK + (WIDTH - NECK) * clear) * (i / tail) ** 0.85);
        l.beginPath();
        l.moveTo(a[0] + (b[0] - a[0]) * mix, a[1] + (b[1] - a[1]) * mix);
        l.lineTo(b[0] + (c[0] - b[0]) * mix, b[1] + (c[1] - b[1]) * mix);
        l.stroke();
      }
      l.setTransform(1, 0, 0, 1, 0, 0);
      l.globalCompositeOperation = 'destination-in';
      l.drawImage(mask, 0, 0);
      l.globalCompositeOperation = 'source-in';
      l.drawImage(gold, 0, 0);
      ctx.drawImage(layer, 0, 0);
    });
  };

  const draw = () => {
    ctx.clearRect(0, 0, size, size);
    const angle = turned < 0 ? 0 : Math.PI * smooth(turned / TURN);
    const upright = turned < 0 ? 1 : righted / RIGHT;
    stone[0].style.transform = angle ? `rotate(${angle}rad)` : '';
    stone[1].style.opacity = angle ? String(upright) : '';
    liquid(angle, angle ? upright : 0);
    if (mode === 'writing' && since > HOLD) {
      // It leaves the bottom as the gold drains, goes once around and pours into the lower lobe.
      const t = (since - HOLD) / (WRITING - HOLD);
      const eased = t < 1 ? t * (1.25 - 0.25 * t) : 1;
      streak(0.5 + eased, Math.min(1, t * 4) * (1 - smooth((t - 0.86) / 0.14)));
    }
  };

  const step = (dt: number) => {
    since += dt * 1000;
    if (turned >= 0 && turned < TURN) turned += dt * 1000;
    else if (turned >= TURN && mode === 'listening') {
      // The ribbon is not quite the same shape upside down, so the next hold fades it upright.
      righted += dt * 1000;
      if (righted >= RIGHT) turned = -1;
    }
    let push = 0;
    if (mode === 'listening') {
      const x = voice(since);
      heard += (x - heard) * (1 - Math.exp((-dt * 1000) / (x > heard ? attack : decay)));
      // The gold has weight: it follows the loudness as a spring, a little late and a little past it.
      const target = 0.14 + 0.78 * heard;
      const pull = (target - fill) * 130 - speed * 14;
      speed += pull * dt;
      fill = Math.min(1, Math.max(0, fill + speed * dt));
      push = pull;
    } else if (mode === 'writing') {
      const out = smooth((since - HOLD) / 420);
      const back = smooth((since - WRITING + 260) / 420);
      const next = from * (1 - out) + LOWER_LOBE * back;
      push = since < HOLD ? 0 : ((next - fill) / dt) * 6;
      fill = next;
    } else if (mode === 'turning') {
      fill += (LOWER_LOBE - fill) * (1 - Math.exp(-dt * 14));
      push = since < TURN ? Math.sin((since / TURN) * 2 * Math.PI) * 26 : 0;
    }
    MODES.forEach(([w, damping, gain], m) => {
      const s = slosh[m];
      s[1] += (push * gain * 2.4 - w * w * s[0] - 2 * damping * w * s[1]) * dt;
      s[0] += s[1] * dt;
    });
  };

  const tick = (now: number) => {
    // Small equal steps, so a dropped frame or a 120 Hz screen changes nothing.
    let left = Math.min(0.05, (now - last) / 1000);
    last = now;
    while (left > 0) {
      step(Math.min(left, 1 / 240));
      left -= 1 / 240;
    }
    if (mode === 'writing' && since >= WRITING) {
      enter('turning');
      turned = righted = 0;
    }
    draw();
    const calm = slosh.every(([q, v]) => Math.abs(q) < 0.01 && Math.abs(v) < 0.2);
    if (mode === 'turning' && since > TURN && calm) rest();
    else frame = requestAnimationFrame(tick);
  };
  const run = () => {
    if (frame) return;
    last = performance.now();
    frame = requestAnimationFrame(tick);
  };
  const enter = (next: Mode) => {
    mode = next;
    since = 0;
  };
  const rest = () => {
    cancelAnimationFrame(frame);
    frame = 0;
    enter('still');
    speed = heard = 0;
    for (const s of slosh) s[0] = s[1] = 0;
    draw();
  };
  const still = (full: boolean) => {
    fill = full ? LOWER_LOBE : 0;
    turned = -1;
    rest();
  };

  const resize = new ResizeObserver(fit);
  resize.observe(canvas);
  art.addEventListener('load', fit);
  fit();

  return {
    press: (v) => {
      voice = v;
      enter('listening');
      run();
    },
    release: () => {
      from = fill;
      speed = 0;
      enter('writing');
      run();
    },
    still,
    dispose: () => {
      still(true);
      resize.disconnect();
      art.removeEventListener('load', fit);
      for (const s of stone) s.removeAttribute('style');
    },
  };
}
