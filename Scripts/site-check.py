"""Check the built website and its sources (add-website design.md D36).

usage: SITE_URL=<origin>/ python3 -I Scripts/site-check.py      (stdlib only, Python 3.9+)

Run by `make site-check` after `astro build`, which sets SITE_URL. Prints one
`FAIL site-check: <file>:<line>: <reason>` line per problem and exits 1, or `ok site-check`;
always prints each page's byte totals and the JavaScript total. Banned phrases are built from
parts and the em dash is searched by code point, so this file never matches its own rules.
"""
from __future__ import annotations

import base64
import gzip
import hashlib
import json
import os
import re
import sys
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parent.parent
WEB = ROOT / "website"
DIST = WEB / "dist"
SRC = WEB / "src"
PUBLIC = WEB / "public"
INFRA = ROOT / "infra" / "website"
CSP_FILE = INFRA / "content-security-policy.txt"
TOKENS = ROOT / "Design" / "System" / "tokens.json"
BRAND_SOURCES = [ROOT / "Design" / "Brand" / "logo", ROOT / "Design" / "Brand" / "Glyphs"]
FONT_SOURCES = ROOT / "Packages" / "HaloUI" / "Sources" / "HaloUI" / "Resources" / "Fonts"
DEPLOY_SCRIPT = ROOT / "Scripts" / "site-deploy.sh"

REPOSITORY = "https://github.com/camkeith/halo"
SVG_NAMESPACES = {"http" + "://www.w3.org/2000/svg", "http" + "://www.w3.org/1999/xlink"}
EM_DASH = chr(0x2014)
BANNED_PHRASE = re.compile("open" + r"[\s-]*" + "source", re.IGNORECASE)
COMPETITORS = re.compile(
    r"\b(Wispr|Granola|Otter|Superwhisper|MacWhisper|VoiceInk|Fireflies|Obsidian|Slack|Zoom|Figma)\b",
    re.IGNORECASE,
)
NETWORK_APIS = re.compile(
    r"fetch\(|XMLHttpRequest|WebSocket|EventSource|sendBeacon|document\.cookie|"
    r"localStorage|sessionStorage|indexedDB|import\("
)
TF_LOGGING = re.compile(
    r"logging_config|aws_s3_bucket_logging|realtime_log_config|aws_cloudwatch_log_delivery|target_bucket"
)

KB = 1024
BUDGET_MARKUP = 200 * KB  # HTML, CSS and SVG per page
BUDGET_FONTS = 200 * KB
BUDGET_NON_JS = 450 * KB  # everything but JavaScript on the features page
BUDGET_NON_JS_OTHER = 300 * KB  # privacy, terms and 404
BUDGET_JS_GZIP = 110 * KB  # the features page, gzip -9 (D31)
NOT_LOADED = {"og.png", "apple-touch-icon.png"}  # metadata targets a page never loads

URL = re.compile(r"(xmlns(?::[\w-]+)?\s*=\s*[\"'])?(https?://[^\s\"'<>()\[\]{}\\`]+)")
PROTOCOL_RELATIVE = re.compile(
    r"(?:\b(?:src|href|srcset|poster|data|action|component-url|renderer-url)\s*=\s*\{?\s*[\"'`]"
    r"|url\(\s*[\"']?|@import\s+[\"'])//"
)
CSS_REF = re.compile(r"url\(\s*([\"']?)([^\"')]+)\1\s*\)|@import\s+([\"'])([^\"']+)\3")
JS_IMPORT = re.compile(
    r"\b(?:import|export)\s*(?:[\w$*{}\s,]+?\s*from\s*)?[\"']([^\"']+\.m?js)[\"']"
    r"|\bimport\(\s*[\"']([^\"']+\.m?js)[\"']\s*\)"
)
COLOR_FUNCTION = re.compile(r"\b(rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\(")
HEX_ANY = re.compile(r"#[0-9a-fA-F]{3,8}\b")
HEX_JS = re.compile(r"#[0-9a-fA-F]{6}(?:[0-9a-fA-F]{2})?\b")
CSS_COLOR_DECL = re.compile(
    r"(?<![\w-])(?:-webkit-)?(?:color|background(?:-color)?"
    r"|border(?:-(?:top|right|bottom|left|block|inline)(?:-start|-end)?)?(?:-color)?"
    r"|outline(?:-color)?|fill|stroke|stop-color|flood-color|lighting-color|box-shadow|text-shadow"
    r"|text-decoration(?:-color)?|caret-color|accent-color|column-rule(?:-color)?|scrollbar-color"
    r"|tap-highlight-color|text-fill-color|text-stroke-color)\s*:\s*([^;{}]+)"
)
MARKUP_COLOR_ATTR = re.compile(
    r"\b(?:fill|stroke|color|stop-?[cC]olor|flood-?[cC]olor|lighting-?[cC]olor|background(?:-?[cC]olor)?"
    r"|border-?[cC]olor|outline-?[cC]olor)\s*[:=]\s*\{?\s*[\"'`]([^\"'`]*)[\"'`]"
)
NAMED_COLORS = set(
    """aliceblue antiquewhite aqua aquamarine azure beige bisque black blanchedalmond blue blueviolet
    brown burlywood cadetblue chartreuse chocolate coral cornflowerblue cornsilk crimson cyan darkblue
    darkcyan darkgoldenrod darkgray darkgreen darkgrey darkkhaki darkmagenta darkolivegreen darkorange
    darkorchid darkred darksalmon darkseagreen darkslateblue darkslategray darkslategrey darkturquoise
    darkviolet deeppink deepskyblue dimgray dimgrey dodgerblue firebrick floralwhite forestgreen fuchsia
    gainsboro ghostwhite gold goldenrod gray green greenyellow grey honeydew hotpink indianred indigo
    ivory khaki lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral lightcyan
    lightgoldenrodyellow lightgray lightgreen lightgrey lightpink lightsalmon lightseagreen lightskyblue
    lightslategray lightslategrey lightsteelblue lightyellow lime limegreen linen magenta maroon
    mediumaquamarine mediumblue mediumorchid mediumpurple mediumseagreen mediumslateblue
    mediumspringgreen mediumturquoise mediumvioletred midnightblue mintcream mistyrose moccasin
    navajowhite navy oldlace olive olivedrab orange orangered orchid palegoldenrod palegreen
    paleturquoise palevioletred papayawhip peachpuff peru pink plum powderblue purple rebeccapurple red
    rosybrown royalblue saddlebrown salmon sandybrown seagreen seashell sienna silver skyblue slateblue
    slategray slategrey snow springgreen steelblue tan teal thistle tomato turquoise violet wheat white
    whitesmoke yellow yellowgreen""".split()
)

VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"}
FOCUSABLE = {"button", "input", "select", "textarea", "iframe", "summary"}
LOAD_ATTRS = ("src", "poster", "data", "component-url", "renderer-url", "before-hydration-url")
JS_ATTRS = ("component-url", "renderer-url", "before-hydration-url")
DESCRIPTION_METAS = {"description", "og:description", "twitter:description"}

failures: list[str] = []


def fail(path: Path, line: int, reason: str) -> None:
    failures.append(f"FAIL site-check: {rel(path)}:{line}: {reason}")


def rel(path: Path) -> str:
    try:
        return str(path.relative_to(ROOT))
    except ValueError:
        return str(path)


def line_of(text: str, pos: int) -> int:
    return text.count("\n", 0, pos) + 1


def read_text(path: Path) -> str | None:
    """The file as UTF-8 text, or None for a binary file."""
    data = path.read_bytes()
    if b"\0" in data:
        return None
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return None


# ---------------------------------------------------------------- sources


def source_files() -> list[Path]:
    files = [p for base in (SRC, PUBLIC) for p in sorted(base.rglob("*")) if p.is_file()]
    files.append(WEB / "astro.config.mjs")
    files += sorted((ROOT / "docs" / "legal").glob("*.md"))
    if INFRA.is_dir():
        for p in sorted(INFRA.rglob("*")):
            parts = p.relative_to(INFRA).parts
            if p.is_file() and ".terraform" not in parts and ".tfstate" not in p.name:
                files.append(p)
    for p in (ROOT / "Scripts/site-check.py", DEPLOY_SCRIPT, ROOT / ".github/workflows/website.yml"):
        if p.exists():
            files.append(p)
    return files


def check_copies() -> set[Path]:
    """Rule 6: brand SVGs and font licenses are byte copies; returns the identical ones (exempt)."""
    identical = set()
    pairs = []
    for p in sorted((PUBLIC / "brand").glob("*")):
        sources = [d / p.name for d in BRAND_SOURCES if (d / p.name).is_file()]
        pairs.append((p, sources[0] if sources else None, "Design/Brand/logo or Design/Brand/Glyphs"))
    for p in sorted((PUBLIC / "fonts").glob("*")):
        source = FONT_SOURCES / p.name
        pairs.append((p, source if source.is_file() else None, rel(FONT_SOURCES)))
    for copy, source, where in pairs:
        if source is None:
            fail(copy, 1, f"no source file of the same name in {where}")
        elif copy.read_bytes() != source.read_bytes():
            fail(copy, 1, f"differs from its source {rel(source)}")
        else:
            identical.add(copy)
    return identical


def check_urls(path: Path, text: str) -> None:
    """Rule 1 for a source or built text file."""
    for m in URL.finditer(text):
        url = m.group(2).rstrip(".,;:")
        if allowed_repository(url) or (m.group(1) and url in SVG_NAMESPACES):
            continue
        # The deploy script builds SITE_URL from a shell variable (the Terraform output), not a fixed address.
        if path == DEPLOY_SCRIPT and url.split("://", 1)[1].startswith("$"):
            continue
        fail(path, line_of(text, m.start(2)), f"absolute URL {url}")
    for m in PROTOCOL_RELATIVE.finditer(text):
        fail(path, line_of(text, m.start()), "protocol-relative URL")


def allowed_repository(url: str) -> bool:
    return url == REPOSITORY or (url.startswith(REPOSITORY) and url[len(REPOSITORY)] in "/?#")


def check_em_dash(path: Path, text: str) -> None:
    """Rule 5."""
    for number, line in enumerate(text.split("\n"), 1):
        if EM_DASH in line:
            fail(path, number, "em dash")


def check_phrases(path: Path, text: str, competitors: bool) -> None:
    """Rule 7."""
    for m in BANNED_PHRASE.finditer(text):
        fail(path, line_of(text, m.start()), f'banned phrase "{m.group(0)}"')
    if competitors:
        for m in COMPETITORS.finditer(text):
            fail(path, line_of(text, m.start()), f'third-party name "{m.group(0)}" on the features or 404 page')


def blank(m: re.Match) -> str:
    """Replaces a match with its newlines only, so line numbers stay right."""
    return "\n" * m.group(0).count("\n")


def named_colors_in(value: str) -> list[str]:
    value = re.sub(r"url\([^)]*\)", " ", value)
    while re.search(r"var\([^()]*\)", value):
        value = re.sub(r"var\([^()]*\)", " ", value)
    value = re.sub(r"--[\w-]+", " ", value)
    return [w for w in re.findall(r"[A-Za-z]+", value) if w.lower() in NAMED_COLORS]


def check_css_colors(path: Path, text: str, offset_text: str | None = None, offset: int = 0) -> None:
    """Rule 6 over CSS text; offset maps positions back into the whole file for line numbers."""
    whole = offset_text if offset_text is not None else text
    css = re.sub(r"/\*.*?\*/", blank, text, flags=re.S)
    for m in HEX_ANY.finditer(css):
        if len(m.group(0)) - 1 in (3, 4, 6, 8):
            fail(path, line_of(whole, offset + m.start()), f"literal color {m.group(0)} outside tokens.css")
    for m in COLOR_FUNCTION.finditer(css):
        fail(path, line_of(whole, offset + m.start()), f"literal color {m.group(1)}() outside tokens.css")
    for m in CSS_COLOR_DECL.finditer(css):
        for name in named_colors_in(m.group(1)):
            fail(path, line_of(whole, offset + m.start()), f"named color {name} outside tokens.css")


def check_markup_colors(path: Path, text: str) -> None:
    """Rule 6 over .astro, .ts and .tsx: color functions, hex strings and color attributes or props."""
    if path.suffix == ".astro":
        for m in re.finditer(r"(<style[^>]*>)(.*?)</style>", text, flags=re.S):
            check_css_colors(path, m.group(2), text, m.start(2))
        for m in re.finditer(r"\bstyle\s*=\s*\"([^\"]*)\"", text):
            check_css_colors(path, m.group(1), text, m.start(1))
        code = re.sub(r"<style[^>]*>.*?</style>", blank, text, flags=re.S)
    else:
        code = text
    for m in COLOR_FUNCTION.finditer(code):
        fail(path, line_of(code, m.start()), f"literal color {m.group(1)}() outside tokens.css")
    for m in HEX_JS.finditer(code):
        fail(path, line_of(code, m.start()), f"literal color {m.group(0)} outside tokens.css")
    for m in MARKUP_COLOR_ATTR.finditer(code):
        value = m.group(1)
        short = [h for h in HEX_ANY.findall(value) if len(h) - 1 in (3, 4)]
        for name in short + named_colors_in(value):
            fail(path, line_of(code, m.start()), f"literal color {name} outside tokens.css")


def check_sources(identical: set[Path]) -> None:
    tokens_css = SRC / "styles" / "tokens.css"
    for path in source_files():
        text = read_text(path)
        if text is None or path in identical:
            continue
        check_urls(path, text)
        check_em_dash(path, text)
        own_code = path.is_relative_to(SRC) and path.suffix in (".ts", ".tsx", ".astro")
        check_phrases(path, text, competitors=own_code)
        if own_code:
            for m in NETWORK_APIS.finditer(text):
                fail(path, line_of(text, m.start()), f"network, cookie or storage API {m.group(0)}")
        if path.is_relative_to(SRC) and path != tokens_css:
            if path.suffix == ".css":
                check_css_colors(path, text)
            elif path.suffix in (".ts", ".tsx", ".astro"):
                check_markup_colors(path, text)
        if path.is_relative_to(INFRA):
            if path.suffix == ".tf":
                for m in TF_LOGGING.finditer(text):
                    fail(path, line_of(text, m.start()), f"logging resource or setting {m.group(0)} (no access logs)")
            if path.suffix == ".tf" or (path.suffix == ".js" and path.parent.name == "functions"):
                for m in re.finditer(r"console\.log", text):
                    fail(path, line_of(text, m.start()), "console.log sends request data to CloudWatch Logs")


# ---------------------------------------------------------------- built pages


class Page(HTMLParser):
    """One built HTML page: its elements with their context, ids, inline code and text."""

    def __init__(self, path: Path):
        super().__init__(convert_charrefs=True)
        self.path = path
        self.stack: list[dict] = []
        self.elements: list[dict] = []
        self.inline: list[tuple[str, str, int]] = []  # (script or style, content, line)
        self.texts: list[tuple[str, int, bool]] = []  # (text, line, inside data-availability)
        text = path.read_text(encoding="utf-8")
        self.text = text
        self.feed(text)
        self.close()
        while self.stack:
            self._finish(self.stack.pop())

    def handle_starttag(self, tag, attrs):
        self._start(tag, attrs, tag in VOID)

    def handle_startendtag(self, tag, attrs):
        self._start(tag, attrs, True)

    def _start(self, tag, attrs, closed):
        a = {k: (v if v is not None else "") for k, v in attrs}
        parent = self.stack[-1] if self.stack else None
        node = {
            "tag": tag,
            "attrs": a,
            "line": self.getpos()[0],
            "parent": parent,
            "hidden": bool(parent and parent["hidden"]) or a.get("aria-hidden") == "true",
            "availability": bool(parent and parent["availability"]) or "data-availability" in a,
            "text": [],
            "named": False,
        }
        self.elements.append(node)
        if tag == "title" and parent and parent["tag"] == "svg":
            parent["named"] = True
        if closed:
            self._finish(node)
        else:
            self.stack.append(node)

    def handle_endtag(self, tag):
        if not any(n["tag"] == tag for n in self.stack):
            return
        while self.stack:
            node = self.stack.pop()
            self._finish(node)
            if node["tag"] == tag:
                break

    def handle_data(self, data):
        if not self.stack:
            return
        top = self.stack[-1]
        for node in self.stack:
            if "data-latency-ms" in node["attrs"] or node is top and node["tag"] in ("script", "style", "title"):
                node["text"].append(data)
        if top["tag"] not in ("script", "style") and data.strip():
            self.texts.append((data, self.getpos()[0], top["availability"]))

    def _finish(self, node):
        tag, a, line = node["tag"], node["attrs"], node["line"]
        text = "".join(node["text"])
        if tag in ("script", "style") and "src" not in a:
            self.inline.append((tag, text, line))
        if "data-latency-ms" in a:  # rule 9
            value = a["data-latency-ms"]
            shown = re.sub("[" + chr(0xA0) + chr(0x202F) + "]", " ", text)
            expected = f"{int(value) / 1000:.2f} s" if value.isdigit() else None
            if expected is None or expected not in shown:
                fail(self.path, line, f'hallmark data-latency-ms="{value}" does not show {expected or "a number"}')
        if tag == "svg" and not (node["parent"] and self._inside_svg(node["parent"])):  # rule 3
            named = node["named"] or a.get("aria-label") or a.get("aria-labelledby")
            if not (node["hidden"] or named or a.get("role") in ("presentation", "none")):
                fail(self.path, line, "svg without aria-hidden or an accessible name")

    @staticmethod
    def _inside_svg(node):
        while node:
            if node["tag"] == "svg":
                return True
            node = node["parent"]
        return False

    def ids(self) -> set[str]:
        return {n["attrs"]["id"] for n in self.elements if "id" in n["attrs"]}

    def metas(self) -> dict[str, list[dict]]:
        out: dict[str, list[dict]] = {}
        for n in self.elements:
            if n["tag"] == "meta":
                key = n["attrs"].get("name") or n["attrs"].get("property")
                if key:
                    out.setdefault(key, []).append(n["attrs"])
        return out

    def links(self, rel_value: str) -> list[str]:
        return [
            n["attrs"].get("href", "")
            for n in self.elements
            if n["tag"] == "link" and rel_value in n["attrs"].get("rel", "").split()
        ]


pages: dict[Path, Page] = {}


def page(path: Path) -> Page:
    if path not in pages:
        pages[path] = Page(path)
    return pages[path]


def is_external(ref: str) -> bool:
    parts = urlsplit(ref)
    return bool(parts.scheme or parts.netloc) or ref.startswith("//")


def resolve(origin: Path, ref: str) -> tuple[Path | None, str, str]:
    """The dist file a same-origin reference names, its fragment, and an error or ''."""
    parts = urlsplit(ref)
    path = unquote(parts.path)
    if not path:
        return origin, parts.fragment, ""
    base = DIST if path.startswith("/") else origin.parent
    target = (base / path.lstrip("/")).resolve()
    if not target.is_relative_to(DIST.resolve()):
        return None, "", "points outside the site"
    if path.endswith("/"):
        target = target / "index.html"
    elif target.is_dir():
        return None, "", "names a directory without the trailing slash"
    if not target.is_file():
        return None, "", "does not resolve to a file in website/dist"
    return target, parts.fragment, ""


def srcset_urls(value: str) -> list[str]:
    return [c.strip().split()[0] for c in value.split(",") if c.strip()]


def css_refs(css_path: Path) -> list[tuple[str, int]]:
    text = css_path.read_text(encoding="utf-8")
    return [(m.group(2) or m.group(4), line_of(text, m.start())) for m in CSS_REF.finditer(text)]


def check_reference(origin: Path, line: int, ref: str, load: bool) -> Path | None:
    """Rules 2 and 4 for one reference; returns the resolved file when it is one."""
    ref = ref.strip()
    if not ref or ref.startswith(("mailto:", "data:")) and not load:
        return None
    if is_external(ref):
        if load:
            fail(origin, line, f"loads {ref} from another origin (same-origin loads only)")
        return None
    target, fragment, error = resolve(origin, ref)
    if error:
        fail(origin, line, f"{ref} {error}")
        return None
    if fragment and target.suffix == ".html" and fragment not in page(target).ids():
        fail(origin, line, f"{ref}: no element with id {fragment!r} in {rel(target)}")
    return target


def page_loads(p: Page) -> tuple[set[Path], set[Path]]:
    """The files the page loads (not JavaScript) and its script files, each once; checks rules 2 and 4."""
    files: set[Path] = set()
    scripts: set[Path] = set()
    for n in p.elements:
        tag, a, line = n["tag"], n["attrs"], n["line"]
        if tag == "a" and "href" in a:
            check_reference(p.path, line, a["href"], load=False)
        if tag == "link" and "href" in a:
            rels = a.get("rel", "").split()
            if "canonical" in rels or "alternate" in rels:
                continue
            target = check_reference(p.path, line, a["href"], load=True)
            if target and "apple-touch-icon" not in rels:
                (scripts if target.suffix in (".js", ".mjs") else files).add(target)
        for name in LOAD_ATTRS:
            if name in a:
                target = check_reference(p.path, line, a[name], load=True)
                if target:
                    is_js = tag == "script" or name in JS_ATTRS
                    (scripts if is_js else files).add(target)
        if "srcset" in a:
            for url in srcset_urls(a["srcset"]):
                target = check_reference(p.path, line, url, load=True)
                if target:
                    files.add(target)
    for css in [f for f in files if f.suffix == ".css"]:
        for ref, line in css_refs(css):
            target = check_reference(css, line, ref, load=True)
            if target:
                files.add(target)
    return {f for f in files if f.name not in NOT_LOADED}, scripts


def script_closure(roots: set[Path]) -> set[Path]:
    """The scripts and every module they import, statically or dynamically."""
    seen: set[Path] = set()
    todo = list(roots)
    while todo:
        path = todo.pop()
        if path in seen:
            continue
        seen.add(path)
        text = path.read_text(encoding="utf-8")
        for m in JS_IMPORT.finditer(text):
            ref = m.group(1) or m.group(2)
            if is_external(ref):
                fail(path, line_of(text, m.start()), f"imports {ref} from another origin")
                continue
            target, _, error = resolve(path, ref)
            if error:
                fail(path, line_of(text, m.start()), f"import {ref} {error}")
            elif target:
                todo.append(target)
    return seen


def gz(data: bytes) -> int:
    return len(gzip.compress(data, compresslevel=9, mtime=0))


def check_page(path: Path, site_url: str, availability: str, ground: dict) -> tuple[str, int]:
    p = page(path)
    name = path.relative_to(DIST).as_posix()
    is_index = name == "index.html"
    is_404 = name == "404.html"
    url_path = "" if is_index else name[: -len("index.html")] if name.endswith("/index.html") else name

    metas = p.metas()

    def meta(key: str) -> str | None:
        found = metas.get(key)
        return found[0].get("content") if found else None

    site_values = {}
    for n in p.elements:
        tag, a, line = n["tag"], n["attrs"], n["line"]
        if tag == "link" and "canonical" in a.get("rel", "").split():
            site_values["href"] = a.get("href", "")
        # Rule 1: absolute URLs in attributes; the SITE_URL origin only in canonical, og:url and og:image.
        for key, value in a.items():
            for m in URL.finditer(value):
                url = m.group(2)
                if allowed_repository(url) or (key.startswith("xmlns") and url in SVG_NAMESPACES):
                    continue
                site_slot = (tag == "link" and key == "href" and "canonical" in a.get("rel", "").split()) or (
                    tag == "meta" and key == "content" and a.get("property") in ("og:url", "og:image")
                )
                if site_slot and url.startswith(site_url):
                    continue
                fail(path, line, f"absolute URL {url} in {tag} {key}")
            if value.strip().startswith("//"):
                fail(path, line, f"protocol-relative URL in {tag} {key}")
            # Rule 8: the availability string only in data-availability elements and description metas.
            if availability in value and not (
                tag == "meta" and key == "content" and (a.get("name") or a.get("property")) in DESCRIPTION_METAS
            ):
                fail(path, line, f'"{availability}" in the {key} attribute of {tag} outside data-availability')
        if "style" in a:
            fail(path, line, f"style attribute on {tag} (CSP forbids inline styles; use a class)")
        for key in a:
            if key.startswith("on"):
                fail(path, line, f"inline event handler {key} on {tag} (CSP)")
        if tag in ("iframe", "embed", "object", "form"):
            fail(path, line, f"{tag} element")
        # Rule 14 (D44): an off-site link opens in a new tab, a link to this site stays in the tab.
        if tag == "a" and "href" in a:
            href = a["href"].strip()
            off_site = bool(re.match(r"https?://", href, re.I)) and not href.startswith(site_url)
            if off_site and (a.get("target") != "_blank" or "noopener" not in a.get("rel", "").split()):
                fail(path, line, f'off-site link {href} without target="_blank" and rel="noopener noreferrer" (D44)')
            if not off_site and "target" in a:
                fail(path, line, f"same-site link {href} with a target (D44: pages, anchors and files stay in the tab)")
        if tag == "img" and "alt" not in a:
            fail(path, line, f"img without alt ({a.get('src', '')})")
        focusable = (
            tag in FOCUSABLE and a.get("type") != "hidden"
            or (tag == "a" and "href" in a)
            or "tabindex" in a
        ) and a.get("tabindex", "").strip() != "-1"
        if focusable and n["hidden"]:
            fail(path, line, f"focusable {tag} inside an aria-hidden element")
        if tag == "base":
            fail(path, line, "base element")
    seen_ids: dict[str, int] = {}
    for n in p.elements:
        id_value = n["attrs"].get("id")
        if id_value is not None:
            if id_value in seen_ids:
                fail(path, n["line"], f"duplicate id {id_value!r} (first on line {seen_ids[id_value]})")
            seen_ids.setdefault(id_value, n["line"])

    # Rule 1 and 5 over text, including inline code; rule 7; rule 8 over visible text.
    for text, line, inside in p.texts:
        for m in URL.finditer(text):
            if not allowed_repository(m.group(2)):
                fail(path, line, f"absolute URL {m.group(2)} in page text")
        if availability in text and not inside:
            fail(path, line, f'"{availability}" outside a data-availability element')
    for _, code, line in p.inline:
        for m in URL.finditer(code):
            if not allowed_repository(m.group(2)):
                fail(path, line, f"absolute URL {m.group(2)} in inline code")
    check_em_dash(path, p.text)
    check_phrases(path, p.text, competitors=is_index or is_404)

    # Rule 10: metadata.
    html = next((n for n in p.elements if n["tag"] == "html"), None)
    if not html or html["attrs"].get("lang") != "en":
        fail(path, 1, 'html element without lang="en"')
    h1 = sum(1 for n in p.elements if n["tag"] == "h1")
    if h1 != 1:
        fail(path, 1, f"{h1} h1 elements (one expected)")
    titles = [n for n in p.elements if n["tag"] == "title" and n["parent"] and n["parent"]["tag"] == "head"]
    if len(titles) != 1 or not "".join(titles[0]["text"]).strip():
        fail(path, 1, "missing title")
    if not any(n["tag"] == "meta" and "charset" in n["attrs"] for n in p.elements):
        fail(path, 1, "missing meta charset")
    required = ["viewport", "og:title", "og:type", "og:image:alt", "twitter:card"]
    for key in required:
        if not meta(key):
            fail(path, 1, f"missing meta {key}")
    for key in ("description", "og:description"):
        value = meta(key)
        if not value:
            fail(path, 1, f"missing meta {key}")
        elif not value.endswith(f"{availability}."):
            fail(path, 1, f'meta {key} does not end with "{availability}."')
    if not meta("og:image"):
        fail(path, 1, "missing meta og:image")
    elif meta("og:image") != f"{site_url}og.png":
        fail(path, 1, f"og:image is {meta('og:image')}, expected {site_url}og.png")
    canonical = p.links("canonical")
    if is_404:
        if canonical or meta("og:url"):
            fail(path, 1, "404 page with a canonical or og:url")
        if meta("robots") != "noindex":
            fail(path, 1, '404 page without meta robots "noindex"')
    else:
        expected = site_url + url_path
        if canonical != [expected]:
            fail(path, 1, f"canonical is {canonical}, expected {expected}")
        if meta("og:url") != expected:
            fail(path, 1, f"og:url is {meta('og:url')!r}, expected {expected}")
    themes = {m.get("media", ""): m.get("content") for m in metas.get("theme-color", [])}
    want = {"(prefers-color-scheme: light)": ground["light"], "(prefers-color-scheme: dark)": ground["dark"]}
    if themes != want:
        fail(path, 1, f"theme-color metas {themes} differ from tokens.json ground {want}")
    for rel_value in ("icon", "apple-touch-icon"):
        if not p.links(rel_value):
            fail(path, 1, f"missing link rel={rel_value}")

    # Rules 2, 4 and 12: loads, links and budgets.
    files, script_roots = page_loads(p)
    markup = len(p.text.encode("utf-8")) + sum(f.stat().st_size for f in files if f.suffix in (".css", ".svg", ".html"))
    fonts = sum(f.stat().st_size for f in files if f.suffix in (".woff2", ".woff", ".ttf", ".otf"))
    non_js = len(p.text.encode("utf-8")) + sum(f.stat().st_size for f in files)
    scripts = script_closure(script_roots)
    inline_js = [code for kind, code, _ in p.inline if kind == "script"]
    js = sum(gz(s.read_bytes()) for s in scripts) + sum(gz(c.encode("utf-8")) for c in set(inline_js))
    if markup > BUDGET_MARKUP:
        fail(path, 1, f"HTML, CSS and SVG {markup:,} bytes over the {BUDGET_MARKUP:,} byte budget")
    if fonts > BUDGET_FONTS:
        fail(path, 1, f"fonts {fonts:,} bytes over the {BUDGET_FONTS:,} byte budget")
    non_js_budget = BUDGET_NON_JS if is_index else BUDGET_NON_JS_OTHER
    if non_js > non_js_budget:
        fail(path, 1, f"page weight without JavaScript {non_js:,} bytes over the {non_js_budget:,} byte budget")
    script_elements = [n for n in p.elements if n["tag"] == "script"]
    if is_index:
        if js > BUDGET_JS_GZIP:
            fail(path, 1, f"JavaScript {js:,} bytes gzip-compressed over the {BUDGET_JS_GZIP:,} byte budget")
    elif script_elements or scripts:
        line = script_elements[0]["line"] if script_elements else 1
        fail(path, line, f"JavaScript on {name} ({len(script_elements)} script elements, {js:,} bytes gzip); only the features page may load scripts")
    summary = (
        f"page {name}: HTML, CSS and SVG {markup:,} B; fonts {fonts:,} B; "
        f"all but JavaScript {non_js:,} B; JavaScript {js:,} B gzip"
    )
    return summary, js


def check_csp(html_pages: list[Path]) -> None:
    """Rule 11: the CSP file allows only 'self', 'none' and the hashes the built pages use."""
    if not CSP_FILE.is_file():
        fail(CSP_FILE, 1, "missing")
        return
    text = CSP_FILE.read_text(encoding="utf-8").strip()
    if "\n" in text:
        fail(CSP_FILE, 1, "the policy must be one line")
    directives: dict[str, list[str]] = {}
    for part in text.split(";"):
        tokens = part.split()
        if tokens:
            directives[tokens[0]] = tokens[1:]
    for name, values in directives.items():
        for value in values:
            if value not in ("'self'", "'none'") and not re.fullmatch(r"'sha256-[A-Za-z0-9+/]{43}='", value):
                fail(CSP_FILE, 1, f"{name} allows {value} (only 'self', 'none' and sha256 hashes)")
    if directives.get("frame-ancestors") != ["'none'"]:
        fail(CSP_FILE, 1, "frame-ancestors must be 'none'")
    used = {"script": set(), "style": set()}
    for path in html_pages:
        for kind, code, line in page(path).inline:
            digest = "'sha256-" + base64.b64encode(hashlib.sha256(code.encode("utf-8")).digest()).decode() + "'"
            used[kind].add(digest)
            if digest not in directives.get(f"{kind}-src", []):
                fail(path, line, f"inline {kind} has no hash in {rel(CSP_FILE)}: add {digest} to {kind}-src")
    for kind in ("script", "style"):
        for value in directives.get(f"{kind}-src", []):
            if value.startswith("'sha256-") and value not in used[kind]:
                fail(CSP_FILE, 1, f"{kind}-src hash {value} is used by no built page")


def check_dist(site_url: str, availability: str, ground: dict) -> list[str]:
    if not (DIST / "index.html").is_file():
        fail(DIST, 1, "no built site; run make site-build")
        return []
    for path in sorted(DIST.rglob("*.map")):
        fail(path, 1, "source map in the built site")
    for path in sorted(DIST.rglob("*")):
        if path.suffix in (".css", ".svg"):
            text = path.read_text(encoding="utf-8")
            check_urls(path, text)
            check_em_dash(path, text)
            if path.suffix == ".css":
                for ref, line in css_refs(path):
                    if is_external(ref.strip()):
                        fail(path, line, f"loads {ref} from another origin (same-origin loads only)")
    html_pages = sorted(DIST.rglob("*.html"))
    summaries = []
    total_js = 0
    for path in html_pages:
        summary, js = check_page(path, site_url, availability, ground)
        summaries.append(summary)
        if path.relative_to(DIST).as_posix() == "index.html":
            total_js = js
    check_csp(html_pages)
    summaries.append(f"javascript total (features page, gzip -9): {total_js:,} B of {BUDGET_JS_GZIP:,} B")
    return summaries


def main() -> int:
    site_url = os.environ.get("SITE_URL", "")
    if not re.fullmatch(r"https?://[^/\s]+/", site_url):
        print("FAIL site-check: SITE_URL must be set to an origin with a trailing slash (run make site-check)")
        return 1
    site_ts = (SRC / "site.ts").read_text(encoding="utf-8")
    m = re.search(r"export const availability = ['\"]([^'\"]+)['\"]", site_ts)
    if not m:
        fail(SRC / "site.ts", 1, "no availability constant")
        availability = "\0"
    else:
        availability = m.group(1)
    ground = json.loads(TOKENS.read_text(encoding="utf-8"))["color"]["ground"]

    identical = check_copies()
    check_sources(identical)
    summaries = check_dist(site_url, availability, ground)

    for line in summaries:
        print(line)
    for line in failures:
        print(line)
    if failures:
        return 1
    print("ok site-check")
    return 0


if __name__ == "__main__":
    sys.exit(main())
