// The level meter and the hourglass (add-website D10). The mark is three stacked copies: a ghost
// and two lobes, each lobe revealed by a clip-path inset from the waist outward (K4). The level
// is a scripted envelope passed through a one-pole follower (15 ms attack, 120 ms release),
// sampled every 35 ms and baked into one keyframe track per lobe.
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

/** The points of one lobe's meter track from `ms` for `duration`. */
export function meterPoints(ms: number, duration: number, band: 'low' | 'high', edge: Edge, last: number): Point[] {
  const lobe = band === 'low' ? upper : lower;
  return levels(duration, band, last).map((l, i): Point => [ms + Math.min(i * SAMPLE, duration), lobe(l, edge), 'linear']);
}

/** The level of the static stepped frame (Reduce Motion, the strip and step 1's rest frame). */
export const STEP_UP = 0.56;
export const STEP_LOW = 0.36;

/** A whole push-to-talk cycle on a mark: draw on from the waist, the meter, then the release
 * (upper winds to full, lower drains to its ghost) and the truthful processing fill, which
 * starts 150 ms after release and runs for the rest of `latency` (D10, the hourglass).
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
  const meterUp = meterPoints(drawn, listen, 'low', edge, STEP_UP).slice(1);
  const meterLow = meterPoints(drawn, listen, 'high', edge, STEP_LOW).slice(1);
  const done = release + latency;
  t.track(up, 'clipPath', [
    ...before.map(([ms, v]): Point => [ms, upper(Number(v), edge)]),
    [from, upper(0, edge)],
    [drawn, upper(0.5, edge)],
    ...meterUp.filter((p) => p[0] < release),
    [release, upper(STEP_UP, edge)],
    [release + t.m.stamp, upper(1, edge)],
  ]);
  t.track(low, 'clipPath', [
    ...before.map(([ms, v]): Point => [ms, lower(Number(v), edge)]),
    [from, lower(0, edge)],
    [drawn, lower(0.4, edge)],
    ...meterLow.filter((p) => p[0] < release),
    [release, lower(STEP_LOW, edge)],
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
