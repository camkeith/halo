// Hero island (add-website D11): "your voice draws the mark". The thick mark (the app icon's
// ribbon) fades in turned 180 degrees and turns upright once per page load; the fn key is
// pressed, the gold draws on from the waist and follows a scripted level; on release the truthful
// processing fill runs, then the sentence lands in the field in one piece and the hallmark stamps.
// Push-to-talk: nothing is typed until release.
import { useDemo } from './lib/useDemo';
import { Hallmark, Keycap, latencyOf } from './lib/marks';
import { hourglass } from './lib/meter';
import { fadeIn, stamp, type Point, type Timeline } from './lib/timeline';

const THICK = 10.9; // the gold spans 112 to 912 of the 1024 viewBox

let turned = false; // the 180 degree turn plays once per page load

function build(t: Timeline, _step: number, { replay }: { replay: boolean }) {
  const m = t.m;
  const turn = !replay && !turned;
  turned = true;
  if (turn) {
    t.track('.mark-turn', 'opacity', fadeIn(0, m.land));
    t.track('.mark-turn', 'transform', [
      [0, 'rotate(180deg)'],
      [240, 'rotate(180deg)'],
      [240 + m.turn, 'rotate(0deg)', m.inOut],
    ]);
  }
  const press = turn ? 760 : 200;
  const from = press + 120; // the mark drops to its ghost in 120 ms, then draws on from the waist
  const release = from + m.drawOn + 1400;
  const latency = latencyOf(t.root);
  const before: Point[] = [
    [0, 1],
    [press, 1],
  ];
  const typed = hourglass(t, '.m-up', '.m-low', THICK, { from, release, latency, before });
  const key: Point[] = [
    [0, 0],
    [press, 0],
    [press + m.quick, 1],
    [release, 1],
    [release + m.quick, 0],
  ];
  t.track('.keycap-down', 'opacity', key);
  t.track('.keycap-label', 'transform', key.map(([ms, v]): Point => [ms, `translateY(${v}px)`]));
  // Push-to-talk: nothing is typed until release (design.md D12, K2).
  t.track('.field-text', 'opacity', fadeIn(typed, m.quick));
  t.track('.c0', 'opacity', [
    [0, 1],
    [typed, 1],
    [typed + 1, 0],
  ]);
  t.track('.c1', 'opacity', [
    [0, 0],
    [typed, 0],
    [typed + 1, 1],
  ]);
  stamp(t, '.hallmark', typed + 100);
}

export default function Hero() {
  const demo = useDemo({
    name: 'hero',
    loop: true,
    build,
    // The hero is in view at load: it arms there, unless hydration came after the CSS fallback
    // revealed the end frame (D31 amendment, recorded in design.md).
    armInView: () => performance.now() < 2000,
    beforePlay: () => Promise.race([document.fonts.ready, new Promise((r) => window.setTimeout(r, 600))]),
  });
  return (
    <div ref={demo.scope} className="demo hero-demo" data-demo="hero" data-step="1">
      {demo.control}
      <div className="hero-mark" aria-hidden="true">
        <span className="mark-turn">
          <img className="m-ghost" src="/brand/halo-mark-thick.svg" alt="" />
          <img className="m-up" src="/brand/halo-mark-thick.svg" alt="" />
          <img className="m-low" src="/brand/halo-mark-thick.svg" alt="" />
        </span>
      </div>
      <div className="hero-input">
        <Keycap />
        <p className="field">
          <span className="caret c0" aria-hidden="true" />
          <span className="field-text">Lunch at noon works for me.</span>
          <span className="caret c1" aria-hidden="true" />
        </p>
      </div>
      <p className="hallmark-slot">
        <Hallmark text="on this Mac · Parakeet · 0.38 s" latency={380} />
      </p>
    </div>
  );
}
