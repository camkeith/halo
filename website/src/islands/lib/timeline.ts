// The motion vocabulary and the timeline runner of the demonstrations (add-website D10, D31).
// Durations and curves are read once from the tokens.css custom properties; each step is one call
// of Motion's animate (motion/react-mini, the Web Animations build), created paused so the first
// keyframe is the start frame, and played together. No frame loop and no scroll listener.
import type { useAnimate } from 'motion/react-mini';

type AnimateFn = ReturnType<typeof useAnimate>[1];
type Controls = ReturnType<AnimateFn>;

export type Bezier = [number, number, number, number];
export type Ease = Bezier | 'linear';
/** A keyframe on a track: the time in ms from the start of the timeline, the value, and the
 * curve of the segment that arrives at it (ease-out when omitted). */
export type Point = readonly [ms: number, value: number | string, ease?: Ease];

/** The Listening fill's liquid top edge, from the generated `--live-surface-*` properties
 * (update-live-mark-surface D10, this change's D4). Times are in ms, rates in ribbon heights per
 * second, `maxAmplitude` in points on the `canvas` point ribbon, so every number is read, never
 * copied. */
export interface SurfaceTokens {
  maxAmplitude: number;
  canvas: number;
  rateWindow: number;
  deadRate: number;
  fullRate: number;
  attack: number;
  decay: number;
  flatRatio: number;
  cycles: number;
  driftWidthsPerSecond: number;
}

export interface MotionTokens {
  stamp: number;
  quick: number;
  land: number;
  drawOn: number;
  snap: number;
  turn: number;
  fade: number;
  out: Bezier;
  inOut: Bezier;
  surface: SurfaceTokens;
}

let cached: MotionTokens | undefined;

/** Reads the motion tokens from tokens.css once (D10). */
export function motionTokens(): MotionTokens {
  if (cached) return cached;
  const css = getComputedStyle(document.documentElement);
  // The build's CSS minifier rewrites 140ms as .14s, so read the unit.
  const ms = (name: string) => {
    const v = css.getPropertyValue(name).trim();
    return parseFloat(v) * (v.endsWith('ms') ? 1 : 1000);
  };
  const num = (name: string) => {
    const v = parseFloat(css.getPropertyValue(name));
    if (Number.isNaN(v)) throw new Error(`${name} is not a number`);
    return v;
  };
  const bezier = (name: string): Bezier => {
    const n = css.getPropertyValue(name).match(/-?[\d.]+/g)?.map(Number) ?? [];
    if (n.length !== 4) throw new Error(`${name} is not a cubic-bezier`);
    return [n[0], n[1], n[2], n[3]];
  };
  cached = {
    stamp: ms('--dur-stamp'),
    quick: ms('--dur-quick'),
    land: ms('--dur-land'),
    drawOn: ms('--dur-draw-on'),
    snap: ms('--dur-snap'),
    turn: ms('--dur-turn'),
    fade: ms('--dur-reduce-motion-fade'),
    out: bezier('--ease-out'),
    inOut: bezier('--ease-in-out'),
    surface: {
      maxAmplitude: num('--live-surface-max-amplitude'),
      canvas: num('--bar-mark'),
      rateWindow: ms('--live-surface-rate-window'),
      deadRate: num('--live-surface-dead-rate'),
      fullRate: num('--live-surface-full-rate'),
      attack: ms('--live-surface-attack'),
      decay: ms('--live-surface-decay'),
      flatRatio: num('--live-surface-flat-ratio'),
      cycles: num('--live-surface-cycles'),
      driftWidthsPerSecond: num('--live-surface-drift-widths-per-second'),
    },
  };
  return cached;
}

export type Target = string | Element | Element[];

/** One demonstration's timeline: tracks (one Motion animation per element and property, so no
 * call ever interrupts another on the same property) and timed callbacks for digit swaps. */
export class Timeline {
  readonly m = motionTokens();
  readonly touched = new Set<Element>();
  private anims: Controls[] = [];
  private events: Array<[number, () => void]> = [];
  private timers: number[] = [];
  private length = 0;

  constructor(
    private readonly animate: AnimateFn,
    readonly root: HTMLElement,
  ) {}

  els(target: Target): Element[] {
    if (typeof target === 'string') return Array.from(this.root.querySelectorAll(target));
    return Array.isArray(target) ? target : [target];
  }

  /** Animates one property of each target through the points. */
  track(target: Target, prop: string, points: readonly Point[]): void {
    const t0 = points[0][0];
    const t1 = points[points.length - 1][0];
    const duration = Math.max(t1 - t0, 1);
    const times = points.map((p) => (p[0] - t0) / duration);
    const ease = points.slice(1).map((p) => p[2] ?? this.m.out);
    for (const el of this.els(target)) {
      const options = { delay: t0 / 1000, duration: duration / 1000, times, ease, autoplay: false };
      this.anims.push(this.animate(el, { [prop]: points.map((p) => p[1]) }, options));
      this.touched.add(el);
    }
    this.length = Math.max(this.length, t1);
  }

  /** Runs a callback at a time (digit swaps); cleared on cancel. */
  at(ms: number, fn: () => void): void {
    this.events.push([ms, fn]);
    this.length = Math.max(this.length, ms);
  }

  get end(): number {
    return this.length;
  }

  play(): Promise<unknown> {
    for (const a of this.anims) a.play();
    for (const [ms, fn] of this.events) this.timers.push(window.setTimeout(fn, ms));
    const last = new Promise((resolve) => this.timers.push(window.setTimeout(resolve, this.length)));
    return Promise.all([last, ...this.anims.map((a) => a.finished)]);
  }

  /** Stops everything at once; the caller then shows an end frame. */
  cancel(): void {
    for (const a of this.anims) a.cancel();
    for (const t of this.timers) window.clearTimeout(t);
    this.anims = [];
    this.timers = [];
  }

  /** Done means clean: no animation, no timer and no inline style left behind. */
  clean(): void {
    this.cancel();
    for (const el of this.touched) el.removeAttribute('style');
  }
}

// Point builders for the D10 presets. Each returns the points of one property.

/** Opacity from 0 to 1 (rise, stamp, swap-in). */
export const fadeIn = (ms: number, d: number, ease?: Ease): Point[] => [
  [ms, 0],
  [ms + d, 1, ease],
];
/** Opacity from 1 to 0 (swap-out, land). */
export const fadeOut = (ms: number, d: number, ease?: Ease): Point[] => [
  [ms, 1],
  [ms + d, 0, ease],
];
/** Fades in, holds, and fades out (elements that only exist while a demo plays). */
export const flash = (ms: number, d: number, until: number, d2: number): Point[] => [
  [ms, 0],
  [ms + d, 1],
  [until, 1],
  [until + d2, 0],
];

/** rise: opacity and a 2 px lift; returns both tracks. */
export function rise(t: Timeline, target: Target, ms: number, d = t.m.quick): void {
  t.track(target, 'opacity', fadeIn(ms, d));
  t.track(target, 'transform', [
    [ms, 'translateY(2px)'],
    [ms + d, 'none'],
  ]);
}

/** stamp: scale 1.04 to 1 with opacity over the stamp duration (hallmarks, anchors). */
export function stamp(t: Timeline, target: Target, ms: number): void {
  t.track(target, 'opacity', fadeIn(ms, t.m.stamp));
  t.track(target, 'transform', [
    [ms, 'scale(1.04)'],
    [ms + t.m.stamp, 'none'],
  ]);
}

/** Reveals elements one after another (words, chunks or characters) with opacity. */
export function reveal(t: Timeline, target: Target, ms: number, step: number, d = t.m.quick): number {
  const els = t.els(target);
  els.forEach((el, i) => t.track(el, 'opacity', fadeIn(ms + i * step, d)));
  return ms + Math.max(els.length - 1, 0) * step;
}

/** wipe: a clip from left to right (strikes and hairlines drawn as boxes). */
export const wipeIn = (ms: number, d: number): Point[] => [
  [ms, 'inset(0% 100% 0% 0%)'],
  [ms + d, 'inset(0% 0% 0% 0%)'],
];
