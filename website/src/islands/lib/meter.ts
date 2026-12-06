// The level meter and the hourglass (add-website D10, D42). The hero mark is three stacked copies:
// a ghost and two lobes. While the key is held, the gold rises from the bottom of the ribbon.
// The level is a scripted envelope passed through a one-pole follower (15 ms attack, 120 ms
// release), sampled every 35 ms and baked into one keyframe track per lobe.
import type { Point, Timeline, Target } from './timeline';

/** Where the gold sits inside the clipped box, as a percent from the top or bottom edge: 0 for
 * the small marks (drawn at 128 percent), 10.9 for the thick hero mark (112 to 912 of 1024). */
export type Edge = number;

const WAIST = 49.8; // a 0.4 percent overlap at the waist, so the lobes never show a seam

/** The upper lobe at a level from 0 (empty, at the waist) to 1 (full). */
export const upper = (level: number, edge: Edge): string =>
  `inset(${(50.2 - level * (50.2 - edge)).toFixed(2)}% 0% ${WAIST}% 0%)`;
/** The lower lobe at a level, revealed from the waist down. */
export const lower = (level: number, edge: Edge): string =>
  `inset(${WAIST}% 0% ${(50.2 - level * (50.2 - edge)).toFixed(2)}% 0%)`;
/** The lower lobe filling from the bottom (processing): 0 empty at the bottom, 1 full. */
export const fill = (level: number, edge: Edge): string =>
  `inset(${(100 - edge - level * (50.2 - edge)).toFixed(2)}% 0% 0% 0%)`;

/** Percent from the top where a bottom-up fill of the whole ribbon stops. 0 is empty at the
 * gold's bottom edge, 1 reaches the gold's top edge. */
function waterline(fillAmount: number, edge: Edge): number {
  const clamped = Math.min(1, Math.max(0, fillAmount));
  return 100 - edge - clamped * (100 - 2 * edge);
}

/** The upper lobe of a voice level that rises from the bottom. Empty until the level crosses
 * the waist, then revealed upward. */
export function risingUp(fillAmount: number, edge: Edge): string {
  const line = waterline(fillAmount, edge);
  if (line >= 50.2) return `inset(50.20% 0% ${WAIST}% 0%)`;
  return `inset(${line.toFixed(2)}% 0% ${WAIST}% 0%)`;
}

/** The lower lobe of a voice level that rises from the bottom. Full once the level passes
 * the waist. */
export function risingLow(fillAmount: number, edge: Edge): string {
  const line = Math.max(WAIST, waterline(fillAmount, edge));
  return `inset(${line.toFixed(2)}% 0% 0% 0%)`;
}

const SAMPLE = 35;
const ATTACK = 15;
const RELEASE = 120;

/** A deterministic speech-like level, sampled every 35 ms: syllables about 170 ms apart with a
 * scripted loudness, then the follower. The high band adds a faster ripple, so the two lobes
 * breathe differently. Ends at `last`, the stepped frame the CSS shows at rest. */
export function levels(duration: number, band: 'low' | 'high', last: number): number[] {
  const out: number[] = [];
  let y = 0;
  const n = Math.max(2, Math.round(duration / SAMPLE));
  for (let i = 0; i <= n; i++) {
    const t = i * SAMPLE;
    const syllable = (t % 170) / 170;
    const loud = 0.55 + 0.4 * Math.abs(Math.sin(Math.floor(t / 170) * 2.3 + (band === 'low' ? 0.4 : 1.7)));
    let x = syllable < 0.6 ? loud * Math.sin((syllable / 0.6) * Math.PI) : 0.12;
    if (band === 'high') x *= 0.75 + 0.25 * Math.sin(t / 23);
    const tau = x > y ? ATTACK : RELEASE;
    y += (x - y) * (1 - Math.exp(-SAMPLE / tau));
    out.push(Math.min(1, Math.max(0.18, y)));
  }
  out[out.length - 1] = last;
  return out;
}

/** One bottom-up voice level per sample: quiet speech stays in the lower lobe, loud speech
 * crosses the waist. Ends at `last` (0 empty, 1 the top of the ribbon). */
function voiceFills(duration: number, last: number): number[] {
  const ys = levels(duration, 'low', 0);
  return ys.map((y, i) => (i === ys.length - 1 ? last : 0.22 + 0.7 * y));
}

/** A whole push-to-talk cycle on a mark. While the key is held the gold rises from the bottom
 * with the voice. On release the upper lobe finishes, the lower lobe drains, and the truthful
 * processing fill runs from the bottom for the rest of `latency` (D10, the hourglass).
 * Returns the time the fill completes. */
export function hourglass(
  t: Timeline,
  up: Target,
  low: Target,
  edge: Edge,
  o: { from: number; release: number; latency: number; before?: Point[] },
): number {
  const { from, release, latency } = o;
  const drawn = from + t.m.drawOn;
  const listen = release - drawn;
  const before = o.before ?? [];
  const fills = voiceFills(listen, STEP_LEVEL);
  const first = fills[0] ?? STEP_LEVEL;
  const samples = fills.slice(1).map((level, i): [number, number] => [drawn + Math.min((i + 1) * SAMPLE, listen), level]);
  const heard = samples.filter(([ms]) => ms < release);
  const done = release + latency;
  t.track(up, 'clipPath', [
    ...before.map(([ms, v]): Point => [ms, risingUp(Number(v), edge)]),
    [from, risingUp(0, edge)],
    [drawn, risingUp(first, edge)],
    ...heard.map(([ms, level]): Point => [ms, risingUp(level, edge), 'linear']),
    [release, risingUp(STEP_LEVEL, edge)],
    [release + t.m.stamp, upper(1, edge)],
  ]);
  t.track(low, 'clipPath', [
    ...before.map(([ms, v]): Point => [ms, risingLow(Number(v), edge)]),
    [from, risingLow(0, edge)],
    [drawn, risingLow(first, edge)],
    ...heard.map(([ms, level]): Point => [ms, risingLow(level, edge), 'linear']),
    [release, risingLow(STEP_LEVEL, edge)],
    [release + t.m.quick, lower(0, edge)],
    [release + 150, fill(0, edge), 'linear'],
    [done, fill(1, edge), 'linear'],
  ]);
  return done;
}

// The live mark's level (D42): the hourglass fills from the bottom like a gauge, its height the
// voice's loudness, so quiet speech fills the lower lobe and loud speech rises through the waist.
// The level box is the mark's height, so 0.5 is the waist.

/** The ribbon revealed from the bottom up to `l` (0 empty, 0.5 the waist, 1 full). */
export const level = (l: number): string => `inset(${((1 - l) * 100).toFixed(2)}% 0% 0% 0%)`;
/** The ribbon drawn on from the waist outward to `l` (Warming up). */
export const fromWaist = (l: number): string => {
  const e = (50 * (1 - l)).toFixed(2);
  return `inset(${e}% 0% ${e}% 0%)`;
};
/** The still level: the strip, the paused freeze and the stepped frame under Reduce Motion. */
export const STEP_LEVEL = 0.62;

/** The level track from `ms` for `duration`: the scripted loudness through the follower, mapped
 * to 0.26 (a quiet syllable, low in the lower lobe) to 0.92 (loud, high in the upper lobe), ending
 * at `last`. */
export function levelPoints(ms: number, duration: number, last = STEP_LEVEL): Point[] {
  const ys = levels(duration, 'low', 0);
  return ys.map((y, i): Point => [
    ms + Math.min(i * SAMPLE, duration),
    level(i === ys.length - 1 ? last : 0.12 + 0.8 * y),
    'linear',
  ]);
}
