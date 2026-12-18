// Ask tile (redesign-website D10): a question is typed, the answer is written on the Mac in New
// York with a numbered citation after each claim, and the cited passage opens below. Choosing a
// citation swaps the passage. Ask changes nothing in the library, so nothing here edits.
import { useState } from 'react';
import { useDemo } from './lib/useDemo';
import { Hallmark } from './lib/marks';
import { Split } from './lib/Split';
import { reveal, rise, stamp, type Timeline } from './lib/timeline';

const QUESTION = 'What did we decide on pricing, and who owes the data-residency answer?';
const CLAIMS = [
  'Annual pricing ships first; monthly stays behind a flag until there are four weeks of data.',
  'The other side of the call owes the data-residency answer, by Friday.',
];
const SOURCES = [
  { from: 'Pricing review · Others · 00:19', quote: 'Yes, and keep monthly behind a flag until we see four weeks of data.' },
  { from: 'Pricing review · Others · 01:10', quote: "I’ll write it up by Friday." },
];
const TOKEN = 50; // ms between answer words

function build(t: Timeline) {
  reveal(t, '.ask-question .w', 0, 100);
  rise(t, '.evidence', 1600);
  let at = 2000;
  for (const i of [0, 1]) {
    at = reveal(t, `.claim-${i} .w`, at, TOKEN) + TOKEN;
    stamp(t, `.cite-${i}`, at);
    at += 80;
  }
  rise(t, '.source', at + 100);
  stamp(t, '.hallmark', at + 260);
}

export default function Ask() {
  const [source, setSource] = useState(0);
  const demo = useDemo({ name: 'Ask', build, onStep: () => setSource(0) });
  return (
    <div ref={demo.scope} className="demo ask-demo" data-demo="ask" data-step="1">
      {demo.control}
      <p className="human ask-question">
        <Split text={QUESTION} by="word" />
      </p>
      <p className="evidence">Looked in your meetings · 4 passages in 2 meetings</p>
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
                onClick={() => demo.act(() => setSource(i))}
              >
                {i + 1}
              </button>
            ) : (
              <span className={`anchor cite cite-${i}`}>{i + 1}</span>
            )}{' '}
          </span>
        ))}
      </p>
      <div className="source">
        {SOURCES.map((s, i) => (
          <p key={s.from} className="source-line" aria-hidden={i !== source}>
            <span className="source-from">{s.from}</span> <span className="gold-wash">{s.quote}</span>
          </p>
        ))}
      </div>
      <p className="hallmark-slot">
        <Hallmark text="on this Mac · Qwen3.5-9B · 16:20" />
      </p>
    </div>
  );
}
