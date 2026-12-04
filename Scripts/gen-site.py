"""Generate the website's shared chrome and legal pages (add-website D22, D23).

usage: python3 -I Scripts/gen-site.py [--check]      (stdlib only, Python 3.9+)

Renders docs/legal/*.md through Scripts/site/legal.html into website/<name>.html, writes the
Scripts/site partials and the head description region between the gen-site markers of the
hand-written pages (website/index.html, website/404.html), and sets every
<span data-availability> from Scripts/site/site.json.
--check regenerates in memory, prints each out-of-date path and exits 1 if any differ.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "Scripts/site"
LEGAL = ROOT / "docs/legal"
WEB = ROOT / "website"
TOKENS = ROOT / "Design/System/tokens.json"
HAND_PAGES = ["index.html", "404.html"]
REGIONS = ["head", "nav", "footer"]
# Ids the legal template already uses.
RESERVED_IDS = {"contents"}
DATE_LINE = re.compile(r"^Effective date: (\d{4}-\d{2}-\d{2})$")
OL_ITEM = re.compile(r"^(\d+)\. (.*)$")
LINK = re.compile(r"\[([^\]]*)\]\(([^)]*)\)")
LEGAL_TARGET = re.compile(r"^(privacy|terms)\.md(#[a-z0-9-]+)?$")
AVAILABILITY = re.compile(r"(<span data-availability>)[^<]*(</span>)")


class Unsupported(Exception):
    pass


def fail(message):
    print("gen-site: " + message, file=sys.stderr)
    sys.exit(1)


def esc(text, quote=False):
    text = text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
    return text.replace('"', "&quot;") if quote else text


def link_target(target, repository):
    m = LEGAL_TARGET.match(target)
    if m:
        return m.group(1) + ".html" + (m.group(2) or "")
    if target == repository or target.startswith(repository + "/"):
        return target
    raise Unsupported("link target " + target)


def prose(text, repository):
    """Text outside code spans: links and bold, nothing else."""
    out = []
    pos = 0
    for m in LINK.finditer(text):
        out.append(plain(text[pos:m.start()]))
        href = link_target(m.group(2), repository)
        out.append('<a href="%s">%s</a>' % (esc(href, True), plain(m.group(1))))
        pos = m.end()
    out.append(plain(text[pos:]))
    html = "".join(out)
    if "*" in html:
        raise Unsupported("emphasis other than **bold**")
    return html


def plain(text):
    for token, what in (("[", "bracket"), ("]", "bracket"), ("<", "HTML"), (">", "HTML"), ("\\", "escape")):
        if token in text:
            raise Unsupported(what + " " + token)
    if re.search(r"(?<![A-Za-z0-9])_(?=\S)", text):
        raise Unsupported("underscore emphasis")
    return re.sub(r"\*\*(\S(?:.*?\S)?)\*\*", r"<strong>\1</strong>", esc(text))


def inline(text, repository):
    parts = text.split("`")
    if len(parts) % 2 == 0:
        raise Unsupported("unmatched backtick")
    return "".join(
        "<code>%s</code>" % esc(part) if i % 2 else prose(part, repository)
        for i, part in enumerate(parts)
    )


def slug(text, used):
    base = re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-") or "section"
    name, n = base, 2
    while name in used:
        name, n = "%s-%d" % (base, n), n + 1
    used.add(name)
    return name


def check_line(line):
    if line[:1] in (" ", "\t"):
        raise Unsupported("indented line")
    if line[:1] in ("|", "<", ">") or line.startswith(("```", "~~~", "* ", "+ ", "![")):
        raise Unsupported("line start " + line[:3].strip())
    if line.startswith("#") and not line.startswith(("# ", "## ", "### ")):
        raise Unsupported("heading level")
    if re.match(r"^([-*_=])\1{2,}\s*$", line):
        raise Unsupported("rule or setext heading")


def render_markdown(text, name, repository):
    """Return (title, date, toc lines, body lines) for the plain legal subset of D23.

    Raises SystemExit with "<name>:<line>: unsupported ..." on anything outside the subset.
    """
    lines = text.split("\n")
    title = date = None
    body, toc = [], []
    used = set(RESERVED_IDS)
    para = []  # (line number, text)
    list_tag = None
    lineno = 0

    def flush():
        if para:
            try:
                body.append("<p>%s</p>" % inline(" ".join(t for _, t in para), repository))
            except Unsupported as error:
                error.line = para[0][0]
                for n, text in para:
                    try:
                        inline(text, repository)
                    except Unsupported:
                        error.line = n
                        break
                raise
            del para[:]

    def close_list():
        nonlocal list_tag
        if list_tag:
            body.append("</%s>" % list_tag)
            list_tag = None

    try:
        for lineno, line in enumerate(lines, 1):
            line = line.rstrip()
            if not line:
                flush()
                close_list()
                continue
            check_line(line)
            if title is None:
                if not line.startswith("# "):
                    raise Unsupported("the first line must be the '# ' title")
                title = line[2:].strip()
                continue
            if date is None:
                m = DATE_LINE.match(line)
                if not m:
                    raise Unsupported("the line after the title must be 'Effective date: YYYY-MM-DD'")
                date = m.group(1)
                continue
            if line.startswith("# "):
                raise Unsupported("second '# ' title")
            heading = re.match(r"^(##|###) (.+)$", line)
            item = OL_ITEM.match(line)
            if heading or line.startswith("- ") or item:
                flush()
            elif list_tag:
                raise Unsupported("text right after a list item (keep the item on one line)")
            if heading:
                close_list()
                level = len(heading.group(1))
                html = inline(heading.group(2).strip(), repository)
                ident = slug(re.sub(r"<[^>]+>", "", html), used)
                body.append('<h%d id="%s">%s</h%d>' % (level, ident, html, level))
                if level == 2:
                    toc.append('<li><a href="#%s">%s</a></li>' % (ident, re.sub(r"<a [^>]*>|</a>", "", html)))
            elif line.startswith("- ") or item:
                tag = "ol" if item else "ul"
                if list_tag != tag:
                    close_list()
                    start = int(item.group(1)) if item else 1
                    body.append("<%s%s>" % (tag, ' start="%d"' % start if start != 1 else ""))
                    list_tag = tag
                body.append("<li>%s</li>" % inline(item.group(2) if item else line[2:], repository))
            else:
                para.append((lineno, line))
        lineno = len(lines)
        flush()
        close_list()
        if title is None or date is None:
            raise Unsupported("missing '# ' title or effective date")
    except Unsupported as error:
        fail("%s:%d: unsupported: %s" % (name, getattr(error, "line", lineno), error))
    return title, date, toc, body


def fill(template, values, name):
    for key, value in values.items():
        template = template.replace("{{%s}}" % key, value)
    if "{{" in template:
        fail("%s: unfilled placeholder %s" % (name, re.search(r"\{\{[^}]*\}\}", template).group(0)))
    return template


def head_region(page, config):
    descriptions = config["descriptions"]
    if page not in descriptions:
        fail("site.json: no description for " + page)
    text = esc("%s %s." % (descriptions[page], config["availability"]), True)
    return (
        '<meta name="description" content="%s">\n'
        '<meta property="og:description" content="%s">\n'
        '<meta name="twitter:description" content="%s">\n' % (text, text, text)
    )


def fill_regions(html, page, partials):
    for region in REGIONS:
        start, end = "<!-- gen-site:%s -->" % region, "<!-- /gen-site:%s -->" % region
        a, b = html.find(start), html.find(end)
        if a < 0 or b < a or html.count(start) != 1 or html.count(end) != 1:
            fail("%s: needs exactly one %s ... %s" % (page, start, end))
        html = html[: a + len(start)] + "\n" + partials[region] + html[b:]
    return html


def outputs():
    config = json.loads((SITE / "site.json").read_text(encoding="utf-8"))
    repository = config["repository"].rstrip("/")
    ground = json.loads(TOKENS.read_text(encoding="utf-8"))["color"]["ground"]
    values = {"repository": repository}
    chrome = {r: fill((SITE / ("%s.html" % r)).read_text(encoding="utf-8"), values, r + ".html") for r in REGIONS[1:]}
    availability = esc(config["availability"])

    def stamp(html):
        return AVAILABILITY.sub(lambda m: m.group(1) + availability + m.group(2), html)

    result = []
    template = (SITE / "legal.html").read_text(encoding="utf-8")
    for source in sorted(LEGAL.glob("*.md")):
        page = source.stem + ".html"
        rel = source.relative_to(ROOT)
        title, date, toc, body = render_markdown(source.read_text(encoding="utf-8"), str(rel), repository)
        html = fill(template, {
            "page_title": esc(title + " · Halo", True),
            "title": inline(title, repository),
            "date": date,
            "canonical": config["canonicalBase"] + page,
            "og_image": config["canonicalBase"] + "assets/brand/og.png",
            "theme_light": ground["light"],
            "theme_dark": ground["dark"],
            "toc": "\n".join("        " + line for line in toc),
            "body": "\n".join("      " + line for line in body),
        }, "legal.html")
        partials = dict(chrome, head=head_region(page, config))
        result.append((WEB / page, stamp(fill_regions(html, page, partials))))
    for page in HAND_PAGES:
        path = WEB / page
        if path.exists():
            partials = dict(chrome, head=head_region(page, config))
            result.append((path, stamp(fill_regions(path.read_text(encoding="utf-8"), page, partials))))
    return result


def main(argv):
    check = argv[1:] == ["--check"]
    if argv[1:] and not check:
        fail("usage: gen-site.py [--check]")
    stale = []
    for path, text in outputs():
        data = text.encode("utf-8")
        if path.exists() and path.read_bytes() == data:
            continue
        if check:
            stale.append(path)
        else:
            path.write_bytes(data)
            print("wrote " + str(path.relative_to(ROOT)))
    for path in stale:
        print("out of date: %s (run make design)" % path.relative_to(ROOT))
    return 1 if stale else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
