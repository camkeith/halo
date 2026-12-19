// Hero island (redesign-website D4, D19, D20): the instrument. A visitor holds right Option anywhere on
// the page while the hero is in view, or holds the button with a pointer, a finger, Space or Return. The
// hourglass fills with a scripted voice while it is held; letting go strikes what cleanup takes out,
// types the clean sentence in one piece, and the sentence is then a row in the library with its hallmark. Left alone, it plays once, as soon as
// the hourglass and the typed line are both in view. The page never uses a microphone. The server
// renders the end frame; under Reduce Motion the mark changes between the app's stills instead.
import { useEffect, useRef, useState } from 'react';
import { flushSync } from 'react-dom';
import { WRITING, mountHourglass, type Hourglass } from './lib/hourglass';
import { DELAY, Hallmark } from './lib/marks';
import { LINES, loudness, schedule, spokenFor } from './lib/voice';

const TAP = 450; // a shorter press is a tap, which plays the whole sentence
const LONGEST = 20_000; // a key-up that never came

type Phase = 'ready' | 'listening' | 'writing' | 'typed';
const STATE: Record<Phase, string> = { ready: 'Ready', listening: 'Listening', writing: 'Writing', typed: 'Typed' };
const WORDS = LINES.map(schedule);

interface Keys {
  down: () => void;
  up: () => void;
  tap: () => void;
}

/** No browser reports Fn (redesign-website D20), and only a Mac has an Option key. */
const isMac = () => /Mac/.test(navigator.platform) && navigator.maxTouchPoints === 0;
const isTalkKey = (e: KeyboardEvent) => e.code === 'AltRight' || e.key === 'Fn';
const isTyping = (el: EventTarget | null) =>
  el instanceof HTMLElement && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName));

export default function Hero() {
  const stage = useRef<HTMLDivElement>(null);
  const canvas = useRef<HTMLCanvasElement>(null);
  const gold = useRef<HTMLImageElement>(null);
  const typed = useRef<HTMLDivElement>(null);
  const timer = useRef<HTMLSpanElement>(null);
  const keys = useRef<Keys>(null);
  const [input, setInput] = useState<'none' | 'key' | 'press'>('none'); // none until the page is live
  const [drawn, setDrawn] = useState(false);
  const [armed, setArmed] = useState(false); // has been played, so a typed line may stamp its hallmark
  const [phase, setPhase] = useState<Phase>('typed');
  const [line, setLine] = useState(0);
  const [heard, setHeard] = useState(Infinity); // how many words have been said so far
  const [status, setStatus] = useState('');

  useEffect(() => setInput(isMac() ? 'key' : 'press'), []);

  useEffect(() => {
    const box = stage.current;
    const surface = canvas.current;
    const art = gold.current;
    if (!box || !surface || !art || !typed.current) return;
    const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
    let glass: Hourglass | null = null;
    let pressedAt = 0; // 0 while the key is up
    let talkKey = ''; // the keyboard key that holds it, when one does
    let untouched = true;
    let next = 0;
    let clock = 0;
    const waits: number[] = [];
    const wait = (ms: number, fn: () => void) => waits.push(window.setTimeout(fn, ms));
    const calm = () => {
      waits.splice(0).forEach(window.clearTimeout);
      window.clearInterval(clock);
      pressedAt = 0;
      talkKey = '';
    };

    const mount = () => {
      if (motion.matches || glass) return;
      glass = mountHourglass(surface, Array.from(box.querySelectorAll<HTMLElement>('.stone')), art);
      setDrawn(glass !== null);
    };
    const unmount = () => {
      glass?.dispose();
      glass = null;
      setDrawn(false);
    };

    const read = (s: number) => {
      if (timer.current) timer.current.textContent = `00:${s.toFixed(1).padStart(4, '0')}`;
    };
    const press = () => {
      calm();
      const words = WORDS[next % WORDS.length];
      pressedAt = performance.now();
      setArmed(true);
      setLine(next % WORDS.length);
      setHeard(motion.matches ? Infinity : 0);
      setPhase('listening');
      glass?.press((ms) => loudness(words, ms));
      if (!motion.matches) words.forEach((w, i) => wait(w.at, () => setHeard(i + 1)));
      const show = () => read((performance.now() - pressedAt) / 1000);
      show();
      clock = window.setInterval(show, 100);
      wait(LONGEST, release);
    };
    const release = () => {
      if (!pressedAt) return;
      calm();
      glass?.release();
      setHeard(Infinity);
      setPhase('writing');
      const text = LINES[next++ % LINES.length].typed;
      const announce = !untouched;
      // Push-to-talk: nothing is typed until release.
      wait(glass ? WRITING : DELAY, () => {
        setPhase('typed');
        if (announce) setStatus(`Typed: ${text}`);
      });
    };
    /** Stops at once, with the last sentence on the page: a lost hold, or a page nobody sees. */
    const finish = () => {
      calm();
      glass?.still(true);
      setHeard(Infinity);
      setPhase('typed');
    };
    const script = () => {
      press();
      wait(spokenFor(WORDS[next % WORDS.length]) + 200, release);
    };
    const up = () => {
      if (!pressedAt) return;
      const held = performance.now() - pressedAt;
      if (held >= TAP) return release();
      talkKey = '';
      wait(spokenFor(WORDS[next % WORDS.length]) + 200 - held, release);
    };
    keys.current = {
      down: () => {
        untouched = false;
        press();
      },
      up,
      tap: () => {
        untouched = false;
        script();
      },
    };

    mount();

    // The talk key works anywhere on the page while the hourglass is in view. Nothing is ever prevented:
    // another key with it is a shortcut or a special character, so the demo lets go.
    // It is measured once here, so a key pressed before the observer's first answer counts.
    const at = box.getBoundingClientRect();
    let seen = Math.min(at.bottom, window.innerHeight) - Math.max(at.top, 0) >= at.height * 0.6;
    const onKeyDown = (e: KeyboardEvent) => {
      if (talkKey && e.code !== talkKey) return finish();
      if (!isTalkKey(e) || e.repeat || !seen || e.metaKey || e.ctrlKey || e.shiftKey || isTyping(e.target)) return;
      keys.current?.down();
      talkKey = e.code;
    };
    const onKeyUp = (e: KeyboardEvent) => talkKey && e.code === talkKey && up();
    const onPointer = (e: PointerEvent) => talkKey === 'AltRight' && !e.altKey && up();
    const onLeave = () => pressedAt && finish();
    const onHidden = () => document.hidden && finish();
    if (isMac()) {
      window.addEventListener('keydown', onKeyDown);
      window.addEventListener('keyup', onKeyUp);
      window.addEventListener('pointermove', onPointer, { passive: true });
    }
    window.addEventListener('blur', onLeave);
    document.addEventListener('visibilitychange', onHidden);

    const onMotion = () => {
      finish();
      if (motion.matches) unmount();
      else mount();
    };
    motion.addEventListener('change', onMotion);
    const onPrint = () => flushSync(finish);
    window.addEventListener('beforeprint', onPrint);

    // Untouched, it plays once, when the hourglass and the typed line are both in view; unless the page
    // was already being read when the island arrived.
    const opening = !motion.matches && performance.now() < 2500;
    if (opening) {
      setPhase('ready');
      setHeard(0);
      (glass as Hourglass | null)?.still(false);
      read(0);
    }
    const inView = new Set<Element>();
    let waiting = opening;
    const watch = new IntersectionObserver(
      (entries) => {
        for (const e of entries) e.intersectionRatio >= 0.6 ? inView.add(e.target) : inView.delete(e.target);
        seen = inView.has(box);
        if (!seen && pressedAt) finish();
        if (!waiting || inView.size < 2) return;
        waiting = false;
        const fonts = Promise.race([document.fonts.ready, new Promise((r) => window.setTimeout(r, 600))]);
        void fonts.then(() => wait(700, () => untouched && script()));
      },
      { threshold: [0, 0.6] },
    );
    watch.observe(box);
    watch.observe(typed.current);
    return () => {
      finish(); // not only the timers: a hot update keeps the state, and a hold would stay open for good
      unmount();
      watch.disconnect();
      window.removeEventListener('keydown', onKeyDown);
      window.removeEventListener('keyup', onKeyUp);
      window.removeEventListener('pointermove', onPointer);
      window.removeEventListener('blur', onLeave);
      window.removeEventListener('beforeprint', onPrint);
      document.removeEventListener('visibilitychange', onHidden);
      motion.removeEventListener('change', onMotion);
    };
  }, []);

  const label =
    phase === 'listening' ? 'Let go to type' : { none: 'Hold Fn to talk', key: 'Hold right Option', press: 'Press and hold' }[input];
  const face = (
    <>
      {input !== 'press' && (
        <span className="fn" aria-hidden="true">
          {input === 'key' ? '⌥' : 'fn'}
        </span>
      )}
      <span className="hold-label">{label}</span>
    </>
  );
  return (
    <div className={`hero-demo${drawn ? ' is-drawn' : ''}${armed ? ' is-armed' : ''}`} data-demo="hero" data-phase={phase}>
      <div className="vessel" aria-hidden="true">
        <div className="vessel-box" ref={stage}>
          <img className="stone" src="/brand/halo-mark-thick.svg" alt="" width="1024" height="1024" />
          <img className="stone stone-upright" src="/brand/halo-mark-thick.svg" alt="" width="1024" height="1024" />
          <img className="gold" ref={gold} src="/brand/halo-mark-thick.svg" alt="" width="1024" height="1024" />
          <canvas ref={canvas} />
        </div>
      </div>
      <div className="deck">
        {input === 'none' ? (
          <span className="hold">{face}</span>
        ) : (
          <button
            className="hold"
            type="button"
            aria-label={input === 'key' ? 'Hold right Option, or press and hold here' : 'Press and hold'}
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
        )}
        <div className="typed-line" ref={typed}>
          <p className="said">
            <span className="lane">You say</span>{' '}
            <span className="spoken">
              {WORDS[line].map((w, i) => {
                const Tag = w.cut ? 'del' : 'span';
                return (
                  <Tag key={`${line}-${i}`} className={i < heard ? undefined : 'unsaid'}>
                    {w.text}{' '}
                  </Tag>
                );
              })}
            </span>
          </p>
          <p className="typed-text">
            <span className="lane">Halo types</span>{' '}
            <span className="typed-cell">
              {phase !== 'typed' && <span className="caret" aria-hidden="true" />}
              <span className="typed-words">{LINES[line].typed}</span>
              {phase === 'typed' && <span className="caret" aria-hidden="true" />}
            </span>
          </p>
          <p className="kept">
            <span className="lane">In your library</span>{' '}
            <span className="kept-row">
              <i className="rail-mark" aria-hidden="true" />
              <span className="kept-text">{LINES[line].typed}</span>
              <Hallmark text="on this Mac · Parakeet" />
            </span>
          </p>
        </div>
        <p className="readouts" aria-hidden="true">
          <span className="state">{STATE[phase]}</span>
          <span className="timer" ref={timer}>
            00:03.9
          </span>
        </p>
        <p className="hold-note" id="hold-note">
          {input === 'key' ? 'Hold right Option, or press and hold the button. ' : 'A scripted demo. '}
          This page never uses your microphone.
        </p>
        <p className="vh" role="status">
          {status}
        </p>
      </div>
    </div>
  );
}
