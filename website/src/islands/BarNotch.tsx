// Bar and notch island (add-website D16, D42): on one stage, in sequence, never both at once: the
// bar warms up, listens, writes and types; then the same kind of dictation plays around the notch
// while the bar is absent; then the bar listens again and is paused. The draft behind them starts
// empty and takes one sentence when each run is ready, never before. The state is the animation
// (D42): Listening is a gold level rising from the bottom with the voice, Writing is one gold streak
// looping the figure-eight of a dark hourglass, ready fills the lower lobe and turns the hourglass
// over, Paused freezes the level in ink-3 and slides the badge on. The labels stay, secondary. The
// island follows report 13: the shape leads, its content follows by 60 ms, no bounce. The stage is
// Lydite in both schemes and drawn larger than life; the strip is at true size. The rest frame is the bar Paused with the island hull at rest.
// The strip below is interactive: each specimen is a button that parks the looping demo and shows
// that state on the stage; Replay clears the park and loops again.
import { useState } from 'react';
import { useDemo } from './lib/useDemo';
import { DELAY, Glyph } from './lib/marks';
import { LAP, LiveMark, STREAK_PATHS, TURN, streakPoints } from './lib/live';
import { fromWaist, level, levelPoints } from './lib/meter';
import { fadeIn, flash, type Point, type Timeline } from './lib/timeline';

const BAR_WELL = 'inset(0px 200px 0px 0px round 12px)'; // the 36 px well of the 236 px bar
const BAR_FULL = 'inset(0px 0px 0px 0px round 12px)';
const WINGS_IN = 'inset(0px 56px 0px 56px round 0px 0px 14px 14px)'; // the 187 px hull
const WINGS_OUT = 'inset(0px 0px 0px 0px round 0px 0px 14px 14px)'; // 299 by 32
const WARM = 600; // the model loading, shown determinately (illustrative)
const LAPS = 2; // the demo's Writing runs two loops, so the loop is seen to close

type Preview = 'warm' | 'listening' | 'paused' | 'writing' | 'meeting' | 'notice' | 'island' | null;

/** The tracks of one live mark: listening stretches, writing spans and the ready turn. */
interface Run {
  listen: Array<[from: number, to: number]>;
  write: Array<[from: number, travel: number]>;
}

function build(t: Timeline, setClock: (s: string) => void, setIsland: (s: string) => void) {
  const { quick: q, turn, land, fade } = t.m;
  const latency = DELAY;
  // 1. The bar: a well that morphs to 236, warms up, listens, writes two loops, turns and lands.
  const W0 = q + turn + 60;
  const L = W0 + WARM;
  const R = L + q + 1200; // the hands-free stop
  const W = R + 150; // Writing shows only after 150 ms
  const Y = W + LAPS * LAP; // ready
  const C1 = Y + q + TURN + 60;
  // 2. The island, with the bar absent: a short push-to-talk.
  const I0 = C1 + land + 200;
  const IR = I0 + 60 + q + 600;
  const IS = IR + latency;
  const IC = IS + q + TURN + 240;
  const IL = IC + 100;
  // 3. The bar again, then Pause.
  const P3 = IL + land + 200;
  const PZ = P3 + 60 + q + 600;

  // The draft: empty until the bar is ready, then the notch run adds its own sentence.
  const swap = (ms: number, from: number): Point[] => [
    [0, from],
    [ms, from],
    [ms + 1, 1 - from],
  ];
  t.track('.draft-a', 'opacity', fadeIn(Y, q));
  t.track('.draft-b', 'opacity', fadeIn(IS, q));
  t.track('.stage-window .c0', 'opacity', swap(Y, 1));
  t.track('.draft-a .caret', 'opacity', [...swap(Y, 0), [IS, 1], [IS + 1, 0]]);
  t.track('.draft-b .caret', 'opacity', swap(IS, 0));

  // The bar's frame and labels.
  t.track('.stage-bar', 'opacity', [...flash(0, q, C1, land), [P3, 0], [P3 + q, 1]]);
  t.track('.stage-bar', 'transform', [
    [0, 'translateY(2px)'],
    [q, 'none'],
    [C1, 'none'],
    [C1 + land, 'translateY(2px)'],
    [P3, 'translateY(2px)'],
    [P3 + q, 'none'],
  ]);
  t.track('.stage-bar', 'clipPath', [
    [0, BAR_WELL],
    [q, BAR_WELL],
    [q + turn, BAR_FULL, t.m.inOut],
  ]);
  const label = (on: Array<[number, number]>): Point[] => [
    [0, 0],
    ...on.flatMap(([a, b]): Point[] => [
      [a, 0],
      [a + fade, 1, 'linear'],
      [b, 1],
      [b + fade, 0, 'linear'],
    ]),
  ];
  t.track('.l-warm', 'opacity', label([[W0, L]]));
  t.track('.l-listen', 'opacity', label([[L, W], [P3 + q, PZ]]));
  t.track('.l-write', 'opacity', label([[W, C1 + land]]));
  const at = (ms: number, from: number, to: number, d = fade): Point[] => [
    [0, from],
    [ms, from],
    [ms + d, to, 'linear'],
  ];
  t.track('.l-pause', 'opacity', at(PZ, 0, 1));
  t.track('.stage-bar .bar-timer', 'opacity', at(L, 0, 1));
  t.track('.stage-bar .bar-btn', 'opacity', at(L + 60, 0, 1));
  t.track('.ic-pause', 'opacity', at(PZ, 1, 0));
  t.track('.ic-resume', 'opacity', at(PZ, 0, 1));
  t.at(0, () => setClock('00:00'));
  t.at(L + 500, () => setClock('00:01'));
  t.at(P3, () => setClock('00:40'));
  t.at(P3 + 600, () => setClock('00:41'));

  // The bar's mark. Warming up draws the gold on from the waist; Listening follows the voice.
  const bar = '.stage-bar .live';
  mark(t, bar, { listen: [[L, R], [P3 + 60, PZ]], write: [[W, Y - W]] }, [
    [0, fromWaist(0)],
    [W0, fromWaist(0)],
    [L, fromWaist(1), 'linear'],
  ]);
  t.track(`${bar}`, 'transform', [
    [0, 'none'],
    [Y + q, 'none'],
    [Y + q + TURN, 'rotate(180deg)', t.m.inOut],
    [P3, 'rotate(180deg)'],
    [P3 + 1, 'none'],
  ]);
  // Paused: the level freezes where it was (each stretch ends at the step level, which the paused
  // ribbon's CSS clip shows) and settles to ink-3 while the badge slides on.
  t.track(`${bar} .lv-badge`, 'opacity', at(PZ, 0, 1, land));
  t.track(`${bar} .lv-badge`, 'transform', [
    [0, 'translate(2px, 2px)'],
    [PZ, 'translate(2px, 2px)'],
    [PZ + land, 'none'],
  ]);

  // The island: the wings morph out of the hull, the content follows by 60 ms, then it fades and the
  // wings land into the housing.
  t.track('.wings', 'clipPath', [
    [0, WINGS_IN],
    [I0, WINGS_IN],
    [I0 + turn, WINGS_OUT, t.m.inOut],
    [IL, WINGS_OUT],
    [IL + land, WINGS_IN],
  ]);
  t.track('.wing', 'opacity', flash(I0 + 60, q, IC, 100));
  t.track('.stage-caption', 'opacity', flash(I0, q, IL, q));
  const isl = '.wing-l .live';
  mark(t, isl, { listen: [[I0 + 60, IR]], write: [[IR + 150, latency - 150]] }, [[0, level(0)]]);
  t.track(isl, 'transform', [
    [0, 'none'],
    [IS + q, 'none'],
    [IS + q + TURN, 'rotate(180deg)', t.m.inOut],
  ]);
  t.at(I0, () => setIsland('00:00'));
  t.at(I0 + 700, () => setIsland('00:01'));

  /** The level, the dark hourglass and the streak of one mark. `before` opens the level track.
   * Each stretch of listening ends at the step level; on release the level drains to the waist,
   * 150 ms later the hourglass goes dark and the streak takes over; on ready the streak leaves,
   * the lower lobe fills with gold and (above) the hourglass turns over. */
  function mark(tl: Timeline, scope: string, run: Run, before: Point[]) {
    const lv: Point[] = [...before];
    const gold: Point[] = [[0, 1]];
    const night: Point[] = [[0, 0]];
    const streak: Point[] = [[0, 0]];
    let k = 0;
    for (const [from, to] of run.listen) {
      // A later stretch starts empty: the level resets while the bar is still hidden.
      if (k > 0) lv.push([from - 61, lv[lv.length - 1][1]], [from - 60, level(0)]);
      lv.push([from, level(k === 0 && before.length > 1 ? 1 : 0)]);
      lv.push(...levelPoints(from + q, to - from - q));
      const w = run.write[k++];
      if (!w) continue;
      const [ws, travel] = w;
      const ready = ws + travel;
      lv.push([to + q, level(0.5)], [ready, level(0.5)], [ready + 1, level(0)], [ready + 1 + q, level(0.5)]);
      gold.push([ws, 1], [ws + fade, 0, 'linear'], [ready, 0], [ready + 1, 1]);
      night.push([ws, 0], [ws + fade, 1, 'linear']);
      streak.push([ws, 0], [ws + q, 1], [ready, 1], [ready + q, 0]);
      for (const p of STREAK_PATHS) tl.track(`${scope} ${p.selector}`, 'strokeDashoffset', streakPoints(p.strand, p.part, ws, travel));
    }
    if (scope === bar) {
      // Part 3 starts from an empty level on a fresh, upright mark; then Pause.
      night.push([P3, 1], [P3 + 1, 0]);
      gold.push([PZ, 1], [PZ + land, 0]);
      tl.track(`${scope} .lv-dark`, 'opacity', at(PZ, 0, 1, land));
      tl.track(`${scope} .lv-ghost`, 'filter', [[0, 'grayscale(0)'], [PZ, 'grayscale(0)'], [PZ + land, 'grayscale(1)', 'linear']]);
    }
    tl.track(`${scope} .lv-level`, 'clipPath', lv);
    tl.track(`${scope} .lv-level`, 'opacity', gold);
    tl.track(`${scope} .lv-night`, 'opacity', night);
    tl.track(`${scope} .lv-streak`, 'opacity', streak);
  }
}

const STRIP: Array<{ id: Preview & string; label: string; caption?: string }> = [
  { id: 'warm', label: 'Warming up' },
  { id: 'listening', label: 'Listening', caption: 'Live while you speak' },
  { id: 'paused', label: 'Paused' },
  { id: 'writing', label: 'Writing' },
  { id: 'meeting', label: 'Recording', caption: 'While a meeting records' },
  { id: 'notice', label: 'A notice', caption: 'A notice, when Halo can’t type' },
  { id: 'island', label: 'Around the notch', caption: 'Around the notch' },
];

export default function BarNotch() {
  const [clock, setClock] = useState('00:41');
  const [island, setIsland] = useState('00:01');
  const [preview, setPreview] = useState<Preview>(null);
  const demo = useDemo({
    name: 'bar and notch',
    loop: true,
    build: (t) => build(t, setClock, setIsland),
    onStep: (k) => {
      setClock(k === 0 ? '00:00' : '00:41');
      setIsland(k === 0 ? '00:00' : '00:01');
    },
  });

  const showPreview = (id: NonNullable<Preview>) => {
    demo.act(() => setPreview(id));
  };

  const replay = () => {
    setPreview(null);
    demo.playStep(1);
  };

  return (
    <div
      ref={demo.scope}
      className={`demo stage-demo${demo.hydrated ? ' is-hydrated' : ''}${preview ? ' is-preview' : ''}`}
      data-demo="bar"
      data-step="1"
      data-preview={preview ?? undefined}
    >
      {preview ? null : demo.control}
      <div className="stage lydite">
        <div className="stage-inner" aria-hidden={preview ? true : undefined}>
          <div className="window stage-window" aria-hidden="true">
            <p className="window-title">Draft</p>
            <p className="window-body">
              <span className="caret c0" />
              <span className="draft-a">
                Let’s move the pricing review to Friday and send the deck tonight.
                <i className="caret" />
              </span>{' '}
              <span className="draft-b">
                I’ll share the press list after lunch.
                <i className="caret" />
              </span>
            </p>
          </div>
          <div className="island lydite">
            <span className="hull" />
            <span className="wings">
              <span className="wing wing-l">
                <LiveMark id="lv-island" state="listening" streak={demo.hydrated} />
              </span>
              <span className="wing wing-r">
                <span className="bar-timer">{island}</span>
              </span>
            </span>
          </div>
          <div className="bar bar-toggle stage-bar">
            <span className="well">
              <LiveMark id="lv-bar" state="paused" streak={demo.hydrated} badge />
            </span>
            <span className="bar-label stack">
              <span className="l-warm">Warming up</span>
              <span className="l-listen">Listening</span>
              <span className="l-write">Writing</span>
              <span className="l-pause">Paused</span>
            </span>
            <span className="bar-timer">{clock}</span>
            <span className="bar-btn">
              <Glyph name="pause" className="ic-pause" />
              <Glyph name="resume" className="ic-resume" />
            </span>
            <span className="bar-btn">
              <Glyph name="hide" />
            </span>
          </div>
        </div>
        {preview && (
          <div className="stage-preview" aria-live="polite">
            <div className="preview-stage">
              <SpecimenMark id={preview} markId={`lv-p-${preview}`} />
            </div>
            <button type="button" className="preview-replay" onClick={replay}>
              Replay the demonstration
            </button>
          </div>
        )}
      </div>
      <p className="stage-caption" aria-hidden="true">
        Around the notch
      </p>
      {demo.hydrated && (
        <ul className="strip">
          {STRIP.map((item) => (
            <li key={item.id} className={`specimen${preview === item.id ? ' is-selected' : ''}`}>
              <button
                type="button"
                className="specimen-btn"
                aria-pressed={preview === item.id}
                aria-label={`Show on the stage: ${item.label}`}
                onClick={() => showPreview(item.id)}
              >
                <SpecimenMark id={item.id} markId={`lv-s-${item.id}`} />
              </button>
              {item.caption && <span className="spec-caption">{item.caption}</span>}
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

function SpecimenMark({ id, markId }: { id: NonNullable<Preview>; markId: string }) {
  switch (id) {
    case 'warm':
      return (
        <span className="bar bar-toggle">
          <span className="well" aria-hidden="true">
            <LiveMark id={markId} state="warm" />
          </span>
          <span className="bar-label">Warming up</span>
        </span>
      );
    case 'listening':
      return (
        <span className="bar bar-toggle">
          <span className="well" aria-hidden="true">
            <LiveMark id={markId} state="listening" />
          </span>
          <span className="bar-label">Listening</span> <span className="bar-timer">00:07</span>
          <span className="bar-btn" aria-hidden="true">
            <Glyph name="pause" />
          </span>
          <span className="bar-btn" aria-hidden="true">
            <Glyph name="hide" />
          </span>
        </span>
      );
    case 'paused':
      return (
        <span className="bar bar-toggle">
          <span className="well" aria-hidden="true">
            <LiveMark id={markId} state="paused" badge />
          </span>
          <span className="bar-label">Paused</span> <span className="bar-timer">00:41</span>
          <span className="bar-btn" aria-hidden="true">
            <Glyph name="resume" />
          </span>
          <span className="bar-btn" aria-hidden="true">
            <Glyph name="hide" />
          </span>
        </span>
      );
    case 'writing':
      return (
        <span className="bar bar-toggle">
          <span className="well" aria-hidden="true">
            <LiveMark id={markId} state="writing" streak />
            <i className="glyph-writing"></i>
          </span>
          <span className="bar-label">Writing</span>
        </span>
      );
    case 'meeting':
      return (
        <span className="bar bar-meeting">
          <span className="rec-dot" aria-hidden="true"></span>
          <span className="bar-label">Recording</span> <span className="bar-timer">18:42</span>
          <span className="bar-btn" aria-hidden="true">
            <Glyph name="pause" />
          </span>
          <span className="bar-btn" aria-hidden="true">
            <Glyph name="stop" />
          </span>
          <span className="bar-btn" aria-hidden="true">
            <Glyph name="open" />
          </span>
        </span>
      );
    case 'notice':
      return (
        <span className="notice">
          <Glyph name="warn" />
          <span>
            <span className="notice-title">Couldn’t type into Notes.</span>{' '}
            <span className="notice-line">Copied. Press ⌘V to paste.</span>
          </span>
        </span>
      );
    case 'island':
      return (
        <span className="island-spec lydite">
          <span className="wing-l" aria-hidden="true">
            <LiveMark id={markId} state="listening" />
          </span>
          <span className="wing-r">
            <span className="vh">Listening</span>
            <span className="bar-timer">00:07</span>
          </span>
        </span>
      );
  }
}
