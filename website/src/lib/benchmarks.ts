// Halo's own measurements (add-asr-benchmarks D8, D12): one loader for docs/benchmarks/results.json
// (or the file in HALO_BENCH_RESULTS, through the halo:bench-results alias in astro.config.mjs) and
// the one formatting rule every measured figure uses. Scripts/site-check.py mirrors format() and
// checks that each element's text equals format() of the value its data-measured pointer names.
import raw from 'halo:bench-results?raw';

export interface BenchSet {
  id: string;
  name: string;
  description: string;
  leaderboardName: string;
  source: string;
  revision: string;
  license: string;
  attribution: string;
  clips: number;
  hours: number;
  words: number;
  werRaw: number;
  werCleaned: number;
  rtfx: number | null;
  routes: Record<string, number>;
}

export interface LatencyFixture {
  fixture: string;
  count: number;
  inserted: number;
  p50: number | null;
  p95: number | null;
  max: number | null;
  routes: Record<string, number>;
  target: string;
}

// The dictionary-recall benchmark (add-dictionary-recall-bench D5): one dictionary of 1,000 saved terms over the
// 100 contextual Earnings-22 clips, for a cold and a warm use history.
export interface TermsRow {
  row: string;
  boostedTerms: number;
  hardFound: number;
  hardRecall: number;
  easyKept: number;
  easyRetention: number;
  falseAlarms: number;
  falseAlarmsPerThousandWords: number;
  drawnFalseAlarms: number;
  snapP50Milliseconds: number | null;
}

export interface Terms {
  protocol: string;
  measured: string;
  mac: { model: string; chip: string; memoryGB: number; macOS: string; macOSBuild: string; power: string };
  dataset: { source: string; revision: string; license: string; attribution: string; split: string; clips: number };
  models: Record<string, { repo: string; revision: string }>;
  dictionary: { size: number; names: number; drawn: number; seed: number; digest: string };
  spokenNames: number;
  hardTerms: number;
  easyTerms: number;
  distractorNames: number;
  drawnTerms: number;
  referenceWords: number;
  rows: TermsRow[];
}

export interface Results {
  measured: string;
  mac: { model: string; chip: string; memoryGB: number; macOS: string; macOSBuild: string; power: string };
  halo: { commit: string; engine: string; model: { repo: string; revision: string }; fluidAudio: string };
  normalizer: { source: string; commit: string };
  scorer: { python: string; unicode: string };
  cleanup: { deadlineMs: number; overProductDeadline: number | null };
  short: { sets: string[]; clips: number; hours: number; words: number; werRaw: number; werCleaned: number };
  sets: BenchSet[];
  reference: { name: string; version: string; retrieved: string; model: string; sets: Record<string, number | null> };
  latency?: LatencyFixture[];
  terms?: Terms;
  timingDeferred?: boolean;
}

// The exact bytes of the file, served unchanged at /benchmarks/results.json.
export const resultsText: string = raw;
export const results = JSON.parse(raw) as Results;

// The value at a JSON pointer (RFC 6901) into the results; a missing value fails the build.
export function at(pointer: string): unknown {
  let value: unknown = results;
  for (const part of pointer.split('/').slice(1)) {
    const key = part.replaceAll('~1', '/').replaceAll('~0', '~');
    if (value === null || typeof value !== 'object' || !Object.hasOwn(value, key)) {
      throw new Error(`docs/benchmarks/results.json has no value at ${pointer}`);
    }
    value = (value as Record<string, unknown>)[key];
  }
  return value;
}

// Half up, as Number.prototype.toFixed rounds a positive number.
function grouped(value: number): string {
  return Math.round(value).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ',');
}

// The one formatting rule: word error rates and published scores as a percent with two decimals,
// recall and retention as a percent with one, hours with one decimal, RTFx with one, false alarms
// per 1,000 words with two, milliseconds with one, load averages with two, text as it is, and every
// other number as an integer with thousands separators.
export function format(pointer: string, value: unknown): string {
  if (typeof value === 'string') return value;
  if (typeof value !== 'number') throw new Error(`docs/benchmarks/results.json: ${pointer} is not a number or text`);
  const key = pointer.slice(pointer.lastIndexOf('/') + 1);
  if (key.startsWith('wer') || pointer.startsWith('/reference/sets/')) return `${value.toFixed(2)}%`;
  if (key.endsWith('Recall') || key.endsWith('Retention')) return `${value.toFixed(1)}%`;
  if (key === 'hours' || key === 'rtfx') return value.toFixed(1);
  if (key === 'falseAlarmsPerThousandWords') return value.toFixed(2);
  if (key.endsWith('Milliseconds')) return value.toFixed(1);
  if (pointer.includes('/loadAverage/')) return value.toFixed(2);
  return grouped(value);
}

// The shown text for a pointer: what an element with data-measured={pointer} contains.
export function show(pointer: string): string {
  return format(pointer, at(pointer));
}

// Word accuracy: 100 minus the word error rate at a pointer, with one decimal. Its element carries
// data-measured="accuracy:<pointer>", which site-check works out again from the results file.
export function accuracy(pointer: string): string {
  const rate = at(pointer);
  if (typeof rate !== 'number') throw new Error(`docs/benchmarks/results.json: ${pointer} is not a number`);
  return `${(100 - rate).toFixed(1)}%`;
}

// A difference from the published score in words, never as a signed number (D12).
export function difference(halo: number, published: number): string {
  const points = Math.abs(halo - published).toFixed(2);
  if (points === '0.00') return 'the same as the published score';
  return `${points} points ${halo > published ? 'higher' : 'lower'} than the published score`;
}

// The latency fixture the features page quotes, when it was measured.
export function quotedLatency(): LatencyFixture | undefined {
  return results.latency?.find((f) => f.fixture === 'latency-3s' && f.p50 !== null && f.p95 !== null);
}
