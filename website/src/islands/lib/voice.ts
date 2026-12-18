// The scripted voice of the hero (redesign-website D4, D19): what a person says, word by word, and how
// loud each syllable is. The same schedule shows the words and drives the hourglass, so the gold rises
// with the word on screen. Nothing is recorded: the page never uses a microphone.

/** One spoken line and what Halo's cleanup types for it. `said` marks the words cleanup takes out with
 * a leading "-". Every pair was run through HaloCore's CleanupPipeline with the installed S1-mini. */
export interface Line {
  said: string;
  typed: string;
}

export const LINES: readonly Line[] = [
  { said: '-um can you send Maya the deck on -Thursday -no -wait Friday', typed: 'Can you send Maya the deck on Friday?' },
  {
    said: '-um let’s move the launch to -Monday -no -wait Tuesday and -uh tell the team',
    typed: 'Let’s move the launch to Tuesday and tell the team.',
  },
  { said: '-um I’ll bring -the -cake -no -wait the drinks on Saturday', typed: 'I’ll bring the drinks on Saturday.' },
];

export interface Word {
  text: string;
  cut: boolean;
  /** Ms from the start of the hold. */
  at: number;
  length: number;
}

const SYLLABLE = 165;
const GAP = 45;
const LEAD = 260; // the moment between pressing the key and speaking

/** The words of a line with their times. A filler is drawn out, and a breath comes before a correction. */
export function schedule(line: Line): Word[] {
  let at = LEAD;
  return line.said.split(' ').map((raw) => {
    const cut = raw.startsWith('-');
    const text = cut ? raw.slice(1) : raw;
    const filler = text === 'um' || text === 'uh';
    const syllables = Math.max(1, (text.replace(/e$/, '').match(/[aeiouy]+/gi) ?? []).length);
    if (text === 'no') at += 190;
    const word = { text, cut, at, length: filler ? 300 : syllables * SYLLABLE };
    at += word.length + (filler || text === 'wait' ? 170 : GAP);
    return word;
  });
}

export const spokenFor = (words: readonly Word[]): number => {
  const last = words[words.length - 1];
  return last.at + last.length;
};

/** The loudness at `ms`, 0 to 1: one rounded swell per syllable, each with its own weight. */
export function loudness(words: readonly Word[], ms: number): number {
  for (const [i, w] of words.entries()) {
    if (ms < w.at || ms >= w.at + w.length) continue;
    const n = Math.max(1, Math.round(w.length / SYLLABLE));
    const x = ((ms - w.at) / w.length) * n;
    const weight = 0.62 + 0.38 * Math.abs(Math.sin((i + 1) * 2.3 + Math.floor(x) * 1.7));
    return weight * Math.sin((x % 1) * Math.PI) ** 0.7;
  }
  return 0;
}
