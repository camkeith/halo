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
