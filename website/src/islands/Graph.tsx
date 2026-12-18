// People and the graph (redesign-website D21): one launch over four months, drawn the way the app's
// Strata layout draws it. Depth is time, shape is type, and nothing here is gold but the sources. The
// visitor moves the date; each person rises to the month they last came up in, and the panel says what
// was true on that day. A position is a percentage across and a month down, so one drawing serves
// every width. Choosing an item shows its connections.
import { useState } from 'react';
import { useDemo } from './lib/useDemo';
import type { Timeline } from './lib/timeline';

type Kind = 'person' | 'company' | 'note' | 'meeting';
const DATES = ['Sep 14', 'Sep 28', 'Oct 19', 'Nov 16', 'Dec 4', 'Dec 7'];
const LAST = DATES.length - 1;
const MONTHS = ['December', 'November', 'October', 'September'];
const BAND = 122; // one month's height; site.css moves a node by the same amount

/** `months` is the band (0 is December) at each date; null is before the item existed. */
interface Item {
  id: string;
  title: string;
  kind: Kind;
  x: number; // percent
  row: 0 | 1;
  months: Array<number | null>;
}
const ITEMS: Item[] = [
  { id: 'idea', title: 'Launch idea', kind: 'note', x: 46, row: 0, months: [3, 3, 3, 3, 3, 3] },
  { id: 'kickoff', title: 'Kickoff', kind: 'meeting', x: 60, row: 1, months: [null, 3, 3, 3, 3, 3] },
  { id: 'fieldhouse', title: 'Fieldhouse', kind: 'company', x: 82, row: 0, months: [null, 3, 3, 3, 3, 3] },
  { id: 'northwind', title: 'Northwind', kind: 'company', x: 18, row: 0, months: [null, null, 2, 2, 2, 2] },
  { id: 'pricing', title: 'Pricing review', kind: 'meeting', x: 60, row: 0, months: [null, null, null, 1, 1, 1] },
  { id: 'plan', title: 'Launch plan', kind: 'note', x: 69, row: 1, months: [null, null, null, null, 0, 0] },
  { id: 'review', title: 'Launch review', kind: 'meeting', x: 50, row: 0, months: [null, null, null, null, null, 0] },
  { id: 'priya', title: 'Priya Shah', kind: 'person', x: 17, row: 0, months: [3, 3, 3, 3, 3, 0] },
  { id: 'dev', title: 'Dev Rao', kind: 'person', x: 84, row: 0, months: [null, null, null, 1, 1, 0] },
  { id: 'maya', title: 'Maya Chen', kind: 'person', x: 33, row: 1, months: [null, 3, 2, 1, 0, 0] },
];
const item = (id: string) => ITEMS.find((i) => i.id === id) as Item;
const KIND: Record<Kind, string> = { person: 'Person', company: 'Company', note: 'Note', meeting: 'Meeting' };

/** The app's own words for a relationship and for where it was read. */
interface Link {
  from: string;
  to: string;
  how: 'mentions' | 'links to' | 'member of';
  since: number;
  ended?: number;
}
const LINKS: Link[] = [
  { from: 'idea', to: 'priya', how: 'mentions', since: 0 },
  { from: 'kickoff', to: 'priya', how: 'mentions', since: 1 },
  { from: 'kickoff', to: 'maya', how: 'mentions', since: 1 },
  { from: 'maya', to: 'fieldhouse', how: 'member of', since: 1, ended: 2 },
  { from: 'maya', to: 'northwind', how: 'member of', since: 2 },
  { from: 'pricing', to: 'maya', how: 'mentions', since: 3 },
  { from: 'pricing', to: 'dev', how: 'mentions', since: 3 },
  { from: 'plan', to: 'maya', how: 'mentions', since: 4 },
  { from: 'plan', to: 'idea', how: 'links to', since: 4 },
  { from: 'review', to: 'maya', how: 'mentions', since: 5 },
  { from: 'review', to: 'dev', how: 'mentions', since: 5 },
  { from: 'review', to: 'priya', how: 'mentions', since: 5 },
];

const rowY = (row: number) => (row === 0 ? 42 : 90);
const yOf = (i: Item, at: number) => (i.months[at] ?? 0) * BAND + rowY(i.row);

function Shape({ kind }: { kind: Kind }) {
  if (kind === 'person') return <circle r="10" />;
  if (kind === 'company') return <path d="M0-11 9.5-5.5v11L0 11-9.5 5.5v-11z" />;
  if (kind === 'meeting') return <rect x="-14" y="-8" width="28" height="16" rx="8" />;
  return <path d="M-8-10H3l5 5v15H-8zM3-10v5h5" />;
}

function detail(link: Link, at: number) {
  if (link.how !== 'member of') return `${link.how} · ${DATES[link.since]}`;
  if (link.ended !== undefined && link.ended <= at) return `member of · ${DATES[link.since]} to ${DATES[link.ended]} · Ended`;
  return `member of · from ${DATES[link.since]}`;
}

export default function Graph() {
  const [at, setAt] = useState(LAST);
  const [chosen, setChosen] = useState('maya');
  const build = (t: Timeline) => {
    for (let k = 1; k <= LAST; k++) t.at(700 + (k - 1) * 900, () => setAt(k));
    t.at(700 + LAST * 900, () => undefined);
  };
  const demo = useDemo({
    name: 'graph',
    build,
    onStep: (k) => {
      setAt(k === 0 ? 0 : LAST);
      setChosen('maya');
    },
  });

  // An item chosen on one day may not exist on an earlier one.
  const shown = item(chosen).months[at] === null ? null : item(chosen);
  const live = LINKS.filter((l) => l.since <= at);
  const own = shown ? live.filter((l) => l.from === shown.id || l.to === shown.id).reverse() : [];
  const job = live.find((l) => l.from === chosen && l.how === 'member of' && !(l.ended !== undefined && l.ended <= at));
  const seen = own.find((l) => l.how === 'mentions' && l.to === chosen);
  const near = new Set(own.flatMap((l) => [l.from, l.to]));

  return (
    <div ref={demo.scope} className="demo graph-demo" data-demo="graph" data-step="1">
      {demo.control}
      <div className="graph-canvas">
        <svg width="100%" height={BAND * 4} role="group" aria-label={`Connections as of ${DATES[at]}, 2026`}>
          {MONTHS.map((month, i) => (
            <g key={month} aria-hidden="true">
              <rect className={i % 2 ? 'strata-b' : 'strata-a'} width="100%" height={BAND} y={i * BAND} />
              <text className="strata-name" x="12" y={i * BAND + 18}>
                {month}
              </text>
            </g>
          ))}
          <g aria-hidden="true">
            {live.map((l) => {
              const [a, b] = [item(l.from), item(l.to)];
              const [y1, y2] = [yOf(a, at), yOf(b, at)];
              const ended = l.ended !== undefined && l.ended <= at;
              return (
                <line
                  key={`${l.from}-${l.to}-${y1}-${y2}`}
                  className={`edge${own.includes(l) ? ' is-near' : ''}${ended ? ' is-ended' : ''}`}
                  x1={`${a.x}%`}
                  x2={`${b.x}%`}
                  y1={y1}
                  y2={y2}
                />
              );
            })}
          </g>
          {ITEMS.map((i) => {
            const month = i.months[at];
            const here = month !== null;
            const pick = () => demo.act(() => setChosen(i.id));
            const live = demo.hydrated && here;
            return (
              <svg key={i.id} x={`${i.x}%`} y={rowY(i.row)} overflow="visible">
                <g
                  className={`node m${month ?? i.months.find((m) => m !== null)}${here ? '' : ' is-later'}${i.id === chosen ? ' is-chosen' : ''}${near.has(i.id) ? ' is-near' : ''}`}
                  aria-hidden={here ? undefined : true}
                  {...(live && {
                    role: 'button',
                    tabIndex: 0,
                    'aria-label': `${i.title}, ${KIND[i.kind]}`,
                    'aria-pressed': i.id === chosen,
                    onClick: pick,
                    onKeyDown: (e) => {
                      if (e.key !== 'Enter' && e.key !== ' ') return;
                      e.preventDefault();
                      pick();
                    },
                  })}
                >
                  <circle className="node-hit" r="23" />
                  <Shape kind={i.kind} />
                  <text y="25">{i.title}</text>
                </g>
              </svg>
            );
          })}
        </svg>
        <div className="as-of">
          <p className="as-of-date">
            As of <strong>{DATES[at]}, 2026</strong>
          </p>
          {demo.hydrated && (
            <input
              type="range"
              min="0"
              max={LAST}
              step="1"
              value={at}
              aria-label="As of"
              aria-valuetext={`${DATES[at]}, 2026`}
              onChange={(e) => {
                const to = Number(e.currentTarget.value);
                demo.act(() => setAt(to));
              }}
            />
          )}
        </div>
      </div>
      <div className="graph-panel">
        <p className="tile-name">{item(chosen).title}</p>
        <p className="tile-meta">
          {shown ? KIND[shown.kind] : `Not in your library on ${DATES[at]}`}
          {shown && job && <> · {item(job.to).title}</>}
        </p>
        <p className="graph-fact">
          {seen && (
            <>
              Last came up on {DATES[seen.since]}, in {item(seen.from).title}.
            </>
          )}
        </p>
        <p className="tile-label">Connections</p>
        <ul className="links-list">
          {own.map((l) => {
            const other = item(l.from === chosen ? l.to : l.from);
            const source = item(l.from).kind;
            return (
              <li key={`${l.from}-${l.to}`}>
                <span className="link-title">{other.title}</span>
                <span className="link-how">{detail(l, at)}</span>
                <span className={source === 'person' ? 'link-owner' : 'link-source'}>
                  {source === 'person' ? 'Added in People' : `From a ${source}`}
                </span>
              </li>
            );
          })}
        </ul>
      </div>
    </div>
  );
}
