// Second brain island (add-website D14): typing a link in the Today note connects it in the graph;
// the timeline brush shows which people, projects and decisions existed in a window (During) or
// at a moment (As of). The filter is a pure function of the window and the mode over
// src/data/graph.ts; class changes drive CSS transitions (enter, exit, draw, undraw). Afterwards the
// presets, the modes and the two range thumbs are live. No gold on the canvas.
import { useState, type ReactElement } from 'react';
import { useDemo } from './lib/useDemo';
import { Split } from './lib/Split';
import { fadeIn, flash, reveal, rise, stamp, type Timeline } from './lib/timeline';
import {
  DAYS,
  NEW_EDGE,
  SELECTED,
  TODAY,
  dayLabel,
  edges,
  inWindow,
  nodes,
  type GraphNode,
  type Mode,
} from '../data/graph';

const PRESETS: Array<[string, number]> = [
  ['7 days', 7],
  ['30 days', 30],
  ['90 days', 90],
  ['Year', 365],
];
const presetWindow = (days: number): [number, number] => [Math.max(0, TODAY - days), TODAY];

const HIST = [14, 22, 10, 16, 8, 20, 12, 18, 10, 24, 16, 28, 20, 32]; // bar heights, 7 days each

const neighbors = new Set(edges.filter((e) => e.a === SELECTED || e.b === SELECTED).flatMap((e) => [e.a, e.b]));

/** Quiet curve between two percent points (precision instrument, not a force layout). */
function edgePath(ax: number, ay: number, bx: number, by: number): string {
  const mx = (ax + bx) / 2;
  const my = (ay + by) / 2;
  const dx = bx - ax;
  const dy = by - ay;
  const len = Math.hypot(dx, dy) || 1;
  const bend = Math.min(6, len * 0.12);
  const cx = mx - (dy / len) * bend;
  const cy = my + (dx / len) * bend;
  return `M${ax} ${ay} Q${cx} ${cy} ${bx} ${by}`;
}

function Shape({ n }: { n: GraphNode }): ReactElement {
  switch (n.type) {
    case 'note':
      return <path className="shape" d="M-6-8H3l3 3V8H-6z" />;
    case 'meeting':
      return <rect className="shape" x="-12" y="-6" width="24" height="12" rx="6" />;
    case 'decision':
      return <path className="shape" d="M-1.5-7.5h3l6 6v3l-6 6h-3l-6-6v-3z" />;
    case 'action':
      return <rect className="shape" x="-6" y="-6" width="12" height="12" rx="2" />;
    case 'person':
      return <circle className="shape" r="7" />;
    case 'project':
      return <rect className="shape" x="-7" y="-7" width="14" height="14" />;
  }
}

const TYPE_NAME: Record<GraphNode['type'], string> = {
  note: 'note',
  meeting: 'meeting',
  decision: 'decision',
  action: 'action item',
  person: 'person',
  project: 'project',
};

interface View {
  start: number;
  end: number;
  mode: Mode;
  linked: boolean;
}

const END: View = { start: TODAY - 30, end: TODAY, mode: 'during', linked: true };

export default function SecondBrain() {
  const [view, setView] = useState<View>(END);
  const [live, setLive] = useState(true);
  const set = (v: Partial<View>) => setView((old) => ({ ...old, ...v }));

  const build = (t: Timeline) => {
    const m = t.m;
    // The note: "[[Pricing review]]" typed at about 50 ms per character, the popover after "[[".
    t.track('.note-line .c0', 'opacity', [
      [0, 1],
      [1, 0],
    ]);
    const typed = reveal(t, '.nl-typed .tc', 0, 50, 1) + 50;
    t.track('.note-line .c1', 'opacity', [
      [0, 0],
      [typed, 0],
      [typed + 1, 1],
    ]);
    t.track('.popover', 'opacity', flash(100, m.quick, 700, m.quick));
    t.track('.popover', 'transform', [
      [100, 'translateY(2px)'],
      [100 + m.quick, 'none'],
    ]);
    // The brackets fade and the text becomes a link.
    t.track('.nl-typed', 'opacity', [
      [0, 1],
      [1000, 1],
      [1000 + m.fade, 0, 'linear'],
    ]);
    t.track('.nl-link', 'opacity', fadeIn(1000, m.fade, 'linear'));
    // The new edge draws, the meeting is selected and its neighborhood stays; the rest dims.
    t.at(1100, () => set({ linked: true }));
    rise(t, '.connections li', 1400);
    stamp(t, '.connections .anchor', 1400 + m.quick);
    t.at(1900, () => set({ start: TODAY - 90 }));
    t.at(2900, () => set({ mode: 'asof', end: 29 }));
    t.at(3900, () => set({ start: TODAY - 30, end: TODAY, mode: 'during' }));
    // The last change is a CSS transition; the timeline ends once it has landed.
    t.at(3900 + m.land + 60, () => undefined);
  };

  const demo = useDemo({
    name: 'second brain',
    loop: true,
    build,
    onStep: (k) => {
      setView(k === 0 ? { ...END, linked: false } : END);
      setLive(k !== 0);
    },
  });

  const { start, end, mode, linked } = view;
  const shown = new Set(nodes.filter((n) => inWindow(n, start, end, mode)).map((n) => n.id));
  const nodeClass = (n: GraphNode) => {
    // Nodes in the second and fourth bands halo their labels in that band's fill.
    const c = ['node', `t-${n.type}`, Math.floor(n.y / 25) % 2 ? 'on-b' : 'on-a'];
    const hood = linked && neighbors.has(n.id);
    if (!shown.has(n.id)) c.push('is-out');
    else if (linked && !hood) c.push('is-dim');
    if (linked && n.id === SELECTED) c.push('is-selected');
    else if (hood) c.push('is-hood');
    if (!neighbors.has(n.id) && n.type !== 'decision') c.push('minor');
    return c.join(' ');
  };
  const byId = new Map(nodes.map((n) => [n.id, n]));
  const pressed = (days: number) => mode === 'during' && end === TODAY && start === presetWindow(days)[0];
  const act = (v: Partial<View>) => demo.act(() => set(v));
  const visibleEdges = edges.filter((e) => {
    const isNew = e === NEW_EDGE;
    return shown.has(e.a) && shown.has(e.b) && inWindow(e, start, end, mode) && (!isNew || linked);
  });
  const readout =
    mode === 'during'
      ? `${dayLabel(start)} to ${dayLabel(end)} · ${shown.size} items`
      : `As of ${dayLabel(end)} · ${shown.size} items`;
  const hudReadout = `${mode.toUpperCase()} · ${dayLabel(start)}–${dayLabel(end)} · ${shown.size} NODES · ${visibleEdges.length} EDGES`;
  const strata = [
    ['Dec', 'DEPTH 01 · CURRENT'],
    ['Nov', 'DEPTH 02 · −30D'],
    ['Oct', 'DEPTH 03 · −60D'],
    ['Sep', 'DEPTH 04 · −90D'],
  ] as const;

  return (
    <div ref={demo.scope} className="demo brain-demo" data-demo="brain" data-step="1">
      {demo.control}
      <div className="brain-cols">
        <div className="note-pane">
          <p className="window-title">Today</p>
          <p className="note-line">
            Follow up on <span className="caret c0" aria-hidden="true" />
            <span className="note-link">
              <span className="nl-typed" aria-hidden="true">
                <Split text="[[Pricing review]]" by="char" className="tc" />
              </span>
              <span className="nl-link">
                <span className="bracket" aria-hidden="true">
                  [[
                </span>
                <span className="link-text">Pricing review</span>
                <span className="bracket" aria-hidden="true">
                  ]]
                </span>
              </span>
            </span>
            <span className="caret c1" aria-hidden="true" />
          </p>
          <ul className="popover" aria-hidden="true">
            <li className="is-current">Pricing review</li>
            <li>Pricing notes</li>
            <li>Pricing sync</li>
          </ul>
        </div>
        <div className="strata">
          <div className="graph-wrap">
            <div className="hud-rail" aria-hidden="true">
              <div className="hud-title-group">
                <span className="hud-title">STRATA · CONTEXT GRAPH</span>
                <span className="hud-readout">{hudReadout}</span>
              </div>
            </div>
            <div className="canvas-frame">
              <div className="scan-grid" aria-hidden="true" />
              <span className="reg-mark reg-tl" aria-hidden="true" />
              <span className="reg-mark reg-tr" aria-hidden="true" />
              <span className="reg-mark reg-bl" aria-hidden="true" />
              <span className="reg-mark reg-br" aria-hidden="true" />
              <svg className="graph" aria-hidden="true">
                <g>
                  <rect className="band-a" x="0" y="0" width="100%" height="25%" />
                  <rect className="band-b" x="0" y="25%" width="100%" height="25%" />
                  <rect className="band-a" x="0" y="50%" width="100%" height="25%" />
                  <rect className="band-b" x="0" y="75%" width="100%" height="25%" />
                  <line className="band-edge" x1="0" y1="25%" x2="100%" y2="25%" />
                  <line className="band-edge" x1="0" y1="50%" x2="100%" y2="50%" />
                  <line className="band-edge" x1="0" y1="75%" x2="100%" y2="75%" />
                  {strata.map(([month, depth], i) => (
                    <g key={month}>
                      <text className="month" x="10" y={`${i * 25}%`} dy="16">
                        {month}
                      </text>
                      <text className="depth" x="99%" y={`${i * 25}%`} dy="16" textAnchor="end">
                        {depth}
                      </text>
                    </g>
                  ))}
                </g>
                {/* Percent space for edges: path data cannot use % units, so a nested 0–100 viewBox. */}
                <svg className="edge-layer" viewBox="0 0 100 100" preserveAspectRatio="none" width="100%" height="100%">
                  {edges.map((e) => {
                    const a = byId.get(e.a);
                    const b = byId.get(e.b);
                    if (!a || !b) return null;
                    const isNew = e === NEW_EDGE;
                    const visible = shown.has(e.a) && shown.has(e.b) && inWindow(e, start, end, mode) && (!isNew || linked);
                    const hood = linked && (e.a === SELECTED || e.b === SELECTED);
                    const cls = ['edge', visible ? (hood ? 'is-hood' : linked ? 'is-dim' : 'is-mid') : 'is-out'];
                    return (
                      <path
                        key={`${e.a}-${e.b}`}
                        className={cls.join(' ').trim()}
                        pathLength="1"
                        d={edgePath(a.x, a.y, b.x, b.y)}
                        fill="none"
                      />
                    );
                  })}
                </svg>
                <g>
                  {nodes.map((n) => (
                    <svg key={n.id} className={nodeClass(n)} x={`${n.x}%`} y={`${n.y}%`} overflow="visible">
                      <g className="node-g">
                        {linked && n.id === SELECTED ? <circle className="focus-ring" r="16" /> : null}
                        <Shape n={n} />
                        <text
                          className={`label${n.side ? ` label-${n.side}` : ''}`}
                          x={n.side === 'left' ? -12 : n.side === 'right' ? 12 : 0}
                          y={n.side ? 4 : 22}
                        >
                          {n.label}
                        </text>
                      </g>
                    </svg>
                  ))}
                </g>
              </svg>
              <p className={`strata-caption${mode === 'asof' ? ' on' : ''}`} aria-hidden="true">
                As of {dayLabel(end)}
              </p>
            </div>
          </div>
          <div className="timeline">
            <svg className="histogram" viewBox={`0 0 ${DAYS} 40`} preserveAspectRatio="none" aria-hidden="true">
              {HIST.map((h, i) => {
                const x = i * 7;
                const inside = x + 6 >= start && x <= end;
                return <rect key={x} className={inside ? 'bar-in' : 'bar-out'} x={x} y={40 - h} width="6" height={h} />;
              })}
              <rect className="brush" x={mode === 'asof' ? end : start} y="1" width={mode === 'asof' ? 1 : end - start + 1} height="38" />
            </svg>
            {demo.hydrated && (
              <>
                <label className="vh" htmlFor="win-start">
                  Window start
                </label>
                <input
                  className="thumb"
                  id="win-start"
                  type="range"
                  min="0"
                  max={TODAY}
                  value={start}
                  aria-valuetext={dayLabel(start)}
                  onChange={(e) => act({ start: Math.min(Number(e.target.value), end) })}
                />
                <label className="vh" htmlFor="win-end">
                  Window end
                </label>
                <input
                  className="thumb"
                  id="win-end"
                  type="range"
                  min="0"
                  max={TODAY}
                  value={end}
                  aria-valuetext={dayLabel(end)}
                  onChange={(e) => act({ end: Math.max(Number(e.target.value), start) })}
                />
              </>
            )}
          </div>
          <div className="timeline-controls">
            {demo.hydrated && (
              <>
                <div className="segmented" role="group" aria-label="Window">
                  {PRESETS.map(([label, days]) => (
                    <button
                      key={label}
                      type="button"
                      aria-pressed={pressed(days)}
                      onClick={() => act({ start: presetWindow(days)[0], end: TODAY, mode: 'during' })}
                    >
                      {label}
                    </button>
                  ))}
                </div>
                <div className="segmented" role="group" aria-label="Mode">
                  <button type="button" aria-pressed={mode === 'during'} onClick={() => act({ mode: 'during' })}>
                    During
                  </button>
                  <button type="button" aria-pressed={mode === 'asof'} onClick={() => act({ mode: 'asof' })}>
                    As of
                  </button>
                </div>
              </>
            )}
            <p className="readout" aria-live={live && demo.hydrated ? 'polite' : 'off'}>
              {readout}
            </p>
          </div>
          <ul className="vh" aria-label="Graph as list">
            {nodes
              .filter((n) => shown.has(n.id))
              .map((n) => (
                <li key={n.id}>
                  {n.label}, {TYPE_NAME[n.type]}
                  {linked && n.id === SELECTED ? ', selected' : ''}
                </li>
              ))}
          </ul>
          <ul className="connections">
            <li>
              <span className="conn-text">Annual first · decided in Pricing review</span>
              <span className="anchor anchor-text">00:19</span>
            </li>
          </ul>
        </div>
      </div>
    </div>
  );
}
