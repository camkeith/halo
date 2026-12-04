// Bar and notch island (add-website D16): on one stage, in sequence, never both at once: the bar
// listens, writes and types; then the same kind of dictation plays around the notch while the bar
// is absent; then the bar listens again and is paused. The island follows report 13: the shape
// leads, its content follows by 60 ms, no bounce; its strike figure is ink-2, not gold. The rest
// frame is the bar Paused with the island hull at rest. The state strip below is static markup.
import { useState } from 'react';
import { useDemo } from './lib/useDemo';
import { Glyph, Meter, latencyOf } from './lib/marks';
import { STEP_LOW, STEP_UP, fill, lower, meterPoints, upper } from './lib/meter';
import { flash, stamp, type Point, type Timeline } from './lib/timeline';

const BAR_WELL = 'inset(0px 200px 0px 0px round 12px)'; // the 36 px well of the 236 px bar
const BAR_FULL = 'inset(0px 0px 0px 0px round 12px)';
const WINGS_IN = 'inset(0px 56px 0px 56px round 0px 0px 14px 14px)'; // the 187 px hull
const WINGS_OUT = 'inset(0px 0px 0px 0px round 0px 0px 14px 14px)'; // 299 by 32

/** A listening stretch on a lobe: drawn on from the waist at `from`, then the meter until `to`. */
function listen(t: Timeline, lobe: 'up' | 'low', from: number, to: number): Point[] {
  const shape = lobe === 'up' ? upper : lower;
  const drawn = from + t.m.drawOn;
  return [
    [from, shape(0, 0)],
    [drawn, shape(lobe === 'up' ? 0.5 : 0.4, 0)],
    ...meterPoints(drawn, to - drawn, lobe === 'up' ? 'low' : 'high', 0, lobe === 'up' ? STEP_UP : STEP_LOW).slice(1),
  ];
}

function build(t: Timeline, setClock: (s: string) => void, setIsland: (s: string) => void) {
  const { quick: q, turn, drawOn, land, fade } = t.m;
  const latency = latencyOf(t.root, '.island-strike');
  // 1. The bar: a well that morphs to 236, listens, writes and types, then lands.
  const L = q + turn + 60;
  const W = L + drawOn + 900;
  const typed = W + latency;
  const C1 = typed + 60;
  // 2. The island, with the bar absent.
  const I0 = C1 + land + 200;
  const IW = I0 + 60 + drawOn + 600;
  const IS = IW + latency;
  const IC = IS + t.m.stamp + 240;
  const IL = IC + 100;
  // 3. The bar again, then Pause.
  const P3 = IL + land + 200;
  const PZ = P3 + 60 + drawOn + 600;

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
  t.track('.l-listen', 'opacity', [
    [0, 0],
    [L, 0],
    [L + q, 1],
    [W + 150, 1],
    [W + 150 + fade, 0, 'linear'],
    [P3, 0],
    [P3 + q, 1],
    [PZ, 1],
    [PZ + fade, 0, 'linear'],
  ]);
  t.track('.l-write', 'opacity', [
    [0, 0],
    [W + 150, 0],
    [W + 150 + fade, 1, 'linear'],
    [P3, 1],
    [P3 + fade, 0, 'linear'],
  ]);
  const at = (ms: number, from: number, to: number): Point[] => [
    [0, from],
    [ms, from],
    [ms + fade, to, 'linear'],
  ];
  t.track('.l-pause', 'opacity', at(PZ, 0, 1));
  t.track('.stage-bar .bar-timer', 'opacity', at(L, 0, 1));
  t.track('.stage-bar .bar-btn', 'opacity', at(L + 60, 0, 1));
  t.track('.ic-pause', 'opacity', at(PZ, 1, 0));
  t.track('.ic-resume', 'opacity', at(PZ, 0, 1));
  t.track('.stage-bar .meter', 'opacity', at(PZ, 1, 0));
  t.track('.stage-bar .glyph-paused', 'opacity', at(PZ, 0, 1));
  t.track('.stage-bar .lobe-up', 'clipPath', [
    [0, upper(0, 0)],
    ...listen(t, 'up', L, W),
    [W + t.m.stamp, upper(1, 0)],
    [P3, upper(1, 0)],
    [P3 + 1, upper(0, 0)],
    ...listen(t, 'up', P3 + 60, PZ),
  ]);
  t.track('.stage-bar .lobe-low', 'clipPath', [
    [0, lower(0, 0)],
    ...listen(t, 'low', L, W),
    [W + q, lower(0, 0)],
    [W + 150, fill(0, 0), 'linear'],
    [typed, fill(1, 0), 'linear'],
    [P3, fill(1, 0)],
    [P3 + 1, lower(0, 0)],
    ...listen(t, 'low', P3 + 60, PZ),
  ]);
  t.at(0, () => setClock('00:00'));
  t.at(L + 500, () => setClock('00:01'));
  t.at(P3, () => setClock('00:40'));
  t.at(P3 + 600, () => setClock('00:41'));

  // The island: the wings morph out of the hull, the content follows by 60 ms, the strike stamps
  // in ink-2 and holds, the content fades and the wings land into the housing.
  t.track('.wings', 'clipPath', [
    [0, WINGS_IN],
    [I0, WINGS_IN],
    [I0 + turn, WINGS_OUT, t.m.inOut],
    [IL, WINGS_OUT],
    [IL + land, WINGS_IN],
  ]);
  t.track('.wing', 'opacity', flash(I0 + 60, q, IC, 100));
  t.track('.stage-caption', 'opacity', flash(I0, q, IL, q));
  t.track('.wing-l .lobe-up', 'clipPath', [
    [0, upper(0, 0)],
    ...listen(t, 'up', I0 + 60, IW),
    [IW + t.m.stamp, upper(1, 0)],
  ]);
  t.track('.wing-l .lobe-low', 'clipPath', [
    [0, lower(0, 0)],
    ...listen(t, 'low', I0 + 60, IW),
    [IW + q, lower(0, 0)],
    [IW + 150, fill(0, 0), 'linear'],
    [IS, fill(1, 0), 'linear'],
  ]);
  t.track('.island-timer', 'opacity', [
    [0, 1],
    [IS, 1],
    [IS + q, 0],
  ]);
  stamp(t, '.island-strike', IS);
  t.at(I0, () => setIsland('00:00'));
  t.at(I0 + 700, () => setIsland('00:01'));
}

export default function BarNotch() {
  const [clock, setClock] = useState('00:41');
  const [island, setIsland] = useState('00:01');
  const demo = useDemo({
    name: 'bar and notch',
    build: (t) => build(t, setClock, setIsland),
    onStep: (k) => {
      setClock(k === 0 ? '00:00' : '00:41');
      setIsland(k === 0 ? '00:00' : '00:01');
    },
  });
  return (
    <div ref={demo.scope} className="demo stage-demo" data-demo="bar" data-step="1">
      {demo.control}
      <div className="stage" aria-hidden="true">
        <div className="stage-inner">
          <div className="island lydite">
            <span className="hull" />
            <span className="wings">
              <span className="wing wing-l">
                <Meter className="meter-island" />
              </span>
              <span className="wing wing-r">
                <span className="island-figure">
                  <span className="bar-timer island-timer">{island}</span>
                  <span className="island-strike" data-latency-ms="380">
                    0.38 s
                  </span>
                </span>
              </span>
            </span>
          </div>
          <div className="bar bar-toggle stage-bar">
            <span className="well">
              <i className="glyph-paused" />
              <Meter />
            </span>
            <span className="bar-label stack">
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
      </div>
      <p className="stage-caption" aria-hidden="true">
        Around the notch
      </p>
    </div>
  );
}
