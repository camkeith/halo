// New tab or same tab (add-website D44): one rule for every link on the site. An off-site link
// opens in a new tab with rel="noopener noreferrer", an arrow after its text and a hidden note for
// screen readers; pages of this site, anchors and files it serves stay in the same tab.

// An absolute http or https URL whose origin is not the site's.
export function isExternal(href: string, site: string | URL): boolean {
  if (!/^https?:\/\//i.test(href)) return false;
  return new URL(href).origin !== new URL(site).origin;
}

export const NEW_TAB = { target: '_blank', rel: 'noopener noreferrer' } as const;
export const NEW_TAB_NOTE = ' (opens in a new tab)';
// The arrow glyph, a 12 unit box: a diagonal and its head, stroked in currentColor.
export const ARROW_PATH = 'M3 9 9 3M4.5 3H9v4.5';

interface HastNode {
  type: string;
  tagName?: string;
  value?: string;
  properties?: Record<string, unknown>;
  children?: HastNode[];
}

// The same rule for links in Markdown (the legal pages): a rehype step that gives each off-site
// <a> what Link.astro gives it.
export function rehypeExternalLinks({ site }: { site: string }) {
  const visit = (node: HastNode): void => {
    const href = node.properties?.href;
    if (node.tagName === 'a' && typeof href === 'string' && isExternal(href, site)) {
      Object.assign(node.properties ??= {}, NEW_TAB);
      (node.children ??= []).push(
        {
          type: 'element',
          tagName: 'svg',
          properties: { className: ['ext-arrow'], viewBox: '0 0 12 12', ariaHidden: 'true', focusable: 'false' },
          children: [{ type: 'element', tagName: 'path', properties: { d: ARROW_PATH }, children: [] }],
        },
        { type: 'element', tagName: 'span', properties: { className: ['vh'] }, children: [{ type: 'text', value: NEW_TAB_NOTE }] },
      );
    }
    for (const child of node.children ?? []) visit(child);
  };
  return (tree: HastNode): void => visit(tree);
}
