// Dictation island (add-website D12): Hold, Let go, Lands. From 1024 by 700 with motion the plate
// is sticky beside the three step blocks and an observer on the blocks plays each step; below
// that it plays the three steps as one chained timeline on entry. The end frame of each step is
// CSS on [data-step]; the server renders step 3. The spoken words appear only in the Said lane,
// outside the window, and the text lands in one piece after release (K2).
import { useEffect, useRef } from 'react';
import { useDemo } from './lib/useDemo';
import { Glyph, Hallmark, Keycap, latencyOf } from './lib/marks';
import { LiveMark, STREAK_PATHS, TURN, streakPoints } from './lib/live';
import { Split } from './lib/Split';
import { STEP_LEVEL, level, levelPoints } from './lib/meter';
import { fadeIn, fadeOut, reveal, rise, stamp, wipeIn, wipeOut, type Point, type Timeline } from './lib/timeline';

const SPEECH = 170; // ms per spoken word (D10)
const SCENE = '(min-width: 1024px) and (min-height: 700px) and (prefers-reduced-motion: no-preference)';

function hold(t: Timeline) {
  const m = t.m;
  t.track('.keycap-down', 'opacity', fadeIn(0, m.quick));
  t.track('.keycap-label', 'transform', [
    [0, 'none'],
    [m.quick, 'translateY(1px)'],
  ]);
  rise(t, '.dict-bar', 60);
  const end = reveal(t, '.said-raw .w', 200, SPEECH) + SPEECH;
  // The level rises from the bottom with the voice (D42).
  const from = 140;
  t.track('.dict-bar .lv-level', 'clipPath', [
    [from, level(0)],
    ...levelPoints(from + m.quick, end - from - m.quick),
  ]);
}

function letGo(t: Timeline) {
  const m = t.m;
  // Push-to-talk: nothing is typed until release (design.md D12, K2)
  const latency = latencyOf(t.root);
  t.track('.keycap-down', 'opacity', fadeOut(0, m.quick));
  t.track('.keycap-label', 'transform', [
    [0, 'translateY(1px)'],
    [m.quick, 'none'],
  ]);
  // On release the level drains to the waist; after 150 ms the hourglass goes dark and the streak
  // runs until the text is ready; then the lower lobe fills and the hourglass turns over (D42).
  const ready = latency + m.quick + TURN;
  t.track('.dict-bar .lv-level', 'clipPath', [
    [0, level(STEP_LEVEL)],
    [m.quick, level(0.5)],
    [latency, level(0.5)],
    [latency + 1, level(0)],
    [latency + 1 + m.quick, level(0.5)],
  ]);
  t.track('.dict-bar .lv-level', 'opacity', [
    [0, 1],
    [150, 1],
    [150 + m.fade, 0, 'linear'],
    [latency, 0],
    [latency + 1, 1],
  ]);
  t.track('.dict-bar .lv-night', 'opacity', fadeIn(150, m.fade, 'linear'));
  t.track('.dict-bar .lv-streak', 'opacity', [
    [0, 0],
    [150, 0],
    [150 + m.quick, 1],
    [latency, 1],
    [latency + m.quick, 0],
  ]);
  for (const p of STREAK_PATHS)
    t.track(`.dict-bar ${p.selector}`, 'strokeDashoffset', streakPoints(p.strand, p.part, 150, latency - 150));
  t.track('.dict-bar .live', 'transform', [
    [0, 'none'],
    [latency + m.quick, 'none'],
    [ready, 'rotate(180deg)', m.inOut],
  ]);
  t.track('.dict-bar .bar-label', 'opacity', fadeIn(150, m.fade, 'linear'));
  t.track('.composer .typed', 'opacity', fadeIn(latency, m.quick));
  t.track('.composer .c0', 'opacity', [
    [0, 1],
    [latency, 1],
    [latency + 1, 0],
  ]);
  t.track('.composer .c1', 'opacity', [
    [0, 0],
    [latency, 0],
    [latency + 1, 1],
  ]);
  t.track('.dict-bar', 'opacity', fadeOut(ready, m.land));
  t.track('.dict-bar', 'transform', [
    [ready, 'none'],
    [ready + m.land, 'translateY(2px)'],
  ]);
  stamp(t, '.msg-window .hallmark', latency + 100);
  // The cleanup, explained on the Said lane: hairlines strike the fillers and the false start,
  // the struck words clip away, and the lane crossfades to the cleaned sentence.
  const strikes = t.els('.said-raw .strike');
  strikes.forEach((el, i) => t.track(el, 'clipPath', wipeIn(720 + i * 60, m.drawOn)));
  const cut = 720 + strikes.length * 60 + m.drawOn;
  t.track('.said-raw .cut', 'clipPath', wipeOut(cut, m.quick));
  t.track('.said-raw', 'opacity', fadeOut(cut + m.quick + 60, m.land));
  t.track('.said-clean', 'opacity', fadeIn(cut + m.quick + 60, m.land));
}

function lands(t: Timeline) {
  const m = t.m;
  t.track('.msg-window', 'opacity', fadeOut(0, m.fade, 'linear'));
  t.track('.said-clean', 'opacity', fadeOut(120, m.fade, 'linear'));
  t.track('.said-list', 'opacity', fadeIn(120, m.fade, 'linear'));
  t.els('.tile').forEach((tile, i) => {
    const at = 120 + i * 90;
    rise(t, tile, at);
    const text = tile.querySelectorAll('.t-text');
    if (text.length === 0) return;
    const landed = at + 150;
    t.track(Array.from(text), 'opacity', fadeIn(landed, m.quick));
    const swap = (from: number, to: number): Point[] => [
      [0, from],
      [landed, from],
      [landed + 1, to],
    ];
    t.track(Array.from(tile.querySelectorAll('.c0')), 'opacity', swap(1, 0));
    t.track(Array.from(tile.querySelectorAll('.c1')), 'opacity', swap(0, 1));
    const note = tile.querySelector('.term-note');
    if (note) rise(t, note, landed + 90);
  });
}

const STEPS = [hold, letGo, lands];

export default function Dictation() {
  const scene = useRef<MediaQueryList | null>(null);
  const demo = useDemo({
    name: 'dictation',
    // The scroll-driven scene does not loop (useDemo skips loop while driven). The chained
    // play below that width restarts from Hold.
    loop: true,
    steps: 3,
    build: (t, step) => STEPS[step - 1](t),
    driven: () => (scene.current ??= window.matchMedia(SCENE)).matches,
  });

  // The sticky scene (D12): an observer on the step blocks picks the active step. Entering a later
  // step finishes the earlier ones and plays it; going back shows that step's end frame through
  // the 120 ms opacity transitions of the changed elements; nothing plays in reverse.
  useEffect(() => {
    const root = demo.scope.current;
    const section = root?.closest<HTMLElement>('.dict-scene');
    if (!root || !section || !demo.hydrated || !demo.motion() || !window.matchMedia(SCENE).matches) return;
    section.classList.add('is-scene');
    const blocks = Array.from(section.querySelectorAll<HTMLElement>('.step'));
    const marker = section.querySelector<HTMLElement>('.rail-marker');
    const plate = root.closest<HTMLElement>('.plate');
    const r = plate?.getBoundingClientRect();
    let landed = Boolean(r && r.bottom > 0 && r.top < window.innerHeight);
    let current = landed ? 3 : 0;
    if (!landed) demo.show(0);
    const io = new IntersectionObserver(
      (entries) => {
        for (const e of entries) {
          if (!e.isIntersecting) continue;
          const n = blocks.indexOf(e.target as HTMLElement) + 1;
          blocks.forEach((b, i) => b.classList.toggle('is-active', i === n - 1));
          if (marker) marker.style.transform = `translateY(${(e.target as HTMLElement).offsetTop}px)`;
          if (landed) demo.show(n);
          else if (n > current) demo.playStep(n);
          else if (n < current) demo.show(n);
          landed = false;
          current = n;
        }
      },
      { rootMargin: '-45% 0px -45% 0px' },
    );
    blocks.forEach((b) => io.observe(b));
    return () => {
      io.disconnect();
      section.classList.remove('is-scene');
    };
  }, [demo.hydrated]);

  return (
    <div ref={demo.scope} className="demo dict-demo" data-demo="dictation" data-step="3">
      {demo.control}
      <div className="said" aria-hidden="true">
        <p className="said-label">Said</p>
        <p className="said-words">
          <span className="said-raw">
            <span className="cut">
              <Split text="um" by="word" />
              <i className="strike" />
            </span>{' '}
            <span className="cut">
              <Split text="so" by="word" />
              <i className="strike" />
            </span>{' '}
            <Split text="let's move the pricing review to" by="word" />{' '}
            <span className="cut">
              <Split text="Thursday no scratch that" by="word" />
              <i className="strike" />
            </span>{' '}
            <Split text="Friday and" by="word" />{' '}
            <span className="cut">
              <Split text="uh" by="word" />
              <i className="strike" />
            </span>{' '}
            <Split text="send the deck tonight" by="word" />
          </span>
          <span className="said-clean">Let's move the pricing review to Friday and send the deck tonight.</span>
          <span className="said-list">agenda for friday one pricing two launch dates</span>
        </p>
      </div>
      <div className="dict-area" aria-hidden="true">
        <div className="window msg-window">
          <p className="window-title">Message</p>
          <div className="window-body">
            <p className="composer">
              <span className="caret c0" />
              <span className="typed">Let's move the pricing review to Friday and send the deck tonight.</span>
              <span className="caret c1" />
            </p>
            <p className="hallmark-slot">
              <Hallmark text="on this Mac · Parakeet · 0.38 s · 09:02" latency={380} />
            </p>
          </div>
        </div>
        <ul className="tiles">
          <li className="window tile">
            <p className="window-title">Document</p>
            <div className="window-body tile-doc">
              <span className="caret c0" />
              <p className="t-text">Agenda for Friday:</p>
              <p className="t-text">1. Pricing</p>
              <p className="t-text">
                2. Launch dates
                <span className="caret c1" />
              </p>
            </div>
          </li>
          <li className="window tile">
            <p className="window-title">Terminal</p>
            <div className="window-body tile-term">
              <span className="caret c0" />
              <p className="term-line t-text">
                rename the login handler and add a test for the redirect
                <span className="caret c1" />
              </p>
              <p className="term-note">Pasted. Return not pressed.</p>
            </div>
          </li>
          <li className="tile tile-notice">
            <p className="tile-label">No text field</p>
            <div className="notice">
              <Glyph name="info" />
              <p>
                <span className="notice-title">No text field.</span>{' '}
                <span className="notice-line">Saved to Dictations and Today.</span>
              </p>
            </div>
          </li>
        </ul>
      </div>
      <Keycap />
      <div className="bar bar-ptt dict-bar" aria-hidden="true">
        <span className="well">
          <LiveMark id="lv-dict" state="listening" streak={demo.hydrated} />
        </span>
        <span className="bar-label">Writing</span>
      </div>
    </div>
  );
}
