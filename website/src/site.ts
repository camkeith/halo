// The site's constants (add-website D34). The owner changes the availability line here; every
// availability line on the site and the end of every page description come from it.
export const availability = 'Coming soon for Mac';
export const repository = 'https://github.com/camkeith/halo';
export const licensing = 'https://github.com/camkeith/halo/blob/develop/LICENSING.md';

// Each page's own description sentence; description() adds the availability sentence.
const descriptions = {
  index: 'Halo is a Mac app for dictation, meetings and notes that runs on your Mac.',
  notFound: 'Halo is a Mac app for dictation, meetings and notes that runs on your Mac.',
  privacy: 'How Halo handles your data: what stays on your Mac and what can leave it.',
  terms: 'The terms for using the Halo app and this website.',
  benchmarks: 'How Halo is measured: its speech recognition scored on public test sets, with the commands to repeat it.',
};

export type Page = keyof typeof descriptions;

export function isPage(name: string): name is Page {
  return Object.hasOwn(descriptions, name);
}

export function description(page: Page): string {
  return `${descriptions[page]} ${availability}.`;
}
