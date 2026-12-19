// useDemo: arming, playing, finishing and replaying one demonstration island (add-website D10, D31).
// The server render is the end frame. After hydration, with Reduce Motion off and the plate still
// short of its play threshold, the island arms: its timeline is built paused, so the first
// keyframes are the start frame. It plays when min(0.4 x plate height, 0.9 x viewport height) is
// visible, resets only when it leaves view completely before it finished, and on finish cancels
// everything and shows the end frame with nothing attached (Done means clean).
import { useEffect, useRef, useState, type ReactNode } from 'react';
import { flushSync } from 'react-dom';
import { useAnimate } from 'motion/react-mini';
import { Timeline } from './timeline';

export interface DemoConfig {
  /** Names the demonstration in the corner control's accessible name. */
  name: string;
  /** Builds the timeline of step `step` (1-based) from the end frame of step - 1. */
  build: (t: Timeline, step: number) => void;
  /** Number of steps, played in sequence with a short gap (default 1). */
  steps?: number;
  /** Sets React state to the start frame of `step` (0 is the start of the demo). */
  onStep?: (step: number) => void;
  /** The step it starts from when it comes into view (default 1), for a first step whose start frame says
   * little. Replay and the loop start from step 1. */
  first?: number;
  /** When true, replay from step 1 after a natural finish while still in view. Skip parks on the end frame until Replay. */
  loop?: boolean;
}

export interface Demo {
  scope: ReturnType<typeof useAnimate<HTMLDivElement>>[0];
  hydrated: boolean;
  playing: boolean;
  /** Runs a visitor action, finishing the demo first if it is still playing. */
  act: (fn: () => void) => void;
  /** The corner control: Skip while playing, Replay when done (hidden under Reduce Motion). */
  control: ReactNode;
  /** Plays `step` from its start frame at once, for a control that starts a part of the demonstration. */
  playStep: (step: number) => void;
  /** True once motion is allowed and the island is armed or has played. */
  motion: () => boolean;
}

const GAP = 450;

/** The plate a demonstration belongs to (its figure, or the stage plate in the bar section). */
function plateOf(root: HTMLElement): HTMLElement {
  return root.closest<HTMLElement>('.plate') ?? root;
}

function meetsThreshold(plate: HTMLElement): boolean {
  const r = plate.getBoundingClientRect();
  const visible = Math.min(r.bottom, window.innerHeight) - Math.max(r.top, 0);
  return visible >= Math.min(0.4 * r.height, 0.9 * window.innerHeight) - 1;
}

export function useDemo(cfg: DemoConfig): Demo {
  const [scope, animate] = useAnimate<HTMLDivElement>();
  const [hydrated, setHydrated] = useState(false);
  const [playing, setPlaying] = useState(false);
  const cfgRef = useRef(cfg);
  cfgRef.current = cfg;
  const api = useRef<Omit<Demo, 'scope' | 'hydrated' | 'playing' | 'control'> & { control: () => void }>(null);

  // Live controls (anchors as buttons, range inputs) render after hydration; arming waits for that
  // render, so every track targets the elements that stay.
  useEffect(() => setHydrated(true), []);

  useEffect(() => {
    const root = scope.current;
    if (!root || !hydrated) return;
    const steps = cfgRef.current.steps ?? 1;
    const first = cfgRef.current.first ?? 1;
    const plate = plateOf(root);
    let phase: 'end' | 'armed' | 'playing' = 'end';
    let tl: Timeline | null = null;
    let gen = 0;
    let armed = false;
    let gone = false;
    /** Skip finishes without looping; Replay clears this and starts again. */
    let holdEnd = false;
    const mq = window.matchMedia('(prefers-reduced-motion: reduce)');

    const setStep = (k: number) => {
      root.dataset.step = String(k);
    };
    const clean = () => {
      tl?.clean();
      tl = null;
    };
    const state = (p: typeof phase) => {
      phase = p;
      root.classList.toggle('is-playing', p === 'playing');
      setPlaying(p === 'playing');
    };

    /** Shows the end frame of `k` (steps, or the whole demo) with nothing attached. */
    const show = (k: number, more = false) => {
      gen++;
      flushSync(() => cfgRef.current.onStep?.(k));
      clean();
      setStep(k);
      root.classList.toggle('is-done', k === steps);
      if (!more) state('end');
    };
    const finish = () => show(steps);

    /** Builds step `k` paused from the end frame of k - 1, so its first keyframes show. */
    const arm = (k: number) => {
      gen++;
      clean();
      flushSync(() => cfgRef.current.onStep?.(k - 1));
      setStep(k - 1);
      root.classList.remove('is-done');
      root.classList.add('is-armed');
      armed = true;
      tl = new Timeline(animate, root);
      cfgRef.current.build(tl, k);
      state('armed');
    };

    const run = async (k: number) => {
      try {
        if (phase !== 'armed') arm(k);
        const mine = gen;
        state('playing');
        await tl?.play();
        if (mine !== gen) return;
        if (k >= steps) {
          show(k);
          const loopGen = gen;
          if (
            cfgRef.current.loop &&
            !holdEnd &&
            !mq.matches &&
            meetsThreshold(plate)
          ) {
            await new Promise((resolve) => window.setTimeout(resolve, GAP));
            if (loopGen !== gen || holdEnd || !meetsThreshold(plate)) return;
            arm(1);
            void run(1);
          }
          return;
        }
        show(k, true);
        await new Promise((resolve) => window.setTimeout(resolve, GAP));
        if (mine + 1 !== gen) return;
        arm(k + 1);
        void run(k + 1);
      } catch {
        finish();
      }
    };

    const io = new IntersectionObserver(
      (entries) => {
        for (const e of entries) {
          if (phase === 'armed' && meetsThreshold(plate)) void run(Number(root.dataset.step) + 1);
          else if (!e.isIntersecting && phase === 'playing') arm(first);
        }
      },
      { threshold: [0, 0.1, 0.2, 0.3, 0.4] },
    );

    const onVisibility = () => {
      if (document.hidden && phase !== 'end') finish();
    };
    const onMotion = () => {
      if (mq.matches && phase !== 'end') {
        finish();
        root.classList.remove('is-armed');
        armed = false;
      }
    };

    api.current = {
      act: (fn) => {
        holdEnd = true;
        if (phase !== 'end') finish();
        fn();
      },
      control: () => {
        if (phase === 'playing') {
          holdEnd = true;
          finish();
        } else {
          holdEnd = false;
          arm(1);
          void run(Number(root.dataset.step) + 1);
        }
      },
      playStep: (k) => {
        if (mq.matches) return;
        holdEnd = false;
        arm(k);
        void run(k);
      },
      motion: () => armed && !mq.matches,
    };

    // Arming renders the start frame at once (flushSync), which React does not allow inside an effect. A
    // microtask runs when the effect is over and still before the next paint, so no other frame shows.
    queueMicrotask(() => {
      if (gone) return;
      try {
        if (!mq.matches && !meetsThreshold(plate)) arm(first);
      } catch {
        finish();
      }
      io.observe(plate);
    });
    // Paper shows the end frame: a demonstration that has not played yet is blank until it does.
    const onPrint = () => {
      if (phase !== 'end' || root.dataset.step !== String(steps)) finish();
    };
    document.addEventListener('visibilitychange', onVisibility);
    window.addEventListener('beforeprint', onPrint);
    mq.addEventListener('change', onMotion);
    return () => {
      gone = true;
      io.disconnect();
      document.removeEventListener('visibilitychange', onVisibility);
      window.removeEventListener('beforeprint', onPrint);
      mq.removeEventListener('change', onMotion);
      clean();
    };
  }, [animate, scope, hydrated]);

  const label = playing ? 'Skip' : 'Replay';
  const control = hydrated ? (
    <button
      className="replay"
      type="button"
      aria-label={`${label} the ${cfg.name} demonstration`}
      onClick={() => api.current?.control()}
    >
      <span className="swap">
        <span aria-hidden={playing}>Replay</span>
        <span aria-hidden={!playing}>Skip</span>
      </span>
    </button>
  ) : null;

  return {
    scope,
    hydrated,
    playing,
    control,
    act: (fn) => (api.current ? api.current.act(fn) : fn()),
    playStep: (k) => api.current?.playStep(k),
    motion: () => api.current?.motion() ?? false,
  };
}
