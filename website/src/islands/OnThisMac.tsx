// On this Mac island (add-website D17): a typeset ledger of where each model runs; a swapped-in
// model is checked before use while the in-use radio stays on Qwen3.5-9B; then a tool that would
// send something off this Mac asks first. The demonstration ends there, without running anything.
import { useDemo } from './lib/useDemo';
import { Glyph } from './lib/marks';
import { fadeIn, fadeOut, rise, type Timeline } from './lib/timeline';

function build(t: Timeline) {
  const m = t.m;
  t.els('.ledger-row:not(.swapped)').forEach((row, i) => rise(t, row, i * 60));
  rise(t, '.ledger-caption', 300);
  rise(t, '.swapped', 600);
  t.track('.progress-fill', 'transform', [
    [600, 'scaleX(0)'],
    [1500, 'none', 'linear'],
  ]);
  t.track('.st-checking', 'opacity', [
    [0, 1],
    ...fadeOut(1500, m.fade, 'linear'),
  ]);
  t.track('.st-ready', 'opacity', fadeIn(1500, m.fade, 'linear'));
  rise(t, '.confirm', 1900);
}

export default function OnThisMac() {
  const demo = useDemo({ name: 'On this Mac', loop: true, build });
  return (
    <div ref={demo.scope} className="demo mac-demo" data-demo="mac" data-step="1">
      {demo.control}
      <ul className="ledger">
        <li className="ledger-row">
          <span className="radio-cell" />
          <span className="role">Speech</span>
          <span className="model">Parakeet</span>
          <span className="place">on this Mac</span>
        </li>
        <li className="ledger-row">
          <span className="radio-cell" />
          <span className="role">Cleanup</span>
          <span className="model" />
          <span className="place">on this Mac</span>
        </li>
        <li className="ledger-row">
          <span className="radio-cell">
            <i className="radio is-on" aria-hidden="true" />
          </span>
          <span className="role">Notes and Ask</span>
          <span className="model">Qwen3.5-9B</span>
          <span className="place">on this Mac</span>
        </li>
        <li className="ledger-row">
          <span className="radio-cell" />
          <span className="role">Search</span>
          <span className="model">EmbeddingGemma 2</span>
          <span className="place">on this Mac</span>
        </li>
        <li className="ledger-row swapped">
          <span className="radio-cell">
            <i className="radio" aria-hidden="true" />
          </span>
          <span className="model model-long">mlx-community/Qwen3.5-4B-MLX-4bit</span>
          <span className="status">
            <span className="st-checking" aria-hidden="true">
              Checking
            </span>
            <span className="st-ready">Ready</span>
          </span>
          <span className="progress" aria-hidden="true">
            <i className="progress-fill" />
          </span>
        </li>
      </ul>
      <p className="ledger-caption">The notes model depends on your Mac's memory.</p>
      <div className="confirm">
        <p className="cartouche">
          <Glyph name="warn" />
          leaves this Mac: tracker.example.com
        </p>
        <p className="call">
          <code>tracker.create_issue(title: "Data-residency answer")</code>
        </p>
        <p className="product-buttons" aria-hidden="true">
          <span className="pbtn pbtn-primary">Run once</span>
          <span className="pbtn">Cancel</span>
        </p>
      </div>
    </div>
  );
}
