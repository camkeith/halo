// Ask island (add-website D15): a question is typed, the evidence row shows what Halo looked at
// before any answer text, the answer streams in New York with anchors to a meeting span and a note
// version, then a note change is recorded with an Undo. The autoplay never presses Undo. After play
// the anchors swap the source preview, and Undo and Redo are live (focus follows them).
import { useRef, useState } from 'react';
import { flushSync } from 'react-dom';
import { useAnimate } from 'motion/react-mini';
import { reducedMotion, useDemo } from './lib/useDemo';
import { Hallmark } from './lib/marks';
import { Split } from './lib/Split';
import { reveal, rise, stamp, motionTokens, type Timeline } from './lib/timeline';

type Source = '00:19' | '11:05';

const QUESTION = 'What did we decide on pricing, and when is the data-residency answer due?';
const TOKEN = 55; // ms between answer words: about 1.2 s for the two sentences (D15)

export default function Ask() {
  const [worked, setWorked] = useState('1.2');
  const [source, setSource] = useState<Source>('00:19');
  const [undone, setUndone] = useState(false);
  const [, animateUndo] = useAnimate();
  const undoRef = useRef<HTMLButtonElement>(null);
  const redoRef = useRef<HTMLButtonElement>(null);

  const build = (t: Timeline) => {
    const m = t.m;
    t.track('.ask-composer .caret', 'opacity', [
      [0, 1],
      [1, 0],
      [1700, 0],
      [1700 + m.fade, 1, 'linear'],
    ]);
    reveal(t, '.composer-text .qc', 0, 22, 1);
    t.track('.composer-text', 'opacity', [
      [0, 1],
      [1700, 1],
      [1700 + m.fade, 0, 'linear'],
    ]);
    rise(t, '.r-q1', 1700);
    rise(t, '.r-evidence', 1850);
    [
      [1850, '0.0'],
      [1950, '0.4'],
      [2025, '0.8'],
      [2100, '1.2'],
    ].forEach(([ms, s]) => t.at(Number(ms), () => setWorked(String(s))));
    rise(t, '.r-answer .rec-who', 2100);
    let at = reveal(t, '.s1 .w', 2100, TOKEN) + TOKEN;
    stamp(t, '.a1', at);
    at = reveal(t, '.s2 .w', at + 60, TOKEN) + TOKEN;
    stamp(t, '.a2', at);
    rise(t, '.source', 3300);
    stamp(t, '.r-answer .hallmark', 3400);
    rise(t, '.r-q2', 3800);
    rise(t, '.tool-row', 4900);
    rise(t, '.change', 5100);
  };

  const demo = useDemo({
    name: 'Ask',
    loop: true,
    build,
    onStep: (k) => {
      setWorked(k === 0 ? '0.0' : '1.2');
      setSource('00:19');
      setUndone(false);
    },
  });

  const show = (s: Source) => demo.act(() => setSource(s));

  const undo = () =>
    demo.act(async () => {
      const root = demo.scope.current;
      const diff = root?.querySelector<HTMLElement>('.diff');
      const strike = root?.querySelector<HTMLElement>('.diff-strike');
      if (diff && strike && !reducedMotion()) {
        const m = motionTokens();
        await animateUndo(strike, { clipPath: ['inset(0% 100% 0% 0%)', 'inset(0% 0% 0% 0%)'] }, { duration: m.drawOn / 1000, ease: m.out });
        await animateUndo(diff, { opacity: [1, 0] }, { duration: m.land / 1000, ease: m.out });
      }
      flushSync(() => setUndone(true));
      diff?.removeAttribute('style');
      strike?.removeAttribute('style');
      redoRef.current?.focus();
    });
  const redo = () =>
    demo.act(() => {
      flushSync(() => setUndone(false));
      undoRef.current?.focus();
    });

  const anchor = (time: Source, className: string, inert = false) =>
    demo.hydrated && !inert ? (
      <button className={`anchor ${className}`} type="button" aria-label={`Show the source at ${time}`} onClick={() => show(time)}>
        {time}
      </button>
    ) : (
      <span className={`anchor ${className}`}>{time}</span>
    );

  return (
    <div ref={demo.scope} className="demo ask-demo" data-demo="ask" data-step="1">
      {demo.control}
      <p className="window-title">Ask</p>
      <div className="record">
        <div className="rec-row r-q1">
          <span className="rec-who">You</span>
          <p className="human">{QUESTION}</p>
        </div>
        <div className="rec-row r-evidence">
          <span className="rec-who" />
          <p className="evidence">
            <span>Looked in your notes · 14 passages in 6 meetings</span> <span>Worked for {worked} s</span>
          </p>
        </div>
        <div className="rec-row r-answer">
          <span className="rec-who">Halo</span>
          <div className="rec-body">
            <p className="machine answer">
              <span className="s1">
                <Split text="Annual pricing ships first; monthly stays behind a flag for four weeks." by="word" />
              </span>{' '}
              {anchor('00:19', 'a1')}{' '}
              <span className="s2">
                <Split text="The data-residency write-up is due Thursday." by="word" />
              </span>{' '}
              {anchor('11:05', 'a2')}
            </p>
            <div className="source">
              <p className="source-line" aria-hidden={source !== '00:19'}>
                Them · 00:19 · <span className="gold-wash">Yes, and keep monthly behind a flag until we see four weeks of data.</span>
              </p>
              <p className="source-line" aria-hidden={source !== '11:05'}>
                Pricing review · Edited by you · 11:05 · Write up the data-residency answer, <span className="gold-wash">due Thursday</span>.
              </p>
            </div>
            <p className="hallmark-slot">
              <Hallmark text="on this Mac · Qwen3.5-9B · 1.2 s · 16:20" />
            </p>
          </div>
        </div>
        <div className="rec-row r-q2">
          <span className="rec-who">You</span>
          <p className="human">Add that decision to the Pricing review note.</p>
        </div>
        <div className="rec-row">
          <span className="rec-who" />
          <div className="rec-body">
            <p className="tool-row">notes.append · Pricing review · on this Mac · 38 ms</p>
            <div className="change">
              <p className="change-label">Changed Pricing review</p>
              <div className="change-body">
                <p className="machine diff" aria-hidden={undone}>
                  + Decision: annual first, monthly behind a flag. {anchor('00:19', 'a3', undone)}
                  <i className="diff-strike" aria-hidden="true" />
                </p>
                <p className="undone" aria-hidden={!undone}>
                  Undone. Pricing review is back to how it was.
                </p>
              </div>
              {demo.hydrated && (
                <p className="change-actions">
                  <button ref={undoRef} className="btn-secondary" type="button" hidden={undone} onClick={undo}>
                    Undo
                  </button>
                  <button ref={redoRef} className="btn-secondary" type="button" hidden={!undone} onClick={redo}>
                    Redo
                  </button>
                </p>
              )}
            </div>
          </div>
        </div>
      </div>
      <div className="ask-composer" aria-hidden="true">
        <span className="caret" />
        <p className="composer-text">
          <Split text={QUESTION} by="char" className="qc" />
        </p>
      </div>
    </div>
  );
}
