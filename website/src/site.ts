// The site's constants (add-website D34, redesign-website D1). `channel` is the one release switch:
// every button, support line, availability line and page description follows it. Flip it only when
// the build it names is public, following the preconditions in redesign-website design.md D1.
// Scripts/site-check.py reads this file as text, so each constant and each `availability` stays on
// one line as a plain quoted string.
export type Channel = 'soon' | 'dmg' | 'testflight' | 'appstore';

export const channel = 'dmg' as Channel;

export const repository = 'https://github.com/camkeith/halo';
export const licensing = 'https://github.com/camkeith/halo/blob/develop/LICENSING.md';

// Where each live channel's button goes; empty until that build is public.
export const dmgUrl = 'https://github.com/camkeith/halo/releases/download/v0.1.0/Halo-0.1.0.dmg';
export const dmgVersion = '0.1.0';
// Still 0.0.2's digest: the 0.1.0 one cannot exist before the disk image does, and site-check refuses a live
// dmg channel without a SHA-256. The lead replaces it from `shasum -a 256 build/release-local/Halo-0.1.0.dmg`
// after `make release-local`, then runs `make site-check`, before any deploy (docs/releasing.md).
export const dmgSha256 = 'ded0c344c427e32fd7f7e2def62b2859919a50fba5cef945b0aa158f91081a9c';
export const testflightUrl = '';
export const appStoreUrl = '';

interface Release {
  /** The one button label, the same in the nav, the hero, the closing band and the footer. */
  label: string;
  href: string;
  /** Ends every page description, and stands beside the button. */
  availability: string;
  /** What to know before pressing the button; for `soon`, what to do after pressing it. */
  support: string;
}

const releases: Record<Channel, Release> = {
  soon: {
    label: 'Follow the release on GitHub',
    href: repository,
    availability: 'Coming soon for Mac',
    support: 'On GitHub, choose Watch, then Custom, then Releases to hear when it is ready. Needs a free GitHub account.',
  },
  dmg: {
    label: 'Download Halo for Mac',
    href: dmgUrl,
    availability: 'Available now for Mac',
    support: `Version ${dmgVersion}. Signed and notarized. Setup then downloads about 1.1 GB of speech models.`,
  },
  testflight: {
    label: 'Join the Mac beta on TestFlight',
    href: testflightUrl,
    availability: 'In beta for Mac',
    support: 'Free beta. Each build works for up to 90 days. Opens Apple’s TestFlight.',
  },
  appstore: {
    label: 'Download on the Mac App Store',
    href: appStoreUrl,
    availability: 'Available on the Mac App Store',
    support: 'Setup then downloads about 1.1 GB of speech models.',
  },
};

export const release = releases[channel];
// A deploy builds without site-check, so a live channel without its address stops the build too.
if (!release.href) throw new Error(`site.ts: the ${channel} channel has no address`);

// Features the page shows before a standard build has them. While one is true, every place that shows it
// says "Coming next" (components/Soon.astro). Set it to false when the feature ships: the label goes, and
// Scripts/site-check.py fails if a label is missing or left behind. The sorted list of what works today,
// what is built but switched off and what is planned is in redesign-website design.md D20.
export const next = {
  people: false, // People and companies: ships in 0.0.2
  graph: false, // Graph: ships in 0.0.2
  meaning: false, // Search by meaning: ships in 0.0.2
  summaries: false, // Meeting summaries: ships in 0.0.2
  speakers: false, // Telling speakers apart: ships in 0.1.0
  tools: true, // an agent that edits and uses tools, with Undo: planned
};

// The language model the page names, in the hallmarks of Ask and of a meeting's summary: the app's default for
// a Mac with 48 GB or more. When the recommended models change, change these two lines, and the same size in
// README.md and docs/releases. Nothing else on the page names a language model.
export const askModel = 'Qwen4-35B-A3B';
export const askDownload = '3 to 31 GB';

export const requirement = 'Apple silicon, macOS 26 or later';

// Each page's own description sentence; description() adds the availability sentence.
const descriptions = {
  index:
    'Halo types what you say in any app, keeps your meetings and notes, and answers questions about them. Your voice never leaves your Mac.',
  notFound: 'Halo is a Mac app for local dictation.',
  privacy: 'How Halo handles your data: what stays on your Mac and what can leave it.',
  terms: 'The terms for using the Halo app and this website.',
  benchmarks: 'How Halo is measured: its speech recognition scored on public test sets, with the commands to repeat it.',
};

export type Page = keyof typeof descriptions;

export function isPage(name: string): name is Page {
  return Object.hasOwn(descriptions, name);
}

export function description(page: Page): string {
  return `${descriptions[page]} ${release.availability}.`;
}
