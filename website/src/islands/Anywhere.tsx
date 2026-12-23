// In any app (redesign-website D23): one desktop, three ways Halo is there. The notch listens, opens its
// dial and its shelf of recent dictations; Quick Ask opens over the app that is in front; the floating bar
// does the notch's job on a Mac without one. The visitor switches between them and works each one: the
// dial with a pointer or the arrow keys, as in the app. Shapes open and close with CSS transitions keyed on
// the state below, so a change partway turns around; only the mark and the words run on the timeline. The
// server renders the notch with its dial and shelf open. The shelf has Copy and no Paste, as in the app.
import { useRef, useState, type KeyboardEvent, type ReactNode } from 'react';
import { useDemo } from './lib/useDemo';
import { Glyph, Hallmark } from './lib/marks';
import { LiveMark, STREAK_PATHS, TURN, streakPoints } from './lib/live';
import { STEP_LEVEL, levelTrack, surfacePoints, type LevelPoint } from './lib/meter';
import { Split } from './lib/Split';
import { fadeIn, reveal, stamp, type Point, type Timeline } from './lib/timeline';

type View = 'notch' | 'ask' | 'bar';
type Shape = 'rest' | 'wings' | 'dial' | 'hub';
interface State {
  view: View;
  shape: Shape;
  /** Quick Ask is open. */
  panel: boolean;
  /** The bar: away, listening, writing or paused. */
  bar: 'away' | 'listening' | 'writing' | 'paused';
  /** The sentence has landed in the draft. */
  landed: boolean;
  clock: string;
}

const VIEWS: ReadonlyArray<readonly [View, string, ReactNode]> = [
  [
    'notch',
    'The notch',
    'While you talk, the notch shows that Halo is listening, and for how long. Point at it for the dial: paste or copy your last words, record a meeting, change the microphone, or ask. While a meeting records, a gold dot stays beside it. An optional shelf keeps your recent dictations there to copy.',
  ],
  [
    'ask',
    'Quick Ask',
    <>
      Press <kbd>⌃⌘K</kbd> and a small panel opens over your work. Ask, read the answer, and carry on; the app you’re in
      keeps its place. It needs a language model, and 16 GB of memory or more is best.
    </>,
  ],
  [
    'bar',
    'The floating bar',
    'No notch? A small bar does the same job on any Mac. It shows Halo listening, writing or paused, and never takes the focus from what you’re typing in.',
  ],
];

const SAID = 'Let’s move the launch to Tuesday and tell the team.';
const END: Omit<State, 'view'> = { shape: 'hub', panel: true, bar: 'paused', landed: true, clock: '0:02' };
/** Where each view starts playing: Halo is already listening, or Quick Ask is open over a written draft. */
const START: Record<View, Omit<State, 'view'>> = {
  notch: { shape: 'wings', panel: false, bar: 'away', landed: false, clock: '0:02' },
  ask: { shape: 'rest', panel: true, bar: 'away', landed: true, clock: '0:00' },
  bar: { shape: 'rest', panel: false, bar: 'listening', landed: false, clock: '0:02' },
};
/** The notch's dial is open under the written sentence; its shelf is still to come. */
const DIALED: Partial<State> = { shape: 'dial' };
const HEARD = 500; // ms it still listens
const WRITE = 600; // ms the streak runs

/** The dial's row at rest, with the app's names and places (DialCatalog). */
const DIAL = [
  ['mic', 'Start dictation', 'Fn'],
  ['insert', 'Paste into Mail', '⌃⌘V Option: as spoken'],
  ['copy', 'Copy last dictation', '⌃⌘C Option: as spoken'],
  ['record', 'Record meeting', '⌥⌘R'],
  ['stack', 'recent', ''],
  ['level', 'Microphone: MacBook Pro Microphone', ''],
  ['ask', 'Quick Ask', '⌃⌘K'],
  ['more', 'More', ''],
] as const;
const SHELF = [
  ['1:41 PM', 'Can you send Jon the deck on Friday?'],
  ['11:07 AM', 'I’ll bring the drinks on Saturday.'],
  ['9:52 AM', 'Remind me to call the dentist.'],
] as const;

const Icon = ({ name }: { name: string }) => (
  <svg className="ic" aria-hidden="true">
    <use href={`#i-${name}`} />
  </svg>
);

/** One dictation on one mark, already being heard: the level follows the voice, the streak runs while Halo
 * writes, and the hourglass turns over when the words land. Returns the moment they land. `again` is a
 * second dictation, from and until. */
function dictate(t: Timeline, scope: string, rest: number, again?: [number, number]): number {
  const { quick: q, fade, inOut } = t.m;
  const until = HEARD;
  const write = until + 150; // Writing shows only after 150 ms, as in the app
  const land = write + WRITE;
  const gone = land + q + TURN + rest;
  // The level under the app's liquid edge: it laps while the voice moves it, and the drain, the hold
  // and Ready are stills with a flat edge (update-website-live-mark-surface).
  t.track(
    `${scope} .lv-level`,
    'clipPath',
    surfacePoints(
      [
        [0, STEP_LEVEL],
        ...levelTrack(q, until - q),
        [until + q, 0.5],
        [land, 0.5],
        [land + 1, 0],
        [land + 1 + q, 0.5],
        ...(again
          ? [[again[0], 0] as LevelPoint, ...levelTrack(again[0] + q, again[1] - again[0] - q)]
          : []),
      ],
      t.m,
    ),
  );
  const steps = (...points: Point[]): Point[] => [[0, points[0][1]], ...points];
  t.track(`${scope} .lv-level`, 'opacity', steps([write, 1], [write + fade, 0, 'linear'], [land, 0], [land + 1, 1], [gone, 1], [gone + fade, 0], ...(again ? ([[again[0], 0], [again[0] + q, 1]] as Point[]) : [])));
  t.track(`${scope} .lv-night`, 'opacity', steps([write, 0], [write + fade, 1, 'linear'], [land, 1], [land + q, 0]));
  t.track(`${scope} .lv-streak`, 'opacity', steps([write, 0], [write + q, 1], [land, 1], [land + q, 0]));
  for (const p of STREAK_PATHS) t.track(`${scope} ${p.selector}`, 'strokeDashoffset', streakPoints(p.strand, p.part, write, WRITE));
  t.track(scope, 'transform', [
    [0, 'none'],
    [land + q, 'none'],
    [land + q + TURN, 'rotate(180deg)', inOut],
    [gone + fade, 'rotate(180deg)'],
    [gone + fade + 1, 'none'],
  ]);
  return land;
}

export default function Anywhere() {
  const [state, setState] = useState<State>({ view: 'notch', ...END });
  const [tip, setTip] = useState(-1); // the dial control under the pointer or the focus
  const [copied, setCopied] = useState(-1); // the shelf row, or SHELF.length for the last dictation
  const [at, setAt] = useState(0); // the dial's one tab stop
  const view = useRef<View>('notch');
  const set = (next: Partial<State>) => setState((s) => ({ ...s, ...next }));

  // Two steps for the notch: the dictation, then its shelf. Coming into view, the scene starts with the
  // second, so it is never an empty desktop; Replay and Start dictation play both.
  const build = (t: Timeline, step: number) => {
    if (step === 2) {
      if (view.current === 'notch') {
        t.at(350, () => set({ shape: 'hub' }));
        t.at(750, () => undefined);
      }
      return;
    }
    if (view.current !== 'ask') t.at(300, () => set({ clock: '0:03' }));
    if (view.current === 'notch') {
      const land = dictate(t, '.isl .live', 400);
      t.at(land, () => set({ landed: true }));
      t.at(land + 900, () => set(DIALED));
      t.at(land + 1300, () => undefined);
    } else if (view.current === 'ask') {
      const done = reveal(t, '.qa-answer .w', 500, 45);
      stamp(t, '.qa-answer .cite', done + 60);
      t.track('.qa-card', 'opacity', fadeIn(done + 160, t.m.land));
    } else {
      // One dictation lands and the bar goes away; the next one is paused, which is the end frame.
      const next = HEARD + 150 + WRITE + 1700;
      const land = dictate(t, '.any-bar .live', 300, [next, next + 2000]);
      t.at(HEARD + 150, () => set({ bar: 'writing' }));
      t.at(land, () => set({ landed: true }));
      t.at(land + 900, () => set({ bar: 'away' }));
      t.at(next, () => set({ bar: 'listening', clock: '0:00' }));
      for (const s of [1, 2]) t.at(next + 100 + s * 700, () => set({ clock: `0:0${s}` }));
      t.at(next + 2000, () => set({ bar: 'paused' }));
    }
  };
  const demo = useDemo({
    name: 'in any app',
    build,
    steps: 2,
    first: 2,
    onStep: (k) => {
      setTip(-1);
      setCopied(-1);
      set({ view: view.current, ...(k === 0 ? START[view.current] : END), ...(k === 1 && view.current === 'notch' ? DIALED : null) });
    },
  });

  const show = (to: View) => {
    view.current = to;
    demo.act(() => set({ view: to, ...START[to] }));
    demo.playStep(1);
    if (!demo.motion()) set({ view: to, ...END });
  };
  const turn = (next: Partial<State>) => demo.act(() => set(next));
  const copy = (row: number) =>
    demo.act(() => {
      setCopied(row);
      window.setTimeout(() => setCopied((c) => (c === row ? -1 : c)), 1500);
    });
  const open = state.shape === 'dial' || state.shape === 'hub';
  const choose = (i: number) => {
    const name = DIAL[i][0];
    if (name === 'mic') show('notch');
    else if (name === 'copy') copy(SHELF.length);
    else if (name === 'stack') turn({ shape: state.shape === 'hub' ? 'dial' : 'hub' });
    else if (name === 'ask') show('ask');
  };
  const label = (i: number) =>
    DIAL[i][0] === 'stack' ? `${state.shape === 'hub' ? 'Hide' : 'Show'} recent dictations` : DIAL[i][1];

  /** The pinned dial's keys: left and right along the row, down into the shelf, up and Esc back out. */
  const onKeys = (e: KeyboardEvent<HTMLDivElement>) => {
    const row = Array.from(e.currentTarget.querySelectorAll<HTMLElement>('.dial button'));
    const shelf = Array.from(e.currentTarget.querySelectorAll<HTMLElement>('.shelf button'));
    const here = document.activeElement as HTMLElement;
    const i = row.indexOf(here);
    const j = shelf.indexOf(here);
    let to: HTMLElement | null | undefined;
    if (e.key === 'ArrowRight' && i >= 0) to = row[i + 1];
    else if (e.key === 'ArrowLeft' && i > 0) to = row[i - 1];
    else if (e.key === 'ArrowDown') to = i >= 0 ? (state.shape === 'hub' ? shelf[0] : null) : j >= 0 ? shelf[j + 1] : row[at];
    else if (e.key === 'ArrowUp') to = j > 0 ? shelf[j - 1] : j === 0 ? row[at] : null;
    else if (e.key === 'Escape' && open) {
      to = e.currentTarget.querySelector<HTMLElement>('.hull');
      turn({ shape: 'rest' });
    } else return;
    e.preventDefault();
    to?.focus({ preventScroll: true });
  };

  const live = demo.hydrated;
  const caption = copied === SHELF.length ? ['Copied', ''] : tip >= 0 ? [label(tip), DIAL[tip][2]] : ['Mail · 2:02 PM', ''];
  const act = {
    notch: [open ? 'Close the dial' : 'Open the dial', () => turn({ shape: open ? 'rest' : 'dial' })],
    ask: [state.panel ? 'Close Quick Ask' : 'Open Quick Ask', () => turn({ panel: !state.panel })],
    bar: [state.bar === 'paused' ? 'Resume' : 'Pause', () => (state.bar === 'paused' ? turn({ bar: 'listening' }) : turn({ bar: 'paused' }))],
  } as const;
  const [word, press] = act[state.view];

  return (
    <div
      ref={demo.scope}
      className="demo any-demo"
      data-demo="anywhere"
      data-step="2"
      data-view={state.view}
      data-shape={state.view === 'notch' ? state.shape : 'rest'}
      data-panel={state.view === 'ask' && state.panel ? 'open' : 'closed'}
      data-bar={state.view === 'bar' ? state.bar : 'away'}
    >
      <div className="any-tabs">
        {VIEWS.map(([id, name, text]) => (
          <div key={id} className={`any-tab${id === state.view ? ' is-on' : ''}`}>
            <h3>
              {live ? (
                <button type="button" aria-pressed={id === state.view} onClick={() => show(id)}>
                  {name}
                </button>
              ) : (
                name
              )}
            </h3>
            <p>{text}</p>
          </div>
        ))}
      </div>
      <div className="plate scene lydite">
        {demo.control}
        <div className="desk">
          <div className="menubar" aria-hidden="true">
            <span>Mail</span>
            <span>2:02 PM</span>
          </div>
          <div className="window draft" aria-hidden="true">
            <p className="window-title">New message</p>
            <p className="draft-to">To: Jon</p>
            <p className="draft-body">
              <span className={state.landed ? 'landed' : 'landed is-out'}>{SAID}</span>
              <i className="caret" />
            </p>
          </div>

          <div className="isl-keys" role="group" aria-label="The notch" onKeyDown={onKeys}>
            {live && (
              <button
                type="button"
                className="hull"
                tabIndex={state.view === 'notch' ? 0 : -1}
                aria-label="Halo’s dial, in the notch"
                aria-expanded={open && state.view === 'notch'}
                onClick={() => (state.view === 'notch' ? press() : show('notch'))}
              />
            )}
            <div className="isl">
              <LiveMark id="lv-isl" state="empty" streak={live} />
              <span className="isl-clock">{state.clock}</span>
              <div className="dial">
                <div className="dial-row">
                  {DIAL.map(([icon], i) =>
                    live ? (
                      <button
                        key={icon}
                        type="button"
                        aria-label={label(i)}
                        tabIndex={i === at ? 0 : -1}
                        aria-pressed={icon === 'stack' ? state.shape === 'hub' : undefined}
                        onPointerEnter={() => setTip(i)}
                        onPointerLeave={() => setTip(-1)}
                        onFocus={() => {
                          setTip(i);
                          setAt(i);
                        }}
                        onBlur={() => setTip(-1)}
                        onClick={() => choose(i)}
                      >
                        <Icon name={icon} />
                      </button>
                    ) : (
                      <span key={icon}>
                        <Icon name={icon} />
                      </span>
                    ),
                  )}
                </div>
                <p className="dial-meta">
                  {caption[0]} <span>{caption[1]}</span>
                </p>
                <p className="dial-last">{SAID}</p>
                <Hallmark text="on this Mac · Parakeet Ultra" />
              </div>
              <ul className="shelf" aria-label="Recent dictations">
                {SHELF.map(([time, text], i) => (
                  <li key={time}>
                    <span className="shelf-time">{time}</span>
                    <span className="shelf-text">{text}</span>
                    {live && (
                      <button type="button" aria-label={copied === i ? 'Copied' : `Copy: ${text}`} onClick={() => copy(i)}>
                        {copied === i ? 'Copied' : <Icon name="copy" />}
                      </button>
                    )}
                  </li>
                ))}
              </ul>
            </div>
          </div>

          <div className="qa" aria-hidden={state.view !== 'ask' || !state.panel}>
            <p className="qa-question">
              <Split text="When do we launch?" by="word" />
            </p>
            <p className="machine qa-answer">
              <Split text="On Tuesday. Support needed one more day." by="word" /> <span className="anchor cite">1</span>
            </p>
            <p className="qa-card">
              <span>1</span> Launch review <span className="card-when">Meeting · Mon 2:02 PM</span>
            </p>
            <p className="qa-field">
              Ask anything <Icon name="mic" />
            </p>
          </div>

          <div className="bar bar-toggle any-bar" aria-hidden="true">
            <span className="well">
              <LiveMark id="lv-any" state={state.bar === 'paused' ? 'paused' : 'listening'} streak={live} badge />
            </span>
            <span className="bar-label stack">
              <span className="l-listening">Listening</span>
              <span className="l-writing">Writing</span>
              <span className="l-paused">Paused</span>
            </span>
            <span className="bar-timer">{state.clock}</span>
            <span className="bar-btn">
              <Glyph name="pause" className="ic-pause" />
              <Glyph name="resume" className="ic-resume" />
            </span>
            <span className="bar-btn">
              <Glyph name="hide" />
            </span>
          </div>
        </div>
        {live && (
          <button type="button" className="scene-act" onClick={press}>
            {word}
          </button>
        )}
      </div>
    </div>
  );
}
