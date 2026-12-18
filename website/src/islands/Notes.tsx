// Notes tile (redesign-website D10): a link is typed into a note and settles, and the linked note is
// listed under Outgoing links, below the notes that already link here; the history opens an earlier
// version. The two list names are the app's own. It replaces the graph, which this build does not show.
import { useState } from 'react';
import { useDemo } from './lib/useDemo';
import { Split } from './lib/Split';
import { fadeIn, fadeOut, reveal, rise, type Timeline } from './lib/timeline';

const VERSIONS = [
  { when: 'Now', line: 'Annual ships first. Monthly waits behind a flag.' },
  { when: 'Today 10:51', line: 'Annual ships first. Monthly waits.' },
  { when: 'Yesterday 16:20', line: 'Annual and monthly ship together?' },
];

function build(t: Timeline) {
  const m = t.m;
  t.track('.link-set', 'opacity', fadeIn(1500, m.quick));
  t.track('.link-typed', 'opacity', [[0, 1], [1500, 1], [1500 + m.quick, 0]]);
  reveal(t, '.link-typed .w', 500, 45, 1);
  t.track('.note-line .c1', 'opacity', fadeOut(1900, m.quick));
  rise(t, '.link-new', 2000, m.land);
}

export default function Notes() {
  const [version, setVersion] = useState(0);
  const demo = useDemo({ name: 'notes', build, onStep: () => setVersion(0) });
  return (
    <div ref={demo.scope} className="demo note-demo" data-demo="notes" data-step="1">
      {demo.control}
      <p className="tile-name">Launch plan</p>
      <div className="note-body">
        <p className="human">{VERSIONS[version].line}</p>
        <p className="human note-line">
          See{' '}
          <span className="note-link">
            <span className="link-typed" aria-hidden="true">
              <Split text="[[Pricing review]]" by="char" />
            </span>
            <span className="link-set">Pricing review</span>
          </span>
          <span className="caret c1" aria-hidden="true" />
        </p>
      </div>
      <div className="note-links">
        <div>
          <p className="tile-label">Outgoing links</p>
          <p className="link-new">Pricing review</p>
        </div>
        <div>
          <p className="tile-label">Backlinks</p>
          <p>Weekly sync</p>
        </div>
      </div>
      <p className="tile-label">Version history</p>
      <ul className="versions-list">
        {VERSIONS.map((v, i) => (
          <li key={v.when}>
            {demo.hydrated ? (
              <button type="button" aria-pressed={i === version} onClick={() => demo.act(() => setVersion(i))}>
                {v.when}
              </button>
            ) : (
              <span>{v.when}</span>
            )}
          </li>
        ))}
      </ul>
    </div>
  );
}
