// Text splitting (add-website D10): the authored end-state text rendered as word, chunk or
// character spans, so a timeline can reveal them one by one. The split happens in the render, the
// same on the server and the client, because changing React-owned text at arm time would break
// hydration; the spans add no visible change and no style.
import { Fragment } from 'react';

/** Caption chunks of 3 to 5 words (D10): the words divided into round(words / 4) groups. */
export function chunks(text: string): string[] {
  const words = text.split(' ');
  const n = Math.max(1, Math.round(words.length / 4));
  const out: string[] = [];
  let i = 0;
  for (let c = 0; c < n; c++) {
    const size = Math.ceil((words.length - i) / (n - c));
    out.push(words.slice(i, i + size).join(' '));
    i += size;
  }
  return out;
}

interface Props {
  text: string;
  by: 'word' | 'chunk' | 'char';
  className?: string;
}

/** Renders `text` as spans with class `className` (default `w`), separated as the text was. */
export function Split({ text, by, className = 'w' }: Props) {
  const parts = by === 'char' ? Array.from(text) : by === 'word' ? text.split(' ') : chunks(text);
  const sep = by === 'char' ? '' : ' ';
  return (
    <>
      {parts.map((part, i) => (
        <Fragment key={i}>
          {i > 0 && sep}
          <span className={className}>{part}</span>
        </Fragment>
      ))}
    </>
  );
}
