// The live mark (add-website D42): the floating bar's state is the animation, drawn from the thick
// small ribbon. Layers, bottom to top: the 25 percent ghost, the paused ribbon (ink-3, the idle
// glyph), the dark hourglass of Writing, the gold level (revealed from the bottom by clip-path)
// and, once the island has hydrated, the Writing streak: one gold dash with a fainter tail on each
// strand's centerline, moved by stroke-dashoffset and clipped to the ribbon. The streak is drawn
// in the dark-ground gold (a .lydite scope) because it always runs on the dark hourglass. The geometry comes from
// Design/Brand/Glyphs/halo-live.json, written by the brand generator (make.py glyphs).
import live from '../../../../Design/Brand/Glyphs/halo-live.json';
import type { Point } from './timeline';

const HALF = live.halfLength; // one strand; the loop is two
const HEAD = 0.22 * HALF;
const TAIL = 0.12 * HALF;
/** One loop of the figure-eight, linear (D42: calm, about 1.4 s). */
export const LAP = 1400;
/** The half turn on ready, the hourglass turned over (D42: 240 ms, the standard ease). */
export const TURN = 240;
/** Where the still streak sits: in the lower lobe, past the crossing on the front strand. */
const STILL_AT = 0.85;

type Strand = 'front' | 'back';
type Part = 'head' | 'tail';
const STRANDS: ReadonlyArray<readonly [Strand, string, string]> = [
  ['front', live.front, live.frontClip],
  ['back', live.back, live.backClip],
];

/** The dash offset that puts the head's leading edge at loop position `u`, in strand lengths:
 * 0 the top apex on the front strand, 0.5 its crossing, 1 the bottom apex, 1.5 the crossing on
 * the back strand (where it passes under), 2 the top apex again. */
function offset(u: number, part: Part, strand: Strand): number {
  const lead = part === 'head' ? HEAD : HEAD + TAIL;
  return Number((lead - u * HALF + (strand === 'back' ? HALF : 0)).toFixed(3));
}

/** The streak's paths, for a timeline (selector suffix and the strand and part they draw). */
export const STREAK_PATHS = STRANDS.flatMap(([strand]) =>
  (['tail', 'head'] as const).map((part) => ({ selector: `.lv-${part}.lv-${strand}`, strand, part })),
);

/** One stroke-dashoffset track: the streak leaves the crossing heading into the lower lobe at
 * `from` and travels `travel` ms at one loop per LAP (whole loops end where they began). */
export function streakPoints(strand: Strand, part: Part, from: number, travel: number): Point[] {
  const u0 = 0.5;
  const u1 = u0 + (2 * travel) / LAP;
  return [
    [0, offset(u0, part, strand)],
    [from, offset(u0, part, strand)],
    [from + travel, offset(u1, part, strand), 'linear'],
  ];
}

function Streak({ id }: { id: string }) {
  return (
    <svg className="lv-streak lydite" viewBox={live.viewBox}>
      <defs>
        {STRANDS.map(([strand, , clip]) => (
          <clipPath id={`${id}-${strand}`} key={strand}>
            <path d={clip} />
          </clipPath>
        ))}
      </defs>
      {STRANDS.map(([strand, d]) => (
        <g clipPath={`url(#${id}-${strand})`} key={strand}>
          {(['tail', 'head'] as const).map((part) => {
            const dash = part === 'head' ? HEAD : TAIL;
            return (
              <path
                key={part}
                className={`lv-${part} lv-${strand}`}
                d={d}
                strokeWidth={live.streakWidth}
                strokeDasharray={`${dash.toFixed(3)} ${(2 * HALF - dash).toFixed(3)}`}
                strokeDashoffset={offset(STILL_AT, part, strand)}
              />
            );
          })}
        </g>
      ))}
    </svg>
  );
}

/** The live mark at the bar's mark size. `state` names its still frame (CSS); `streak` adds the
 * Writing streak (islands pass it once hydrated, so the page's HTML stays small); `badge` adds
 * the pause badge that overhangs the well's corner. `id` keeps the clip ids unique on the page. */
export function LiveMark({
  id,
  state,
  streak = false,
  badge = false,
}: {
  id: string;
  state: 'warm' | 'listening' | 'writing' | 'paused' | 'empty';
  streak?: boolean;
  badge?: boolean;
}) {
  return (
    <span className={`live lv-is-${state}`} aria-hidden="true">
      <i className="mk lv-ghost" />
      <i className="lv-dark" />
      <i className="lv-night" />
      <i className="mk lv-level" />
      {streak ? <Streak id={id} /> : null}
      {badge ? (
        <svg className="lv-badge" viewBox="20.5 20.5 7.5 7.5">
          <path d={live.badge} fillRule="evenodd" />
        </svg>
      ) : null}
    </span>
  );
}
