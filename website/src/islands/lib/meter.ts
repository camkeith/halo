// The live mark's level (add-website D42): a scripted envelope passed through a one-pole follower
// (15 ms attack, 120 ms release), sampled every 35 ms and baked into one keyframe track.
import type { Point } from './timeline';

const SAMPLE = 35;
const ATTACK = 15;
const RELEASE = 120;

/** A deterministic speech-like level, sampled every 35 ms: syllables about 170 ms apart with a
 * scripted loudness, then the follower. Ends at `last`, the stepped frame the CSS shows at rest. */
function levels(duration: number, last: number): number[] {
  const out: number[] = [];
  let y = 0;
  const n = Math.max(2, Math.round(duration / SAMPLE));
  for (let i = 0; i <= n; i++) {
    const t = i * SAMPLE;
    const syllable = (t % 170) / 170;
    const loud = 0.55 + 0.4 * Math.abs(Math.sin(Math.floor(t / 170) * 2.3 + 0.4));
    const x = syllable < 0.6 ? loud * Math.sin((syllable / 0.6) * Math.PI) : 0.12;
    const tau = x > y ? ATTACK : RELEASE;
    y += (x - y) * (1 - Math.exp(-SAMPLE / tau));
    out.push(Math.min(1, Math.max(0.18, y)));
  }
  out[out.length - 1] = last;
  return out;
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
  const ys = levels(duration, 0);
  return ys.map((y, i): Point => [
    ms + Math.min(i * SAMPLE, duration),
    level(i === ys.length - 1 ? last : 0.12 + 0.8 * y),
    'linear',
  ]);
}
