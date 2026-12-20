// Ask (redesign-website D21): one question across everything, drawn as the app's own thread. The answer
// is written in New York, with a numbered citation after each claim, and the source beside it opens at
// the exact passage. Choosing a number, or a source's card, opens that one. The three sources are the
// page's own story: the call, the note, and the sentence dictated in the hero. Nothing here edits.
import { useState } from 'react';
import { useDemo } from './lib/useDemo';
import { Hallmark } from './lib/marks';
import { Split } from './lib/Split';
import { reveal, rise, stamp, type Timeline } from './lib/timeline';

const QUESTION = 'What did we decide about the launch?';
const CLAIMS = [
  'You moved it from Monday to Tuesday, because support needed one more day.',
  'It starts with ten percent of people on the first day.',
  'Jon gets the deck on Friday.',
];
interface Source {
  kind: string;
  title: string;
  when: string;
  /** Who said it and at what time, when the source is a call; then the words. The cited line is marked. */
  lines: Array<{ who?: string; at?: string; text: string; cited?: boolean }>;
}
const SOURCES: Source[] = [
  {
    kind: 'Meeting',
    title: 'Launch review',
    when: 'Mon 2:02 PM',
    lines: [
      { who: 'Me', at: '00:12', text: 'Are we still on for Monday?' },
      { who: 'Others', at: '00:19', text: 'Support needs one more day. Let’s launch on Tuesday.', cited: true },
      { who: 'Me', at: '00:26', text: 'Tuesday works.' },
    ],
  },
  {
    kind: 'Note',
    title: 'Launch plan',
    when: 'Edited Mon 10:51 AM',
    lines: [
      { text: 'The pricing slide goes first in the deck.' },
      { text: 'Ten percent on the first day, then everyone.', cited: true },
      { text: 'Support gets the help page before we start.' },
    ],
  },
  {
    kind: 'Dictation',
    title: 'Can you send Jon the deck…',
    when: 'Mon 9:12 AM',
    lines: [{ text: 'Can you send Jon the deck on Friday?', cited: true }],
  },
];
const TOKEN = 35; // ms between answer words

function build(t: Timeline) {
  // It starts with the question, the first claim and its source, and the rest is there in about a second.
  let at = 150;
  for (const i of [1, 2]) {
    at = reveal(t, `.claim-${i} .w`, at, TOKEN) + TOKEN;
    stamp(t, `.cite-${i}`, at);
    rise(t, `.card-${i}`, at);
    at += 60;
  }
  stamp(t, '.hallmark', at + 100);
}

/** `model` is the hallmark's: askModel in site.ts. */
export default function Ask({ model }: { model: string }) {
  const [source, setSource] = useState(0);
  const demo = useDemo({ name: 'Ask', build, onStep: () => setSource(0) });
  const choose = (i: number) => demo.act(() => setSource(i));
  return (
    <div ref={demo.scope} className="demo ask-demo" data-demo="ask" data-step="1">
      {demo.control}
      <div className="ask-thread">
        <p className="ask-question">
          <Split text={QUESTION} by="word" />
        </p>
        <p className="evidence">Looked in your meetings, notes and dictations · 3 passages in 3 items</p>
        <p className="machine answer">
          {CLAIMS.map((claim, i) => (
            <span key={i}>
              <span className={`claim-${i}`}>
                <Split text={claim} by="word" />
              </span>{' '}
              {demo.hydrated ? (
                <button
                  className={`anchor cite cite-${i}`}
                  type="button"
                  aria-label={`Show source ${i + 1}`}
                  aria-pressed={i === source}
                  onClick={() => choose(i)}
                >
                  {i + 1}
                </button>
              ) : (
                <span className={`anchor cite cite-${i}`}>{i + 1}</span>
              )}{' '}
            </span>
          ))}
        </p>
        <ul className="ask-cards">
          {SOURCES.map((s, i) => {
            const face = (
              <>
                <span className="card-number">{i + 1}</span>
                <span className="card-title">{s.title}</span>
                <span className="card-when">{s.when}</span>
              </>
            );
            return (
              <li key={s.title} className={`card-${i}`}>
                {demo.hydrated ? (
                  <button type="button" className="ask-card" aria-pressed={i === source} onClick={() => choose(i)}>
                    {face}
                  </button>
                ) : (
                  <span className="ask-card">{face}</span>
                )}
              </li>
            );
          })}
        </ul>
        <p className="hallmark-slot">
          <Hallmark text={`on this Mac · ${model}`} />
        </p>
      </div>
      <div className="passage">
        {SOURCES.map((s, i) => (
          <div key={s.title} className="passage-face" aria-hidden={i !== source}>
            <p className="tile-meta">{s.kind}</p>
            <p className="tile-name">{s.title}</p>
            <ul className="passage-lines">
              {s.lines.map((line) => (
                <li key={line.text}>
                  {line.who && (
                    <span className="who">
                      {line.who} <span className="ts">{line.at}</span>
                    </span>
                  )}
                  <span className={line.cited ? 'gold-wash' : undefined}>{line.text}</span>
                </li>
              ))}
            </ul>
          </div>
        ))}
      </div>
    </div>
  );
}
