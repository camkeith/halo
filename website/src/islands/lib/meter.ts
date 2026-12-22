// The live mark's level (add-website D42): a scripted envelope passed through a one-pole follower
// (15 ms attack, 120 ms release), sampled every 35 ms and baked into one keyframe track.
import type { MotionTokens, Point } from './timeline';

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

/** A point on a demonstration's scripted level: the time in ms, the level, and whether the segment
 * that arrives at it is Listening. A still segment (the release drain, the hold, Ready) keeps the
 * flat edge the app draws while its display link is stopped. */
export type LevelPoint = readonly [ms: number, level: number, listening?: boolean];

/** The Listening level from `ms` for `duration`: the scripted loudness through the follower, mapped
 * to 0.26 (a quiet syllable, low in the lower lobe) to 0.92 (loud, high in the upper lobe), ending
 * at `last`. */
export function levelTrack(ms: number, duration: number, last = STEP_LEVEL): LevelPoint[] {
  const ys = levels(duration, 0);
  return ys.map((y, i): LevelPoint => [
    ms + Math.min(i * SAMPLE, duration),
    i === ys.length - 1 ? last : 0.12 + 0.8 * y,
    true,
  ]);
}

// The Listening fill's liquid top edge (update-website-live-mark-surface D1, D2), the app's
// LiquidSurface rule sampled into keyframes. The wave follows how fast the level moves, not the
// level, so speech laps and a held level is flat. Pure: the script is sampled once and the browser
// then plays an ordinary clip-path track, so the site still runs no frame loop.

/** Milliseconds between samples of the surface rule: 60 a second (D1). */
const STEP = 1000 / 60;
/** Points across the top of the polygon. 17 over 1.5 cycles keep a straight segment within 5 percent
 * of the sine's amplitude (D2). Every keyframe uses these and the two bottom corners, because
 * `polygon()` interpolates only between equal point counts. */
const TOP = 17;
const XS = Array.from({ length: TOP }, (_, i) => `${((100 * i) / (TOP - 1)).toFixed(2)}%`);

/** The ribbon revealed from the bottom up to `l`, with a sine of `amplitude` (a fraction of the box)
 * on its top edge. `amplitude` 0 is the flat edge, the same polygon with equal heights. */
function surface(l: number, amplitude: number, phase: number, cycles: number): string {
  const top = 1 - l;
  const edge = XS.map((x, i) => {
    const u = i / (TOP - 1);
    const y = top - amplitude * Math.sin(2 * Math.PI * cycles * u - phase);
    return `${x} ${(100 * y).toFixed(2)}%`;
  });
  return `polygon(${edge.join(', ')}, 100% 100%, 0% 100%)`;
}

/** Turns a scripted level track into one `clip-path` track with the app's liquid edge (D1). The
 * first and last keyframes are flat: the first is the start frame hydration shows, and the last is
 * the still the CSS keeps when the step ends. A still segment keeps the timeline's default curve. */
export function surfacePoints(track: readonly LevelPoint[], m: MotionTokens): Point[] {
  const s = m.surface;
  // The maximum is quoted in points on the bar's own ribbon, so as a fraction of the box it is the
  // maximum over that ribbon's height, whatever size the box is drawn at.
  const ceiling = s.maxAmplitude / s.canvas;
  const turn = 2 * Math.PI;
  let swell = 0;
  let phase = 0;
  let followed: number | undefined;
  const out: Point[] = [];
  /** A keyframe, as `amplitude` 0 for a flat edge. A sample and the scripted point it meets land on
   * the same instant; the later state wins there, and the first keyframe is never overwritten (D3). */
  const emit = (at: number, l: number, amplitude: number, ease: Point[2] | null = 'linear') => {
    const value = surface(l, Math.max(0, Math.min(amplitude, l, 1 - l)), phase, s.cycles);
    const previous = out[out.length - 1];
    if (previous && at <= previous[0] + 0.5) {
      if (out.length > 1) out[out.length - 1] = [previous[0], value, ease ?? undefined];
      return;
    }
    out.push([at, value, ease ?? undefined]);
  };
  const flat = (at: number, l: number) => emit(at, l, 0);
  const wave = (at: number, l: number) => emit(at, l, swell * ceiling);
  /** One sample of the app's rule. The first after a still segment only records the level. */
  const advance = (l: number, dt: number) => {
    if (followed === undefined) {
      followed = l;
      return;
    }
    const previous = followed;
    const next = previous + (l - previous) * (1 - Math.exp(-dt / s.rateWindow));
    followed = next;
    const rate = (1000 * Math.abs(next - previous)) / dt;
    const target = Math.min(Math.max((rate - s.deadRate) / (s.fullRate - s.deadRate), 0), 1);
    swell += (target - swell) * (1 - Math.exp(-dt / (target > swell ? s.attack : s.decay)));
    if (swell < s.flatRatio) {
      if (target < s.flatRatio) swell = 0;
    } else {
      phase = (phase + (turn * s.cycles * s.driftWidthsPerSecond * dt) / 1000) % turn;
    }
  };

  flat(track[0][0], track[0][1]);
  // The samples run on one grid of STEP across every Listening segment in a row, so a scripted point
  // never shortens a step; a still segment restarts it, as the app's link does.
  let at = track[0][0];
  for (let i = 1; i < track.length; i++) {
    const [t0, l0] = track[i - 1];
    const [t1, l1, listening] = track[i];
    if (!listening || t1 <= t0) {
      swell = 0;
      phase = 0;
      followed = undefined;
      at = t1;
      // The release drain and the Ready fill ease out, as before the liquid edge.
      emit(t1, l1, 0, null);
      continue;
    }
    while (at + STEP < t1 - 0.5) {
      at += STEP;
      const l = l0 + ((l1 - l0) * (at - t0)) / (t1 - t0);
      const lapping = swell >= s.flatRatio;
      advance(l, STEP);
      // One keyframe per sample while the edge is a wave, and the sample it settles on, so the edge
      // is flat within the app's bound and not only by the next scripted point.
      if (swell >= s.flatRatio) wave(at, l);
      else if (lapping) flat(at, l);
    }
    if (i === track.length - 1 || swell < s.flatRatio) flat(t1, l1);
    else wave(t1, l1);
  }
  return out;
}
