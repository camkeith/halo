// The Listening fill's liquid edge (update-website-live-mark-surface D1, D2), run with `node --test`
// by make site-check. The numbers are read from the generated tokens.css, never copied.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { levelTrack, surfacePoints } from '../src/islands/lib/meter.ts';

const css = readFileSync(new URL('../src/styles/tokens.css', import.meta.url), 'utf8');
const num = (name) => {
  const found = css.match(new RegExp(`${name}:\\s*(-?[\\d.]+)(ms|s|px)?;`));
  assert.ok(found, `${name} is in tokens.css`);
  return Number(found[1]) * (found[2] === 's' ? 1000 : 1);
};
const surface = {
  maxAmplitude: num('--live-surface-max-amplitude'),
  canvas: num('--bar-mark'),
  rateWindow: num('--live-surface-rate-window'),
  deadRate: num('--live-surface-dead-rate'),
  fullRate: num('--live-surface-full-rate'),
  attack: num('--live-surface-attack'),
  decay: num('--live-surface-decay'),
  flatRatio: num('--live-surface-flat-ratio'),
  cycles: num('--live-surface-cycles'),
  driftWidthsPerSecond: num('--live-surface-drift-widths-per-second'),
};
const tokens = { surface };
// The greatest distance from the flat level, as a percentage of the box.
const ceiling = (100 * surface.maxAmplitude) / surface.canvas;

/** The heights across the top of a keyframe's polygon, the two bottom corners checked and dropped. */
function edge([, value]) {
  const points = value.match(/^polygon\((.*)\)$/)[1].split(', ');
  assert.equal(points.length, 19);
  assert.deepEqual(points.slice(-2), ['100% 100%', '0% 100%']);
  return points.slice(0, -2).map((p) => parseFloat(p.split(' ')[1]));
}
const spread = (frame) => Math.max(...edge(frame)) - Math.min(...edge(frame));
const flat = (frame) => spread(frame) === 0;
const rising = (frames) => frames.every((f, i) => i === 0 || f[0] > frames[i - 1][0]);

test('a level that holds gives equal heights in every keyframe', () => {
  const frames = surfacePoints([[0, 0.6], [500, 0.6, true], [1000, 0.6, true]], tokens);
  assert.ok(frames.length >= 2);
  for (const frame of frames) assert.deepEqual(edge(frame), Array(17).fill(40));
});

test('a jump gives a wave within the maximum, flat again 300 ms after the level stops', () => {
  const frames = surfacePoints([[0, 0.2], [200, 0.2, true], [240, 0.8, true], [1000, 0.8, true]], tokens);
  assert.ok(rising(frames));
  assert.ok(frames.some((f) => !flat(f)), 'the jump laps');
  // Each height is printed to two decimals, so allow that much rounding.
  for (const frame of frames) {
    assert.ok(spread(frame) <= 2 * ceiling + 0.02, `spread ${spread(frame)} at ${frame[0]}`);
  }
  // Keyframes are interpolated, so the last one at or before the bound must be flat too.
  const bound = 240 + 300;
  const settled = frames.filter((f) => f[0] <= bound).at(-1);
  assert.ok(flat(settled), `still lapping at ${settled[0]}`);
  for (const frame of frames.filter((f) => f[0] >= bound)) assert.ok(flat(frame));
});

test('a still segment keeps a flat edge however far the level moves', () => {
  const frames = surfacePoints([[0, 0.9], [100, 0], [200, 0.5]], tokens);
  assert.equal(frames.length, 3);
  assert.ok(frames.every(flat));
});

test('a demo script keeps one shape, rising times and flat first and last keyframes', () => {
  const frames = surfacePoints([[140, 0], ...levelTrack(300, 2000)], tokens);
  assert.ok(rising(frames));
  assert.ok(frames.filter((f) => !flat(f)).length > 10, 'speech laps');
  for (const frame of frames) {
    for (const y of edge(frame)) assert.ok(y >= 0 && y <= 100);
    assert.ok(spread(frame) <= 2 * ceiling + 0.02);
  }
  assert.ok(flat(frames[0]));
  assert.ok(flat(frames.at(-1)));
});

// The timeline reads a keyframe with no curve as ease-out, which the release drain and the Ready fill take.
test('a still segment arrives on the timeline’s default curve, a listening one linearly', () => {
  const frames = surfacePoints([[0, 0.6], [200, 0.6, true], [340, 0.5], [500, 0]], tokens);
  const curve = (ms) => frames.find((f) => f[0] === ms)[2];
  assert.equal(curve(200), 'linear');
  assert.equal(curve(340), undefined);
  assert.equal(curve(500), undefined);
});

test('a level that only drifts, slower than the dead rate, stays flat', () => {
  const rise = surface.deadRate / 2;
  const frames = surfacePoints([[0, 0.1], [1000, 0.1 + rise, true]], tokens);
  assert.ok(frames.every(flat));
});

test('a script that ends in a jump still ends flat', () => {
  const frames = surfacePoints([[0, 0.2], [200, 0.2, true], [240, 0.8, true]], tokens);
  assert.ok(frames.some((f) => !flat(f)), 'the jump laps');
  assert.ok(flat(frames.at(-1)));
});

test('the wave stays inside the box at levels near empty and full', () => {
  const frames = surfacePoints([[0, 0.01], [100, 0.99, true], [200, 0.01, true], [300, 0.99, true]], tokens);
  assert.ok(frames.some((f) => !flat(f)), 'the jumps lap');
  for (const frame of frames) for (const y of edge(frame)) assert.ok(y >= 0 && y <= 100, `height ${y}`);
});

test('a listening segment after a still one starts flat', () => {
  const frames = surfacePoints([[0, 0.2], [100, 0.2, true], [200, 0.8], [600, 0.8, true]], tokens);
  assert.ok(frames.every(flat));
});

// A level that climbs at one steady fast rate from 100 ms to 200 ms, so the wave's shape, size, drift
// and envelope can be read back from the keyframes.
const ramp = () => surfacePoints([[0, 0.1], [100, 0.1, true], [200, 0.9, true], [700, 0.9, true]], tokens);
const flatTop = (ms) => 100 * (1 - (0.1 + (0.8 * Math.min(Math.max(ms - 100, 0), 100)) / 100));

/** The sine of the token's cycle count that best fits a keyframe: its amplitude as a percentage of the
 * box, its phase, and the greatest distance of any point from it. */
function wave(frame) {
  const top = flatTop(frame[0]);
  const points = edge(frame).map((y, i) => {
    const turn = (2 * Math.PI * surface.cycles * i) / 16;
    return [Math.sin(turn), Math.cos(turn), top - y];
  });
  const sum = (f) => points.reduce((total, p) => total + f(p), 0);
  const [ss, cc, sc] = [sum(([s]) => s * s), sum(([, c]) => c * c), sum(([s, c]) => s * c)];
  const [sd, cd] = [sum(([s, , d]) => s * d), sum(([, c, d]) => c * d)];
  const a = (sd * cc - cd * sc) / (ss * cc - sc * sc);
  const b = (cd * ss - sd * sc) / (ss * cc - sc * sc);
  return {
    at: frame[0],
    amplitude: Math.hypot(a, b),
    phase: Math.atan2(-b, a),
    error: Math.max(...points.map(([s, c, d]) => Math.abs(d - a * s - b * c))),
  };
}
const lapping = () => ramp().filter((f) => !flat(f)).map(wave);

test('the wave is a sine with the token’s cycles that reaches the full amplitude', () => {
  const waves = lapping();
  for (const w of waves) assert.ok(w.error < 0.02, `not the sine at ${w.at}: off by ${w.error}`);
  const peak = Math.max(...waves.map((w) => w.amplitude));
  assert.ok(peak > 0.95 * ceiling && peak <= ceiling + 0.01, `peak ${peak} of ${ceiling}`);
});

test('the wave is sampled 60 times a second and drifts forward at the token’s speed', () => {
  const waves = lapping().filter((w) => w.amplitude > 1);
  const step = 1000 / 60;
  const drift = (2 * Math.PI * surface.cycles * surface.driftWidthsPerSecond * step) / 1000;
  for (let i = 1; i < waves.length; i++) {
    assert.ok(Math.abs(waves[i].at - waves[i - 1].at - step) < 0.01, `gap at ${waves[i].at}`);
    const moved = (waves[i].phase - waves[i - 1].phase + 2 * Math.PI) % (2 * Math.PI);
    assert.ok(Math.abs(moved - drift) < 0.02, `drift ${moved} at ${waves[i].at}, expected ${drift}`);
  }
});

test('the wave swells on the attack time and settles on the decay time', () => {
  const waves = lapping();
  const kept = (tau) => Math.exp(-1000 / 60 / tau);
  // The level climbs at twice the full rate, so from 133 ms to 200 ms the swell heads for the maximum.
  const full = waves.filter((w) => w.at > 130 && w.at < 201);
  assert.ok(full.length >= 4);
  for (let i = 1; i < 4; i++) {
    const ratio = (ceiling - full[i].amplitude) / (ceiling - full[i - 1].amplitude);
    assert.ok(Math.abs(ratio - kept(surface.attack)) < 0.03, `attack ${ratio} at ${full[i].at}`);
  }
  // The last samples are long after the level stopped, so the swell heads for nothing.
  const tail = waves.slice(-3);
  for (let i = 1; i < 3; i++) {
    const ratio = tail[i].amplitude / tail[i - 1].amplitude;
    assert.ok(Math.abs(ratio - kept(surface.decay)) < 0.03, `decay ${ratio} at ${tail[i].at}`);
  }
});
