// Meetings tile (redesign-website D10): the bar records, captions form on two separate tracks, the
// recording stops and the final transcript takes its hallmark with the replay below it. Choosing a
// turn moves the playhead there. Summaries are planned, so none is drawn.
import { useState } from 'react';
import { useDemo } from './lib/useDemo';
import { Glyph, Hallmark } from './lib/marks';
import { Split, chunks } from './lib/Split';
import { fadeIn, fadeOut, flash, reveal, rise, stamp, type Timeline } from './lib/timeline';

type Who = 'Me' | 'Others';
const TURNS: Array<{ at: number; who: Who; text: string }> = [
  { at: 12, who: 'Me', text: 'Can we ship annual pricing first?' },
  { at: 19, who: 'Others', text: 'Yes, and keep monthly behind a flag until we see four weeks of data.' },
  { at: 64, who: 'Me', text: "Who’s taking the data-residency question?" },
  { at: 70, who: 'Others', text: "I’ll write it up by Friday." },
];
const LENGTH = 96; // seconds
const WIDTH = 480; // the replay's drawing units
const CHUNK = 160; // ms between caption chunks

const clockOf = (s: number) => `${String(Math.floor(s / 60)).padStart(2, '0')}:${String(s % 60).padStart(2, '0')}`;
const xOf = (s: number) => Math.round((s / LENGTH) * WIDTH);

/** One track's contour: level while its speaker talks, flat while the other does. */
function contour(who: Who): string {
  const top: string[] = [];
  const bottom: string[] = [];
  for (let x = 0; x <= WIDTH; x += 4) {
    const s = (x / WIDTH) * LENGTH;
    const i = TURNS.findLastIndex((t) => t.at <= s + 1);
    const spoken = i >= 0 && TURNS[i].who === who && s < TURNS[i].at + (who === 'Me' ? 6 : 26 - i * 3);
    const h = spoken ? 3 + 8 * Math.abs(Math.sin(x * 0.37) * Math.sin(x * 0.11 + 1)) : 0.5;
    top.push(`${x} ${(12 - h).toFixed(1)}`);
    bottom.unshift(`${x} ${(12 + h).toFixed(1)}`);
  }
  return `M${top.join('L')}L${bottom.join('L')}Z`;
}

function build(t: Timeline, setClock: (s: string) => void) {
  const m = t.m;
  let at = 300;
  t.at(0, () => setClock('00:00'));
  t.els('.turn').forEach((turn, i) => {
    rise(t, turn, at);
    reveal(t, Array.from(turn.querySelectorAll('.w')), at, CHUNK);
    t.at(at, () => setClock(clockOf(TURNS[i].at)));
    at += (chunks(TURNS[i].text).length - 1) * CHUNK + 220;
  });
  const stop = at + 300;
  t.track('.meet-bar', 'opacity', flash(0, m.quick, stop, m.land));
  t.track('.meet-bar .rec-dot', 'opacity', fadeOut(stop, m.quick));
  t.track('.finishing', 'opacity', flash(stop + m.land, m.quick, stop + 1100, m.quick));
  stamp(t, '.hallmark', stop + 1260);
  t.track('.player', 'opacity', fadeIn(stop + 1400, m.land));
  t.track('.playhead', 'transform', [
    [stop + 1400, `translateX(-${xOf(TURNS[1].at)}px)`],
    [stop + 2100, 'none', m.inOut],
  ]);
}

export default function Meetings() {
  const [clock, setClock] = useState('01:36');
  const [playing, setPlaying] = useState(1);
  const demo = useDemo({
    name: 'meetings',
    build: (t) => build(t, setClock),
    onStep: (k) => {
      setClock(k === 0 ? '00:00' : '01:36');
      setPlaying(1);
    },
  });
  return (
    <div ref={demo.scope} className="demo meet-demo" data-demo="meetings" data-step="1">
      {demo.control}
      <p className="tile-name">Pricing review</p>
      <p className="tile-meta">Example · English · 01:36</p>
      <ol className="turns">
        {TURNS.map((turn, i) => (
          <li key={turn.at} className={`turn${i === playing ? ' is-playing-turn' : ''}`}>
            <span className="who">{turn.who}</span>
            {demo.hydrated ? (
              <button
                className="ts"
                type="button"
                aria-label={`Move the replay to ${clockOf(turn.at)}`}
                aria-pressed={i === playing}
                onClick={() => demo.act(() => setPlaying(i))}
              >
                {clockOf(turn.at)}
              </button>
            ) : (
              <span className="ts">{clockOf(turn.at)}</span>
            )}
            <span className="said-text">
              <Split text={turn.text} by="chunk" />
            </span>
          </li>
        ))}
      </ol>
      <div className="player" aria-hidden="true">
        <span className="player-names">
          <span>Me</span>
          <span>Others</span>
        </span>
        <svg viewBox={`0 0 ${WIDTH} 56`} preserveAspectRatio="none">
          <path d={contour('Me')} />
          <path d={contour('Others')} transform="translate(0 32)" />
          <g className="playhead">
            <rect x={xOf(TURNS[playing].at)} y="0" width="2" height="56" />
          </g>
        </svg>
      </div>
      <div className="meet-foot">
        <p className="hallmark-slot">
          <Hallmark text="on this Mac · Parakeet · 10:43" />
        </p>
        <p className="finishing" aria-hidden="true">
          Halo is writing the transcript now.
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
    </div>
  );
}
