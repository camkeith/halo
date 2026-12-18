// Shared pieces of the demonstrations: the hallmark, the keycap, the carets and
// the small glyphs drawn in currentColor (add-website D8, D9). No Apple symbol is used.

/** Ms between letting go and the text in the demonstrations. A pace for the eye, not a measurement,
 * so no page ever shows it as a figure (redesign-website D4). */
export const DELAY = 380;

/** A hallmark: where the words were made and by what, in gold-ink, one per machine-written block
 * (D9). It never states a duration: only Benchmarks publishes figures. */
export function Hallmark({ text }: { text: string }) {
  return (
    <span className="hallmark">
      <i className="mk" aria-hidden="true" />
      {text}
    </span>
  );
}

/** The drawn "fn" keycap (D8), with a pressed layer whose opacity changes. */
export function Keycap() {
  return (
    <span className="keycap" aria-hidden="true">
      <span className="keycap-down" />
      <span className="keycap-label">fn</span>
    </span>
  );
}

type GlyphName = 'pause' | 'resume' | 'stop' | 'open' | 'hide' | 'info' | 'warn';

const paths: Record<GlyphName, string> = {
  pause: 'M5 3.5h2v9H5zM9 3.5h2v9H9z',
  resume: 'M5.5 3.5l6 4.5-6 4.5z',
  stop: 'M4.5 4.5h7v7h-7z',
  open: 'M5.5 10.5l5-5M6.5 5.5h4v4',
  hide: 'M2.5 8s2-3.5 5.5-3.5S13.5 8 13.5 8 11.5 11.5 8 11.5 2.5 8 2.5 8zM3.5 12.5l9-9',
  info: '',
  warn: '',
};

/** A 16 px glyph in currentColor; the line glyphs (open, hide) are stroked. */
export function Glyph({ name, className = '' }: { name: GlyphName; className?: string }) {
  if (name === 'info')
    return (
      <svg className={`glyph glyph-info ${className}`} viewBox="0 0 16 16" aria-hidden="true">
        <circle cx="8" cy="8" r="7" />
        <path className="glyph-cut" d="M7.1 7h1.8v5H7.1zM7.1 4h1.8v1.8H7.1z" />
      </svg>
    );
  if (name === 'warn')
    return (
      <svg className={`glyph glyph-warn ${className}`} viewBox="0 0 16 16" aria-hidden="true">
        <path d="M8 1.5l7 12.5H1z" />
        <path className="glyph-cut" d="M7.2 6h1.6v4H7.2zM7.2 11h1.6v1.6H7.2z" />
      </svg>
    );
  const line = name === 'open' || name === 'hide';
  return (
    <svg className={`glyph ${line ? 'glyph-line' : ''} ${className}`} viewBox="0 0 16 16" aria-hidden="true">
      <path d={paths[name]} />
    </svg>
  );
}
