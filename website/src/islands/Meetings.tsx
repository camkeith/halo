// Meetings island (add-website D13): the bar records, two-track turns form in caption chunks, the
// bar stops, the summary streams in New York with gold-ink citation anchors and one hallmark, the
// 00:19 span washes, and a user edit flips a next step from New York to SF Pro (the seam). After
// play every anchor is a button that moves the wash to its own transcript span.
import { useState } from 'react';
import { useDemo } from './lib/useDemo';
import { Glyph, Hallmark } from './lib/marks';
import { Split, chunks } from './lib/Split';
import { fill, upper } from './lib/meter';
import { fadeIn, fadeOut, flash, reveal, rise, stamp, wipeIn, wipeOut, type Timeline } from './lib/timeline';

type Cite = '00:19' | '01:10' | '02:31';

const TURNS: Array<{ ts: string; who: 'You' | 'Them'; text: string; cite?: Cite }> = [
  { ts: '00:12', who: 'You', text: 'Can we ship annual pricing first?' },
  { ts: '00:19', who: 'Them', text: 'Yes, and keep monthly behind a flag until we see four weeks of data.', cite: '00:19' },
  { ts: '01:04', who: 'You', text: "Who's taking the data-residency question?" },
  { ts: '01:10', who: 'Them', text: "I'll write it up by Friday.", cite: '01:10' },
  { ts: '02:31', who: 'You', text: 'Then the launch date stays the 14th.', cite: '02:31' },
  { ts: '02:40', who: 'Them', text: 'Agreed.' },
];

const CHUNK = 160; // ms between caption chunks (D10)
const MACHINE = 35; // ms between machine-written words (D10)

function build(t: Timeline, setClock: (s: string) => void) {
  const m = t.m;
  // The bar in its meeting state: rise, record, stop (the dot fades and the bar lands).
  const stop = 2400;
  t.track('.meet-bar', 'opacity', flash(0, m.quick, stop, m.land));
  t.track('.meet-bar', 'transform', [
    [0, 'translateY(2px)'],
    [m.quick, 'none'],
    [stop, 'none'],
    [stop + m.land, 'translateY(2px)'],
  ]);
  t.track('.meet-bar .rec-dot', 'opacity', fadeOut(stop, m.quick));
  t.at(0, () => setClock('00:00'));
  // Each turn starts 200 ms after the previous turn's last chunk, derived from the chunk list.
  let at = 200;
  t.els('.turn').forEach((turn, i) => {
    rise(t, turn, at);
    reveal(t, Array.from(turn.querySelectorAll('.real .w')), at, CHUNK);
    const ts = TURNS[i].ts;
    t.at(at, () => setClock(ts));
    at += (chunks(TURNS[i].text).length - 1) * CHUNK + 200;
  });
  // The summary: heading, a time-lapse fill beside "Writing summary", then bullets at token pace,
  // each anchor stamping when its sentence completes.
  t.track('.sum-title', 'opacity', fadeIn(2500, m.quick));
  t.track('.writing', 'opacity', flash(2500, m.quick, 3100, m.quick));
  t.track('.writing .lobe-up', 'clipPath', [
    [2500, upper(0, 0)],
    [3100, upper(0, 0)],
  ]);
  t.track('.writing .lobe-low', 'clipPath', [
    [2500, fill(0, 0), 'linear'],
    [3100, fill(1, 0), 'linear'],
  ]);
  let cursor = 3100;
  for (const block of t.els('.sum-block')) {
    if (block.classList.contains('sum-sub')) {
      t.track(block, 'opacity', fadeIn(cursor, m.quick));
      cursor += 60;
      continue;
    }
    const lead = block.querySelectorAll('.bullet, .diamond, .checkbox, .chip');
    if (lead.length) t.track(Array.from(lead), 'opacity', fadeIn(cursor, m.quick));
    cursor = reveal(t, Array.from(block.querySelectorAll('.machine-words .w, .edit-word .was')), cursor, MACHINE) + MACHINE;
    const anchor = block.querySelector('.anchor');
    if (anchor) stamp(t, anchor, cursor);
    cursor += 80;
  }
  stamp(t, '.meet-hallmark .hallmark', Math.max(cursor, 4200));
  // The 00:19 anchor takes a focus ring and its transcript span washes in gold-wash.
  t.track('.ring', 'opacity', flash(4400, m.quick, 4900, m.quick));
  t.track('.wash.on', 'opacity', fadeIn(4400, m.drawOn));
  // The seam: "Friday" is struck and clipped away, "Thursday" is typed in SF Pro, then the line
  // crossfades from New York to SF Pro and the edit is labelled.
  t.track('.edit-word .strike', 'clipPath', wipeIn(5000, m.drawOn));
  t.track('.edit-word .was', 'clipPath', wipeOut(5000 + m.drawOn + 40, m.quick));
  const typed = reveal(t, '.edit-word .now .w', 5440, 60, 1);
  t.track('.next-m', 'opacity', fadeOut(typed + 120, m.land));
  t.track('.next-h', 'opacity', fadeIn(typed + 120, m.land));
  rise(t, '.edited-by', typed + 220);
}

function Anchor({ time, live, onShow, ring }: { time: Cite; live: boolean; onShow: (c: Cite) => void; ring?: boolean }) {
  if (!live)
    return (
      <span className="anchor">
        {time}
        {ring && <i className="ring" aria-hidden="true" />}
      </span>
    );
  return (
    <button className="anchor" type="button" aria-label={`Show ${time} in the transcript`} onClick={() => onShow(time)}>
      {time}
      {ring && <i className="ring" aria-hidden="true" />}
    </button>
  );
}

export default function Meetings() {
  const [clock, setClock] = useState('02:40');
  const [washed, setWashed] = useState<Cite>('00:19');
  const demo = useDemo({
    name: 'meetings',
    loop: true,
    build: (t) => build(t, setClock),
    onStep: (k) => {
      setClock(k === 0 ? '00:00' : '02:40');
      setWashed('00:19');
    },
  });
  const show = (c: Cite) => demo.act(() => setWashed(c));
  const a = (time: Cite, ring?: boolean) => (
    <Anchor time={time} live={demo.hydrated} onShow={show} ring={ring} />
  );
  return (
    <div ref={demo.scope} className="demo meet-demo" data-demo="meetings" data-step="1">
      {demo.control}
      <div className="meet-head">
        <p className="meet-title">Pricing review</p>
        <p className="meet-sub">Today · 32 min</p>
      </div>
      <p className="plate-legend">Time-lapse. Figures are examples.</p>
      <div className="meet-cols">
        <div className="transcript">
          <p className="tracks">
            <span>Mic · You</span>
            <span>Call audio · Them</span>
          </p>
          <ol className="turns">
            {TURNS.map((turn) => (
              <li key={turn.ts} className={`turn ${turn.who === 'You' ? 'you' : 'them'}`}>
                <span className="ts">{turn.ts}</span>
                <span className="who">{turn.who}</span>
                <span className="said-text">
                  <span className="wash-layer" aria-hidden="true">
                    <span className={`wash${turn.cite && turn.cite === washed ? ' on' : ''}`}>{turn.text}</span>
                  </span>
                  <span className="real">
                    <Split text={turn.text} by="chunk" />
                  </span>
                </span>
              </li>
            ))}
          </ol>
        </div>
        <div className="summary">
          <p className="sum-head">
            <span className="sum-title">Summary</span>
            <span className="writing" aria-hidden="true">
              <span className="meter">
                <i className="mk ghost" />
                <i className="mk lobe-up" />
                <i className="mk lobe-low" />
              </span>
              Writing summary
            </span>
          </p>
          <ul className="sum-list machine">
            <li className="sum-block">
              <i className="bullet" aria-hidden="true" />
              <span className="machine-words">
                <Split text="Annual pricing ships first; monthly stays behind a flag for four weeks." by="word" />
              </span>{' '}
              {a('00:19', true)}
            </li>
            <li className="sum-block">
              <i className="bullet" aria-hidden="true" />
              <span className="machine-words">
                <Split text="The launch date holds on the 14th." by="word" />
              </span>{' '}
              {a('02:31')}
            </li>
          </ul>
          <p className="sum-sub sum-block">Decisions</p>
          <ul className="sum-list machine">
            <li className="decision sum-block">
              <i className="diamond" aria-hidden="true" />
              <span className="machine-words">
                <Split text="Annual first." by="word" />
              </span>{' '}
              {a('00:19')}
            </li>
          </ul>
          <p className="sum-sub sum-block">Next steps</p>
          <ul className="sum-list">
            <li className="next-step sum-block">
              <i className="checkbox" aria-hidden="true" />
              <span className="chip">Them</span>
              <span className="next-text">
                <span className="next-swap">
                  <span className="next-m machine" aria-hidden="true">
                    <span className="machine-words">
                      <Split text="Write up the data-residency answer, due" by="word" />
                    </span>{' '}
                    <span className="edit-word">
                      <span className="was">
                        Friday.
                        <i className="strike" />
                      </span>
                      <span className="now human">
                        <Split text="Thursday." by="char" />
                      </span>
                    </span>
                  </span>
                  <span className="next-h human">Write up the data-residency answer, due Thursday.</span>
                </span>{' '}
                {a('01:10')}
                <span className="edited-by">Edited by you · 11:05</span>
              </span>
            </li>
          </ul>
        </div>
      </div>
      <p className="hallmark-slot meet-hallmark">
        <Hallmark text="on this Mac · Qwen3.5-9B · 8.1 s · 10:43" />
      </p>
      <div className="bar bar-meeting meet-bar" aria-hidden="true">
        <span className="rec-dot" />
        <span className="bar-label">Recording</span>
        <span className="bar-timer">{clock}</span>
        <span className="bar-btn">
          <Glyph name="pause" />
        </span>
        <span className="bar-btn">
          <Glyph name="stop" />
        </span>
        <span className="bar-btn">
          <Glyph name="open" />
        </span>
      </div>
    </div>
  );
}
