// Remark plugin for docs/legal/*.md (add-website D23, D32), acting only on files under docs/legal/:
// 1. fails the build with "<file>:<line>: unsupported: <construct>" on anything outside the plain
//    subset the app can also show (headings ## and ###, paragraphs, flat lists, bold, inline code,
//    and links to privacy.md, terms.md or the repository);
// 2. rewrites privacy.md and terms.md link targets to /privacy/ and /terms/, keeping the fragment, and a link to
//    a section of the same document to the fragment alone;
// 3. moves the "# " title and the "Effective date: YYYY-MM-DD" line into the page frontmatter
//    (title, effectiveDate) and removes them from the body.
import { repository } from '../site';

interface MdNode {
  type: string;
  depth?: number;
  url?: string;
  value?: string;
  checked?: boolean | null;
  children?: MdNode[];
  position?: { start: { line: number } };
}

interface MdFile {
  path?: string;
  data: { astro?: { frontmatter?: Record<string, unknown> } };
}

// Every mdast node type the subset allows; any other type fails with its name below.
const ALLOWED = new Set(['root', 'heading', 'paragraph', 'text', 'strong', 'inlineCode', 'link', 'list', 'listItem']);
const NAMES: Record<string, string> = {
  blockquote: 'block quote',
  break: 'hard line break',
  code: 'code block',
  definition: 'link reference definition',
  delete: 'strikethrough',
  emphasis: 'emphasis other than bold',
  footnoteDefinition: 'footnote',
  footnoteReference: 'footnote',
  html: 'HTML',
  image: 'image',
  imageReference: 'image',
  linkReference: 'reference link',
  table: 'table',
  thematicBreak: 'thematic break',
};
const LEGAL_LINK = /^(privacy|terms)\.md(#[a-z0-9-]+)?$/;
const DATE = /^Effective date: (\d{4}-\d{2}-\d{2})$/;

class Unsupported extends Error {
  constructor(
    readonly node: MdNode,
    what: string,
  ) {
    super(what);
  }
}

function text(node: MdNode): string {
  return node.value ?? (node.children ?? []).map(text).join('');
}

function isRepositoryUrl(url: string): boolean {
  return url === repository || (url.startsWith(repository) && ['/', '?', '#'].includes(url.charAt(repository.length)));
}

function check(node: MdNode, parent: MdNode | undefined, own: string): void {
  if (!ALLOWED.has(node.type)) throw new Unsupported(node, NAMES[node.type] ?? node.type);
  if (node.type === 'heading' && (node.depth ?? 0) > 3) throw new Unsupported(node, 'heading below ###');
  if (node.type === 'heading' && node.depth === 1) throw new Unsupported(node, "second '# ' title");
  if (node.type === 'list' && parent?.type === 'listItem') throw new Unsupported(node, 'nested list');
  if (node.type === 'listItem' && typeof node.checked === 'boolean') throw new Unsupported(node, 'task list item');
  if (node.type === 'link') {
    const url = node.url ?? '';
    const legal = LEGAL_LINK.exec(url);
    if (legal) node.url = legal[1] === own && legal[2] ? legal[2] : `/${legal[1]}/${legal[2] ?? ''}`;
    else if (!isRepositoryUrl(url)) throw new Unsupported(node, `link target ${url}`);
  }
  for (const child of node.children ?? []) check(child, node, own);
}

export function legalMarkdown() {
  return (tree: MdNode, file: MdFile): void => {
    const path = String(file.path ?? '');
    const at = path.lastIndexOf('/docs/legal/');
    if (at < 0) return;
    const name = path.slice(at + 1);
    const own = path.slice(at + '/docs/legal/'.length, -'.md'.length);
    const body = tree.children ?? [];
    try {
      const [title, date] = body;
      if (!title || title.type !== 'heading' || title.depth !== 1) {
        throw new Unsupported(title ?? tree, "the first line must be the '# ' title");
      }
      const effective = date?.type === 'paragraph' ? DATE.exec(text(date)) : null;
      if (!date || !effective || date.children?.length !== 1) {
        throw new Unsupported(date ?? title, "the line after the title must be 'Effective date: YYYY-MM-DD'");
      }
      for (const child of title.children ?? []) check(child, title, own);
      body.splice(0, 2);
      for (const node of body) check(node, tree, own);
      const astro = (file.data.astro ??= {});
      astro.frontmatter = { ...astro.frontmatter, title: text(title), effectiveDate: effective[1] };
    } catch (error) {
      if (!(error instanceof Unsupported)) throw error;
      throw new Error(`${name}:${error.node.position?.start.line ?? 1}: unsupported: ${error.message}`);
    }
  };
}
