// Hero island (redesign-website D4): the instrument. A visitor presses and holds the key (pointer,
// or Space and Return while it has focus); the ribbon carries a scripted voice in gold while it is
// held, and release types a sentence in one piece and stamps its hallmark. Left alone, it plays
// once, as soon as the key and the line it types are both in view. The page never uses a microphone.
// The server renders the end frame with the mark; the mark also stays under Reduce Motion and
// wherever WebGL 2 is missing, and changes state as the app's still glyphs do.
import { useEffect, useRef, useState } from 'react';
import { flushSync } from 'react-dom';
import { DELAY, Hallmark } from './lib/marks';
import { mountRibbon, type Ribbon } from './lib/ribbon';

const LINES = ['Lunch at noon works for me.', 'Push the review to Friday.', 'Send Siobhan the signed copy.'];
const SCRIPTED = 2300; // ms the key is held when nobody holds it
const TAP = 450; // a shorter press is a tap, which plays the scripted hold

type Phase = 'ready' | 'listening' | 'writing' | 'typed';
const STATE: Record<Phase, string> = { ready: 'Ready', listening: 'Listening', writing: 'Writing', typed: 'Typed' };

interface Keys {
  down: () => void;
  up: () => void;
  tap: () => void;
}

export default function Hero() {
  const canvas = useRef<HTMLCanvasElement>(null);
  const key = useRef<HTMLButtonElement>(null);
  const typed = useRef<HTMLDivElement>(null);
  const timer = useRef<HTMLSpanElement>(null);
  const keys = useRef<Keys>(null);
  const [live, setLive] = useState(false);
  const [drawn, setDrawn] = useState(false);
  const [armed, setArmed] = useState(false); // has been played, so a typed line may stamp its hallmark
  const [phase, setPhase] = useState<Phase>('typed');
  const [line, setLine] = useState(0);
  const [said, setSaid] = useState('');

  useEffect(() => setLive(true), []);

  useEffect(() => {
    const surface = canvas.current;
    if (!surface || !key.current || !typed.current || !live) return;
    const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
    let ribbon: Ribbon | null = null;
    let pressedAt = 0; // 0 while the key is up
    let untouched = true;
    let next = 0;
    let clock = 0;
    const waits: number[] = [];
    const wait = (ms: number, fn: () => void) => waits.push(window.setTimeout(fn, ms));
    const calm = () => {
      waits.splice(0).forEach(window.clearTimeout);
      window.clearInterval(clock);
    };

    const mount = () => {
      if (motion.matches || ribbon) return;
      const center = () => {
        const k = key.current?.getBoundingClientRect();
        return k ? k.left + Math.min(k.width / 2, 36) : 0;
      };
      ribbon = mountRibbon(surface, center);
      setDrawn(ribbon !== null);
    };
    const unmount = () => {
      ribbon?.dispose();
      ribbon = null;
      setDrawn(false);
    };

    const read = (s: number) => {
      if (timer.current) timer.current.textContent = `00:${s.toFixed(1).padStart(4, '0')}`;
    };
    const press = () => {
      calm();
      pressedAt = performance.now();
      setArmed(true);
      setLine(next % LINES.length);
      setPhase('listening');
      ribbon?.press();
      const show = () => read((performance.now() - pressedAt) / 1000);
      show();
      clock = window.setInterval(show, 100);
    };
    const release = () => {
      if (!pressedAt) return;
      calm();
      pressedAt = 0;
      ribbon?.release();
      setPhase('writing');
      const text = LINES[next++ % LINES.length];
      const announce = !untouched;
      // Push-to-talk: nothing is typed until release.
      wait(DELAY, () => {
        setPhase('typed');
        if (announce) setSaid(`Typed: ${text}`);
      });
    };
    const finish = () => {
      calm();
      pressedAt = 0;
      ribbon?.release();
      setPhase('typed');
    };
    const script = () => {
      press();
      wait(SCRIPTED, release);
    };
    keys.current = {
      down: () => {
        untouched = false;
        press();
      },
      up: () => {
        if (!pressedAt) return;
        const held = performance.now() - pressedAt;
        if (held < TAP) wait(SCRIPTED - held, release);
        else release();
      },
      tap: () => {
        untouched = false;
        script();
      },
    };

    mount();
    const onHidden = () => document.hidden && finish();
    const onMotion = () => {
      if (motion.matches) {
        finish();
        unmount();
      } else mount();
    };
    document.addEventListener('visibilitychange', onHidden);
    motion.addEventListener('change', onMotion);

    const onLost = (e: Event) => {
      e.preventDefault(); // asks the browser to restore it
      unmount();
    };
    surface.addEventListener('webglcontextlost', onLost);
    surface.addEventListener('webglcontextrestored', mount);
    const onPrint = () => flushSync(finish);
    window.addEventListener('beforeprint', onPrint);

    // Untouched, it plays once, when the key and the typed line are both wholly in view; unless the
    // page was already being read when the island arrived.
    const inView = new Set<Element>();
    const watch = new IntersectionObserver(
      (entries) => {
        for (const e of entries) e.isIntersecting ? inView.add(e.target) : inView.delete(e.target);
        if (!untouched) watch.disconnect();
        else if (inView.size === 2) {
          watch.disconnect();
          const fonts = Promise.race([document.fonts.ready, new Promise((r) => window.setTimeout(r, 600))]);
          void fonts.then(() => wait(700, () => untouched && script()));
        }
      },
      { threshold: 0.99 },
    );
    if (!motion.matches && performance.now() < 2000) {
      setPhase('ready');
      read(0);
      watch.observe(key.current);
      watch.observe(typed.current);
    }
    return () => {
      calm();
      unmount();
      watch.disconnect();
      surface.removeEventListener('webglcontextlost', onLost);
      surface.removeEventListener('webglcontextrestored', mount);
      window.removeEventListener('beforeprint', onPrint);
      document.removeEventListener('visibilitychange', onHidden);
      motion.removeEventListener('change', onMotion);
    };
  }, [live]);

  const face = (
    <>
      <span className="fn" aria-hidden="true">
        fn
      </span>
      <span className="hold-label">{live ? 'Press and hold' : 'Hold Fn to talk'}</span>
    </>
  );
  return (
    <div className={`hero-demo${drawn ? ' has-ribbon' : ''}${armed ? ' is-armed' : ''}`} data-demo="hero" data-phase={phase}>
      <div className="ribbon" aria-hidden="true">
        <span className="hero-mark">
          <i className="mark-rest" />
          <img className="mark-gold" src="/brand/halo-mark-thick.svg" alt="" width="320" height="320" />
        </span>
        <canvas ref={canvas} />
      </div>
      <div className="frame deck">
        {live ? (
          <button
            ref={key}
            className="hold"
            type="button"
            aria-describedby="hold-note"
            onPointerDown={(e) => {
              if (e.button !== 0) return;
              e.currentTarget.setPointerCapture(e.pointerId);
              keys.current?.down();
            }}
            onPointerUp={() => keys.current?.up()}
            onPointerCancel={() => keys.current?.up()}
            onContextMenu={(e) => e.preventDefault()}
            onKeyDown={(e) => {
              if (e.key !== ' ' && e.key !== 'Enter') return;
              e.preventDefault();
              if (!e.repeat) keys.current?.down();
            }}
            onKeyUp={(e) => {
              if (e.key !== ' ' && e.key !== 'Enter') return;
              e.preventDefault();
              keys.current?.up();
            }}
            onBlur={() => keys.current?.up()}
            onClick={(e) => e.detail === 0 && keys.current?.tap()}
          >
            {face}
          </button>
        ) : (
          <span className="hold">{face}</span>
        )}
        <div className="typed-line" ref={typed}>
          <p className="typed-text">
            <span className="caret c0" aria-hidden="true" />
            <span className="typed-words">{LINES[line]}</span>
            <span className="caret c1" aria-hidden="true" />
          </p>
          <p className="hallmark-slot">
            <Hallmark text="on this Mac · Parakeet" />
          </p>
        </div>
        <p className="readouts" aria-hidden="true">
          <span className="state">{STATE[phase]}</span>
          <span className="timer" ref={timer}>
            00:02.3
          </span>
        </p>
        <p className="hold-note" id="hold-note">
          A scripted demo. This page never uses your microphone.
        </p>
        <p className="vh" role="status">
          {said}
        </p>
      </div>
    </div>
  );
}
