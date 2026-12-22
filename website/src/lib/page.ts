// The features page's own script (redesign-website D26, D27): the sheet, the small-screen menu, and a link
// that points to a closed question. Everything here works without it: a sheet's button is a link to the
// full page, the sections are reached by scrolling, and a question opens with a click.

const plain = (e: MouseEvent) => !(e.button || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey);

const still = window.matchMedia('(prefers-reduced-motion: reduce)');

/** How long a part takes to open or close: the stylesheet's own time, in milliseconds. */
function openTime(): number {
  const name = still.matches ? '--dur-reduce-motion-fade' : '--dur-turn';
  const time = getComputedStyle(document.documentElement).getPropertyValue(name);
  return parseFloat(time) * (time.includes('ms') ? 1 : 1000);
}

/** A details that closes as smoothly as it opens, in WebKit too: it stays open until its transition back is
 * over. A click partway turns it around. */
const closing = new WeakMap<HTMLDetailsElement, number>();
function fold(details: HTMLDetailsElement) {
  window.clearTimeout(closing.get(details));
  if (details.classList.toggle('is-closing')) {
    closing.set(details, window.setTimeout(() => {
      details.open = false;
      details.classList.remove('is-closing');
    }, openTime()));
  }
}
for (const details of document.querySelectorAll<HTMLDetailsElement>('.faq details, .menu')) {
  details.querySelector('summary')?.addEventListener('click', (e) => {
    if (!details.open || still.matches) return;
    e.preventDefault();
    fold(details);
  });
}

/** Opens and closes with the same transition. Closing waits for it, so the sheet stays on top until it is
 * gone; opening again partway turns it around. */
function sheet(opener: HTMLAnchorElement, dialog: HTMLDialogElement) {
  let leaving = 0;
  const open = () => {
    window.clearTimeout(leaving);
    if (!dialog.open) {
      dialog.showModal();
      dialog.scrollTop = 0;
      dialog.getBoundingClientRect(); // the closed frame, so the first one moves too
    }
    dialog.classList.add('is-open');
  };
  const close = () => {
    dialog.classList.remove('is-open');
    window.clearTimeout(leaving);
    leaving = window.setTimeout(() => {
      dialog.close();
      opener.focus({ preventScroll: true }); // WebKit did not focus it on the click, so cannot return to it
    }, openTime());
  };
  opener.setAttribute('role', 'button');
  opener.setAttribute('aria-haspopup', 'dialog');
  opener.addEventListener('click', (e) => {
    if (!plain(e)) return;
    e.preventDefault();
    open();
  });
  opener.addEventListener('keydown', (e) => {
    if (e.key !== ' ') return;
    e.preventDefault();
    open();
  });
  dialog.addEventListener('cancel', (e) => {
    e.preventDefault();
    close();
  });
  let pressedOutside = false; // a drag that starts on the text and ends outside is a selection
  dialog.addEventListener('pointerdown', (e) => (pressedOutside = e.target === dialog));
  dialog.addEventListener('click', (e) => {
    if ((e.target === dialog && pressedOutside) || (e.target as Element).closest('.sheet-close')) close();
  });
}

for (const opener of document.querySelectorAll<HTMLAnchorElement>('a[data-sheet]')) {
  const dialog = document.getElementById(opener.dataset.sheet ?? '');
  if (dialog instanceof HTMLDialogElement) sheet(opener, dialog);
}

/** The target of a link within this page, with a closed question opened, so the page is already as tall as
 * it will be. */
function reveal(hash: string): HTMLElement | null {
  const target = hash.length > 1 ? document.getElementById(decodeURIComponent(hash.slice(1))) : null;
  if (target instanceof HTMLDetailsElement) {
    if (target.classList.contains('is-closing')) fold(target);
    target.open = true;
    // The question's own summary is the place: a details with a tabindex of its own takes its summary
    // out of the tab order, so the summary carries the focus instead.
    return target.querySelector('summary');
  }
  return target;
}

// Going to a target (D27). The browsers' own smooth scrolling takes from 0.2 s to 1.5 s over this page and
// stops or misses when a demonstration above the target loads on the way, so the page does it: the same
// short time for any distance, aimed at where the target is in every frame, and held there while the page
// settles. A wheel, a finger, a key or a press takes over at once. It never starts by itself except for
// the address the page was opened with, and the listeners are there only while it runs.
const SETTLE = 1500;
let halt = () => {};
function go(target: HTMLElement, time: number) {
  halt();
  const from = window.scrollY;
  const began = performance.now();
  const edge = parseFloat(getComputedStyle(document.documentElement).scrollPaddingTop) || 0;
  let frame = 0;
  const takeOver = ['wheel', 'touchstart', 'pointerdown', 'keydown'];
  halt = () => {
    cancelAnimationFrame(frame);
    for (const name of takeOver) window.removeEventListener(name, halt);
    halt = () => {};
  };
  for (const name of takeOver) window.addEventListener(name, halt, { passive: true });
  const step = (now: number) => {
    const t = time ? Math.min(1, Math.max(0, now - began) / time) : 1;
    const eased = t < 0.5 ? 4 * t ** 3 : 1 - (2 - 2 * t) ** 3 / 2;
    const end = Math.min(
      target.getBoundingClientRect().top + window.scrollY - edge,
      document.documentElement.scrollHeight - window.innerHeight,
    );
    const top = from + (end - from) * eased;
    if (Math.abs(top - window.scrollY) >= 1) window.scrollTo({ top, behavior: 'instant' });
    if (now - began < time + SETTLE) frame = requestAnimationFrame(step);
    else halt();
  };
  frame = requestAnimationFrame(step);
}

const arrived = reveal(location.hash);
// Back and Forward keep the browser's own place; only a fresh visit goes to the address.
const visit = performance.getEntriesByType('navigation')[0] as PerformanceNavigationTiming | undefined;
if (arrived && visit?.type === 'navigate') go(arrived, 0);
window.addEventListener('hashchange', () => reveal(location.hash));
window.addEventListener('popstate', () => halt()); // Back goes where the browser puts it

// The release button opens GitHub in another tab; what to do there is waiting here, under the button that
// was pressed, or under the one in view when it was the bar's or the footer's (D28).
for (const cta of document.querySelectorAll<HTMLAnchorElement>('a[data-cta]')) {
  cta.addEventListener('click', () => {
    for (const how of document.querySelectorAll<HTMLElement>('.how-after')) {
      const top = how.getBoundingClientRect().top;
      if (top > 0 && top < window.innerHeight) how.classList.add('is-open');
    }
  });
}

// One filled button in view (D28): the bar's is an outline while the hero's or the closing band's shows.
const bar = document.querySelector('.site-nav [data-cta]');
const shown = new Set<Element>();
const watch = new IntersectionObserver(
  (entries) => {
    for (const e of entries) shown[e.isIntersecting ? 'add' : 'delete'](e.target);
    bar?.classList.toggle('is-main', shown.size === 0);
  },
  { rootMargin: '-56px 0px 0px' }, // under the bar it is hidden
);
for (const main of document.querySelectorAll('.hero-act [data-cta], .closing [data-cta]')) watch.observe(main);

const shut = (d: HTMLDetailsElement) => (still.matches ? (d.open = false) : fold(d));
const menu = document.querySelector<HTMLDetailsElement>('.menu');
document.addEventListener('click', (e) => {
  const at = e.target as Element;
  const link = at.closest<HTMLAnchorElement>('a[href*="#"]');
  const target = link && plain(e) && link.pathname === location.pathname ? reveal(link.hash) : null;
  if (link && target) {
    e.preventDefault();
    if (link.hash !== location.hash) history.pushState(null, '', link.hash);
    target.focus({ preventScroll: true });
    // Up to 0.6 s for the longest way, and not much less for the shortest.
    const far = Math.abs(target.getBoundingClientRect().top);
    go(target, still.matches ? 0 : 400 + Math.min(200, far / 40));
  }
  if (menu?.open && !menu.classList.contains('is-closing') && (link || !menu.contains(at))) shut(menu);
});
document.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape' || !menu?.open) return;
  shut(menu);
  menu.querySelector('summary')?.focus();
});

export {};
