"""Read and validate Touchstone's contrast inputs without modifying them."""

import argparse
from dataclasses import dataclass, field
from fractions import Fraction
from itertools import product
import json
import math
from pathlib import Path
import re
import sys
from typing import NamedTuple, Optional


ROOT = Path(__file__).resolve().parents[2]
SLOTS = {"light": "", "dark": "-dark", "lightHC": "-hc", "darkHC": "-hc-dark"}
BASE_SLOTS = ("light", "dark")
HC_BASE = {"lightHC": "light", "darkHC": "dark"}
# Front-matter names compared through the D2 mappings (O2 default, design.md), not by slot name.
MAPPED_FRONT_MATTER_NAMES = {
    "strata-band-a", "strata-band-a-dark", "icon-ground-top", "icon-ground-bottom", "icon-ground-dark",
    *(f"logo-{index}" for index in range(1, 9)),
}
NAME = r"[a-zA-Z][a-zA-Z0-9_-]*"
ENTRY = re.compile(rf"( *)({NAME}):(?:[ \t]+(.*)|$)")
HEX = re.compile(r"#[0-9a-fA-F]{6}")
COLOR_REF = re.compile(rf"\{{colors\.({NAME})\}}")
# This deliberately does not implement YAML escapes or multiline scalars.
SCALAR = re.compile(r'''(?:"([^"\\]*)"|'([^']*)'|([^"'\s#][^"']*?))(?:[ \t]+#.*)?[ \t]*''')
DECIMAL = re.compile(r"[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?")
COLOR_FIELDS = {"fillTop", "fillBottom"}
BAR_GROUP = "bar_labels_4.5_device"
BAR_DESCRIPTOR = "bar-tint composited over white, black, #7d7f80 photo, video"
DIAL_STEP = "dial_hover_step_sidebar_vs_sunken"
RIBBON = "island_ghost"
ORDINARY_TEXT = {
    "text", "text_on_gold_wash", "text_on_sidebar_selection",
    "text_on_control_pressed", "text_on_strata_band_b", "text_on_graphite", "text_on_bar_tint",
    "text_on_note_fills",
}
ORDINARY_NONTEXT = {
    "nontext", "strata_nontext", "error_badge_glyph", "graphite_pressed",
    "graph_outline_nontext", "idle_glyph_nontext", "status_border_nontext", "on_graphite_glyph",
    "rehearsal_streak", "note_plus_nontext",
}
GROUP_POLICIES = {
    **{name: ("text", "ordinary") for name in ORDINARY_TEXT},
    **{name: ("nontext", "ordinary") for name in ORDINARY_NONTEXT},
    "text_on_island_hull": ("text", "fixed-dark"),
    "nontext_on_island_hull": ("nontext", "fixed-dark"),
    "dial_hover_ink_on_sidebar_selection": ("text", "fixed-dark"),
    # Notch island v2 (improve-notch-island): the condensed hallmark's cartouche, role badges and edges on black.
    "hallmark_on_sunken_dark": ("text", "fixed-dark"),
    "badge_on_island_hull": ("nontext", "fixed-dark"),
    "notch_edges_on_island_hull": ("nontext", "fixed-dark"),
}


class Diagnostic(NamedTuple):
    rule: str
    key: str
    message: str
    status: int = 2

    def __str__(self):
        return f"{self.rule}: {self.key}: {self.message}"


class InvalidInput(ValueError):
    def __init__(self, rule, key, message):
        self.diagnostic = Diagnostic(rule, key, message)
        super().__init__(str(self.diagnostic))


@dataclass
class DesignInput:
    colors: dict
    component_colors: dict
    tint_opacity: float


@dataclass(frozen=True)
class PairGroup:
    foregrounds: tuple
    backgrounds: tuple
    floor: float
    role: str
    appearance_policy: str

    def pairs(self):
        return product(self.foregrounds, self.backgrounds)


@dataclass(frozen=True)
class BarDevice:
    foregrounds: tuple
    tint: str = "bar-tint"
    static_backdrops: tuple = ("#ffffff", "#000000", "#7d7f80")
    device_backdrops: tuple = ("white", "black", "photo", "video")
    floor: float = 4.5


@dataclass
class TokenInput:
    colors: Optional[dict] = None
    groups: dict = field(default_factory=dict)
    allowed_text: dict = field(default_factory=dict)
    bar_device: Optional[BarDevice] = None
    tint_opacity: Optional[float] = None
    island_opacities: dict = field(default_factory=dict)
    mirrors: dict = field(default_factory=dict)
    declarations: dict = field(default_factory=dict)
    diagnostics: list = field(default_factory=list)
    unknown_references: set = field(default_factory=set)

    def effective_color(self, token, appearance):
        """Only an absent HC override falls back; never cross themes."""
        slots = (self.colors or {}).get(token, {})
        return slots.get(appearance, slots.get(HC_BASE.get(appearance)))


def hex_color(value, key):
    if not isinstance(value, str) or not HEX.fullmatch(value):
        raise InvalidInput("invalid-hex", key, f"expected #RRGGBB, found {value!r}")
    return value.lower()


def number(value, key, minimum, maximum=math.inf):
    if isinstance(value, float) and not math.isfinite(value):
        raise InvalidInput("invalid-number", key, "expected a finite number")
    if type(value) not in (int, float) or not minimum <= value <= maximum:
        ceiling = f", at most {maximum:g}" if math.isfinite(maximum) else ""
        raise InvalidInput("invalid-number", key,
                           f"expected a finite number at least {minimum:g}{ceiling}, found {value!r}")
    return value


def front_matter(text):
    lines = text.splitlines()
    if not lines or lines[0] != "---":
        raise InvalidInput("invalid-front-matter", "line 1", "expected opening ---")
    for index, line in enumerate(lines[1:], 2):
        if line == "---":
            return lines[1:index - 1]
    raise InvalidInput("invalid-front-matter", "line 1", "missing closing ---")


def design_sections(text):
    """Read flat colors and component scalars; ignore other sections' contents."""
    sections = {}
    top_keys = set()
    section = component = None
    for line_number, line in enumerate(front_matter(text), 2):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if line.startswith(" ") and section not in ("colors", "components"):
            continue
        entry = ENTRY.fullmatch(line.rstrip(" \t"))
        if not entry:
            raise InvalidInput("invalid-shape", f"line {line_number}", "expected a space-indented mapping entry")
        spaces, name, value = entry.groups()
        value = value or ""
        if not spaces:
            section, component = name, None
            if name in top_keys:
                raise InvalidInput("duplicate-key", name, f"repeated on line {line_number}")
            top_keys.add(name)
            if name in ("colors", "components"):
                require_block_map(value, name)
                sections[name] = {}
            continue
        if section == "colors" and len(spaces) == 2:
            target, path = sections[section], f"colors.{name}"
        elif section == "components" and len(spaces) == 2:
            component = name
            target, path = sections[section], f"components.{name}"
        elif section == "components" and len(spaces) == 4 and component is not None:
            target, path = sections[section][component], f"components.{component}.{name}"
        else:
            raise InvalidInput("invalid-shape", f"{section} line {line_number}", "unexpected indentation")
        if name in target:
            raise InvalidInput("duplicate-key", path, f"repeated on line {line_number}")
        if section == "components" and len(spaces) == 2:
            require_block_map(value, path)
            target[name] = {}
        else:
            target[name] = value
    for name in ("colors", "components"):
        if not sections.get(name):
            raise InvalidInput("invalid-shape", name, "expected a nonempty mapping")
    return sections


def require_block_map(value, path):
    if value and not value.startswith("#"):
        raise InvalidInput("invalid-shape", path, "expected an indented block mapping")


def scalar(raw, path):
    match = SCALAR.fullmatch(raw)
    if not match or raw.startswith(("[", "|", ">", "&", "*", "!")):
        raise InvalidInput("invalid-shape", path, "expected a supported scalar")
    double, single, plain = match.groups()
    if plain is not None:
        return plain, False
    return double if double is not None else single, True


def parse_design(text):
    sections = design_sections(text)
    colors = {}
    for name, raw in sections["colors"].items():
        path = f"colors.{name}"
        value, quoted = scalar(raw, path)
        if not quoted:
            raise InvalidInput("invalid-hex", path, "expected quoted #RRGGBB")
        colors[name] = hex_color(value, path)

    component_colors = {}
    tint_opacity = None
    for component, fields in sections["components"].items():
        if not fields:
            raise InvalidInput("invalid-shape", f"components.{component}", "expected scalar fields")
        for name, raw in fields.items():
            path = f"components.{component}.{name}"
            value, quoted = scalar(raw, path)
            if path == "components.floating-bar.tintOpacity":
                opacity = float(value) if not quoted and DECIMAL.fullmatch(value) else value
                tint_opacity = number(opacity, path, 0, 1)
            # Discover by scalar value before any inventory can filter by field name.
            if quoted and value.startswith("#"):
                component_colors[path] = hex_color(value, path)
            elif quoted and (reference := COLOR_REF.fullmatch(value)):
                if reference[1] not in colors:
                    raise InvalidInput("invalid-reference", path, f"unknown front-matter color {reference[1]!r}")
                component_colors[path] = value
            elif (name.lower().endswith("color") or name in COLOR_FIELDS
                  or "{colors." in value or HEX.search(value)):
                raise InvalidInput("invalid-color-syntax", path, "expected quoted hex or {colors.token}")
    if tint_opacity is None:
        raise InvalidInput("invalid-shape", "components.floating-bar.tintOpacity", "missing opacity")
    return DesignInput(colors, component_colors, tint_opacity)


class ObjectPairs(list):
    """Distinguish decoded JSON objects from arrays until their paths are known."""


def json_objects(value, diagnostics, path=""):
    if isinstance(value, ObjectPairs):
        result = {}
        for key, item in value:
            child = f"{path}.{key}" if path else key
            if key in result:
                raise InvalidInput("duplicate-key", child, "repeated JSON key")
            result[key] = json_objects(item, diagnostics, child)
        return result
    if isinstance(value, list):
        return [json_objects(item, diagnostics, f"{path}[{index}]") for index, item in enumerate(value)]
    if isinstance(value, float) and not math.isfinite(value):
        diagnostics.append(Diagnostic("invalid-number", path or "root", "expected a finite number"))
    return value


def mapping(value, path, *, keys=None):
    if not isinstance(value, dict) or not value:
        raise InvalidInput("invalid-shape", path, "expected a nonempty object")
    if keys is not None:
        for key in sorted(value.keys() - keys):
            raise InvalidInput("invalid-shape", f"{path}.{key}", "unsupported field")
    return value


def strings(value, path, *, count=None):
    if (not isinstance(value, list) or not value or (count is not None and len(value) != count)
            or any(not isinstance(item, str) or not item.strip() for item in value)):
        size = "one or more" if count is None else str(count)
        raise InvalidInput("invalid-shape", path, f"expected an array of {size} nonempty strings")
    if len(set(value)) != len(value):
        raise InvalidInput("invalid-shape", path, "duplicate array entry")
    return tuple(value)


def validate_text(value, path):
    if not isinstance(value, str):
        raise InvalidInput("invalid-shape", path, "expected a string")


def read_palette(document, result):
    palette = mapping(document.get("color"), "color")
    colors = {}
    mapped_names = {}
    for token, raw in palette.items():
        path = f"color.{token}"
        if not re.fullmatch(NAME, token):
            raise InvalidInput("invalid-shape", path, "invalid token name")
        if not isinstance(raw, dict):
            raise InvalidInput("invalid-shape", path, "expected an object of color slots")
        slots = {}
        for slot, value in raw.items():
            key = f"{path}.{slot}"
            if slot in SLOTS:
                slots[slot] = hex_color(value, key)
            elif slot == "allowedText":
                result.allowed_text[token] = references(value, key, palette, result)
            elif slot == "role":
                validate_text(value, key)
            else:
                raise InvalidInput("invalid-slot", key, "unknown color slot")
        for slot, suffix in SLOTS.items():
            name = token + suffix
            if name in mapped_names:
                raise InvalidInput("invalid-slot", f"colors.{name}",
                                   f"ambiguous mapping from {mapped_names[name]} and {path}.{slot}")
            mapped_names[name] = f"{path}.{slot}"
        colors[token] = slots
        for slot in BASE_SLOTS:
            if slot not in slots:
                result.diagnostics.append(Diagnostic("missing-base-slot", f"{path}.{slot}",
                                                     "required base slot absent", 1))
    return colors


def references(value, path, palette, result, *, count=None):
    names = strings(value, path, count=count)
    for index, token in enumerate(names):
        if token not in palette:
            result.unknown_references.add(token)
            result.diagnostics.append(Diagnostic("invalid-reference", f"{path}[{index}]",
                                                 f"unknown JSON token {token!r}"))
    return names


def decode_bar_device(value, palette, result):
    path = f"contrastTests.{BAR_GROUP}"
    group = mapping(value, path, keys={"fg", "bg", "note"})
    if group.get("bg") != [BAR_DESCRIPTOR]:
        raise InvalidInput("invalid-bar-descriptor", f"{path}.bg", f"expected [{BAR_DESCRIPTOR!r}]")
    foregrounds = references(group.get("fg"), f"{path}.fg", palette, result)
    bar = BarDevice(foregrounds)
    if bar.tint not in palette:
        result.unknown_references.add(bar.tint)
        result.diagnostics.append(Diagnostic("invalid-reference", f"{path}.bg",
                                             f"unknown JSON tint token {bar.tint!r}"))
    validate_text(group.get("note", ""), f"{path}.note")
    return bar


def read_group(name, value, palette, result):
    path = f"contrastTests.{name}"
    if name == BAR_GROUP:
        result.bar_device = decode_bar_device(value, palette, result)
    elif name == DIAL_STEP:
        group = mapping(value, path, keys={"pair", "minStep", "note"})
        pair = references(group.get("pair"), f"{path}.pair", palette, result, count=2)
        floor = number(group.get("minStep"), f"{path}.minStep", 1, 21)
        validate_text(group.get("note", ""), f"{path}.note")
        result.declarations[name] = (pair, floor)
    elif name == RIBBON:
        group = mapping(value, path, keys={"bg", "renditions", "note"})
        backgrounds = references(group.get("bg"), f"{path}.bg", palette, result)
        renditions = mapping(group.get("renditions"), f"{path}.renditions")
        for label, raw in renditions.items():
            key = f"{path}.renditions.{label}"
            rendition = mapping(raw, key, keys={"opacity", "stops"})
            number(rendition.get("opacity"), f"{key}.opacity", 0, 1)
            stops = mapping(rendition.get("stops"), f"{key}.stops")
            references(list(stops), f"{key}.stops", palette, result)
            for stop, ratio in stops.items():
                number(ratio, f"{key}.stops.{stop}", 1, 21)
        validate_text(group.get("note", ""), f"{path}.note")
        # Historical ratios are validated but are not measurement floors.
        result.declarations[name] = backgrounds
    else:
        suffix = re.fullmatch(r"(.+)_([0-9]+(?:\.[0-9]+)?)", name)
        if not suffix or suffix[1] not in GROUP_POLICIES:
            raise InvalidInput("invalid-shape", path, "unknown contrast group")
        role, policy = GROUP_POLICIES[suffix[1]]
        floor = number(float(suffix[2]), path, 1, 21)
        group = mapping(value, path, keys={"fg", "bg", "note"})
        foregrounds = references(group.get("fg"), f"{path}.fg", palette, result)
        backgrounds = references(group.get("bg"), f"{path}.bg", palette, result)
        validate_text(group.get("note", ""), f"{path}.note")
        result.groups[name] = PairGroup(foregrounds, backgrounds, floor, role, policy)


def gold_bounds(value, path):
    bounds = mapping(value, path, keys=set(BASE_SLOTS))
    decoded = {}
    for slot, direction in (("light", "darker"), ("dark", "lighter")):
        key = f"{path}.{slot}"
        ending = f" or {direction}"
        bound = bounds.get(slot)
        if not isinstance(bound, str) or not bound.endswith(ending):
            raise InvalidInput("invalid-shape", key, f"expected '#RRGGBB{ending}'")
        decoded[slot] = hex_color(bound[:-len(ending)], key)
    return decoded


def appearances(value, path):
    slots = strings(value, path)
    for index, slot in enumerate(slots):
        if slot not in SLOTS:
            raise InvalidInput("invalid-slot", f"{path}[{index}]", f"unknown appearance {slot!r}")
    return slots


LOGO_STOPS = 8
ICON_FIELDS = {"groundTop": "icon-ground-top", "groundBottom": "icon-ground-bottom",
               "darkVariantGround": "icon-ground-dark"}
BUTTON_STATES = (*((kind, state) for kind in ("primary", "secondary", "destructive")
                   for state in ("rest", "hover", "pressed")), ("primary", "disabled"))
# JSON button entries with no named front-matter component (D2, O2 default).
UNMAPPED_BUTTONS = ("button.secondary.disabled", "button.destructive.disabled", "button.plain")


def read_logo_ramp(value, palette):
    stops = mapping(value, "logoRamp").get("stops")
    if not isinstance(stops, list) or len(stops) != LOGO_STOPS:
        raise InvalidInput("invalid-shape", "logoRamp.stops", f"expected {LOGO_STOPS} colors")
    return {f"logoRamp.stops[{index}]": hex_color(stop, f"logoRamp.stops[{index}]")
            for index, stop in enumerate(stops)}


def read_app_icon(value, palette):
    icon = mapping(value, "appIcon")
    return {f"appIcon.{key}": hex_color(icon.get(key), f"appIcon.{key}") for key in ICON_FIELDS}


def read_graph_bands(value, palette):
    graph = mapping(value, "graph")
    if "bands" not in graph:
        return {}
    bands = mapping(graph["bands"], "graph.bands")
    return {f"graph.bands.{band}.{slot}": hex_color(
                mapping(bands.get(band), f"graph.bands.{band}").get(slot), f"graph.bands.{band}.{slot}")
            for band in ("a", "b") for slot in BASE_SLOTS}


def read_gold_matte(value, palette):
    gold = mapping(value, "gold")
    if "matte" not in gold:
        return {}
    matte = mapping(gold["matte"], "gold.matte")
    mirrors = {}
    for slot in SLOTS:
        key = f"gold.matte.{slot}"
        stops = matte.get(slot)
        if not isinstance(stops, list) or len(stops) != 2:
            raise InvalidInput("invalid-shape", key, "expected [top, bottom] colors")
        mirrors.update({f"{key}[{index}]": hex_color(stop, f"{key}[{index}]") for index, stop in enumerate(stops)})
    return mirrors


def read_buttons(value, palette):
    button = mapping(value, "button")
    mirrors = {}
    for kind, state in BUTTON_STATES:
        entry = mapping(mapping(button.get(kind), f"button.{kind}").get(state), f"button.{kind}.{state}")
        for part in ("fill", "text"):
            key = f"button.{kind}.{state}.{part}"
            name = entry.get(part)
            if not isinstance(name, str) or name not in palette:
                raise InvalidInput("invalid-reference", key, f"unknown JSON token {name!r}")
            mirrors[key] = name
    return mirrors


MIRROR_READERS = {
    "logoRamp": read_logo_ramp,
    "appIcon": read_app_icon,
    "graph": read_graph_bands,
    "gold": read_gold_matte,
    "button": read_buttons,
}


DECLARATIONS = {
    "goldTextBounds": gold_bounds,
    "neutralChromaMax": lambda value, path: number(value, path, 0, 1),
    "warningVsGoldInkMinDE76": lambda value, path: number(value, path, 0),
    "appearances": appearances,
}


def parse_tokens(text):
    result = TokenInput()
    try:
        raw = json.loads(text, object_pairs_hook=ObjectPairs)
        document = mapping(json_objects(raw, result.diagnostics), "root")
    except json.JSONDecodeError as error:
        raise InvalidInput("invalid-json", f"line {error.lineno}:{error.colno}", error.msg) from error
    except (ValueError, RecursionError) as error:
        if isinstance(error, InvalidInput):
            raise
        raise InvalidInput("invalid-json", "root", str(error)) from error

    try:
        result.colors = read_palette(document, result)
    except InvalidInput as error:
        result.diagnostics.append(error.diagnostic)
    try:
        bar = mapping(document.get("floatingBar"), "floatingBar")
        result.tint_opacity = number(bar.get("tintOpacity"), "floatingBar.tintOpacity", 0, 1)
    except InvalidInput as error:
        result.diagnostics.append(error.diagnostic)
    try:
        island = mapping(document.get("island"), "island")
        for key in ("ghostOpacity",):
            result.island_opacities[key] = number(island.get(key), f"island.{key}", 0, 1)
        if "membrane" in island:
            # The notch membrane's Increase Contrast edge fades in with the drawn bulge and is fully opaque from
            # edgeFull on, so edgeFull is at most 1 pt (add-notch-membrane M11).
            membrane = mapping(island.get("membrane"), "island.membrane")
            number(membrane.get("edgeFull"), "island.membrane.edgeFull", 0, 1)
    except InvalidInput as error:
        result.diagnostics.append(error.diagnostic)
    for section, reader in MIRROR_READERS.items():
        if section in document:
            try:
                result.mirrors.update(reader(document[section], document.get("color") or {}))
            except InvalidInput as error:
                result.diagnostics.append(error.diagnostic)
    try:
        suite = mapping(document.get("contrastTests"), "contrastTests")
    except InvalidInput as error:
        result.diagnostics.append(error.diagnostic)
        return result

    for name, reader in DECLARATIONS.items():
        try:
            result.declarations[name] = reader(suite.get(name), f"contrastTests.{name}")
        except InvalidInput as error:
            result.diagnostics.append(error.diagnostic)
    palette = document.get("color")
    for name, value in suite.items():
        if name in DECLARATIONS:
            continue
        try:
            if name == "everyTextFillCovered":
                validate_text(value, "contrastTests.everyTextFillCovered")
            elif isinstance(palette, dict):
                read_group(name, value, palette, result)
        except InvalidInput as error:
            result.diagnostics.append(error.diagnostic)
    return result


def read_input(path, parser, diagnostics):
    try:
        return parser(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError) as error:
        diagnostics.append(Diagnostic("invalid-file", str(path), str(error)))
    except InvalidInput as error:
        issue = error.diagnostic
        diagnostics.append(issue._replace(key=f"{path}:{issue.key}"))
    return None


def compare_slots(design, tokens, design_path, tokens_path):
    """Compare same-named palette slots; compare_mapped handles the D2 mappings."""
    palette = tokens.colors
    known_names = {token + suffix for token in palette for suffix in SLOTS.values()}
    unmatched = design.colors.keys() - known_names - MAPPED_FRONT_MATTER_NAMES
    findings = []
    for name in sorted(unmatched):
        token, slot = next(((name[:-len(SLOTS[slot])], slot)
                            for slot in ("darkHC", "lightHC", "dark") if name.endswith(SLOTS[slot])),
                           (name, "light"))
        findings.append(Diagnostic("missing-counterpart", f"{tokens_path}:color.{token}.{slot}",
                                   f"absent; {design_path}:colors.{name}={design.colors[name]}", 1))

    matched = incomplete = 0
    for token, slots in palette.items():
        for slot, suffix in SLOTS.items():
            name = token + suffix
            design_key = f"{design_path}:colors.{name}"
            tokens_key = f"{tokens_path}:color.{token}.{slot}"
            expected = design.colors.get(name)
            observed = slots.get(slot)
            if slot in HC_BASE:
                base = HC_BASE[slot]
                base_name = token + SLOTS[base]
                if expected is None:
                    expected = design.colors.get(base_name)
                    if expected is not None:
                        design_key += f" (fallback: colors.{base_name})"
                if observed is None:
                    observed = slots.get(base)
                    if observed is not None:
                        tokens_key += f" (fallback: color.{token}.{base})"
                if expected is None or observed is None:
                    # Missing bases have their own findings; do not count this fallback as a match.
                    incomplete += 1
                    continue
            if observed is None:
                findings.append(Diagnostic("missing-base-slot", tokens_key,
                                           f"absent; {design_key}={expected or 'absent'}", 1))
            elif expected is None:
                findings.append(Diagnostic("missing-counterpart", design_key,
                                           f"absent; {tokens_key}={observed}", 1))
            elif expected != observed:
                findings.append(Diagnostic("slot-mismatch", tokens_key,
                                           f"expected {design_key}={expected}; observed {observed}", 1))
            else:
                matched += 1
    return findings, matched, incomplete


def design_reference(design, component, field_name):
    value = design.component_colors.get(f"components.{component}.{field_name}")
    reference = COLOR_REF.fullmatch(value) if value else None
    return reference[1] if reference else value


def mapped_pairs(design, tokens):
    """Yield (front-matter key, value, JSON key, value) for the approved D2 mappings."""
    mirrors, colors = tokens.mirrors, design.colors

    def effective(name, slot):
        value = colors.get(name + SLOTS[slot])
        return value if value is not None or slot not in HC_BASE else colors.get(name + SLOTS[HC_BASE[slot]])

    for index in range(LOGO_STOPS):
        key = f"logoRamp.stops[{index}]"
        yield f"colors.logo-{index + 1}", colors.get(f"logo-{index + 1}"), key, mirrors.get(key)
    for key, name in ICON_FIELDS.items():
        yield f"colors.{name}", colors.get(name), f"appIcon.{key}", mirrors.get(f"appIcon.{key}")
    if any(name.startswith("strata-band-a") for name in colors):
        for slot in BASE_SLOTS:
            name = "strata-band-a" + SLOTS[slot]
            yield f"colors.{name}", colors.get(name), f"color.ground.{slot}", tokens.colors.get("ground", {}).get(slot)
    if any(key.startswith("graph.bands.") for key in mirrors):
        for band in ("a", "b"):
            for slot in BASE_SLOTS:
                name = f"strata-band-{band}" + SLOTS[slot]
                key = f"graph.bands.{band}.{slot}"
                yield f"colors.{name}", colors.get(name), key, mirrors.get(key)
    if any(key.startswith("gold.matte.") for key in mirrors):
        for slot in SLOTS:
            for index, name in enumerate(("mark-light", "mark-shadow")):
                key = f"gold.matte.{slot}[{index}]"
                yield f"colors.{name}{SLOTS[slot]} (effective)", effective(name, slot), key, mirrors.get(key)
    components = {path.split(".")[1] for path in design.component_colors}
    if any(key.startswith("button.") for key in mirrors) or any(name.startswith("button-") for name in components):
        for kind, state in BUTTON_STATES:
            component = f"button-{kind}" if state == "rest" else f"button-{kind}-{state}"
            for part, field_name in (("fill", "backgroundColor"), ("text", "textColor")):
                observed = design_reference(design, component, field_name)
                path = f"components.{component}.{field_name}"
                if observed is None and part == "text" and state in ("hover", "pressed"):
                    observed = design_reference(design, f"button-{kind}", field_name)
                    path += f" (inherited: components.button-{kind}.{field_name})"
                key = f"button.{kind}.{state}.{part}"
                yield path, observed, key, mirrors.get(key)


def compare_mapped(design, tokens, design_path, tokens_path):
    findings, matched = [], 0
    pairs = list(mapped_pairs(design, tokens))
    pairs.append(("components.floating-bar.tintOpacity", design.tint_opacity,
                  "floatingBar.tintOpacity", tokens.tint_opacity))
    for design_key, expected, tokens_key, observed in pairs:
        design_key, tokens_key = f"{design_path}:{design_key}", f"{tokens_path}:{tokens_key}"
        if expected is None and observed is None:
            continue
        if observed is None:
            findings.append(Diagnostic("missing-counterpart", tokens_key, f"absent; {design_key}={expected}", 1))
        elif expected is None:
            findings.append(Diagnostic("missing-counterpart", design_key, f"absent; {tokens_key}={observed}", 1))
        elif expected != observed:
            findings.append(Diagnostic("mirror-mismatch", tokens_key,
                                       f"expected {design_key}={expected}; observed {observed}", 1))
        else:
            matched += 1
    return findings, matched


# D3: independent of the editable contrast groups and allowedText arrays.
GENERAL_TEXT = tuple("ink ink-2 ink-3 gold-ink success warning error info".split())
GENERAL_FILLS = ("ground", "surface", "sunken", "selection")
GRAPHITE_FILLS = ("graphite", "graphite-hover", "graphite-pressed")
RESTRICTED_TEXT = {
    "gold-wash": ("ink", "ink-2"),
    "sidebar-selection": ("ink", "ink-2"),
    "control-pressed": ("ink", "ink-2", "error"),
    "strata-band-b": ("ink", "ink-2", "ink-3"),
    # O3 default: bar labels are ink and ink-2 on opaque bar-tint; glass stays device-only.
    "bar-tint": ("ink", "ink-2"),
    "bar-tint-hover": ("ink", "ink-2"),
}
TEXT_POLICY = {**RESTRICTED_TEXT, **dict.fromkeys(GRAPHITE_FILLS, ("on-graphite",)), "rule": ()}


class CoverageKey(NamedTuple):
    role: str
    foreground: str
    background: str
    appearance_policy: str
    floor: float

    def describe(self):
        effective = "; effective dark / darkHC" if self.appearance_policy == "fixed-dark" else ""
        return (f"{self.foreground} on {self.background}, {self.role}, {self.appearance_policy}, "
                f"{', '.join(SLOTS)}{effective}, {self.floor:g}:1")


def required_coverage():
    matrices = (
        ("text", GENERAL_TEXT, GENERAL_FILLS, "ordinary", 4.5),
        ("text", ("on-graphite",), GRAPHITE_FILLS, "ordinary", 4.5),
        ("nontext", ("border", "mark-light", "mark-shadow", "graphite"), GENERAL_FILLS[:3], "ordinary", 3),
        ("nontext", ("border", "ink-3"), ("strata-band-b",), "ordinary", 3),
        ("nontext", ("on-error",), ("error",), "ordinary", 3),
        ("nontext", ("graphite-pressed",), ("ground", "surface"), "ordinary", 3),
        ("text", tuple(name for name in GENERAL_TEXT if name != "success"), ("island-hull",), "fixed-dark", 4.5),
        ("nontext", ("mark-light", "mark-shadow", "border", "graphite"), ("island-hull",), "fixed-dark", 3),
        ("text", ("ink",), ("sidebar-selection", "dial-hover"), "fixed-dark", 4.5),
        *(("text", names, (fill,), "ordinary", 4.5) for fill, names in RESTRICTED_TEXT.items()),
    )
    return (CoverageKey(role, fg, bg, policy, floor)
            for role, foregrounds, backgrounds, policy, floor in matrices
            for fg, bg in product(foregrounds, backgrounds))


# Palette roles are independent of JSON's descriptive role strings. A swatch can
# have other classified uses (for example, graphite is both an outline and a fill).
COLOR_CLASSIFICATIONS = {
    **dict.fromkeys((*GENERAL_TEXT, "on-graphite"), "text"),
    **dict.fromkeys(
        (*GENERAL_FILLS, *RESTRICTED_TEXT, *GRAPHITE_FILLS, "strata-band-a", "highlight", "diffAdded", "diffRemoved",
         "dial-hover"),
        "text-fill",
    ),
    **dict.fromkeys(("border", "mark-light", "mark-shadow", "on-error", "island-hull"), "nontext"),
    "rule": "decorative",
    **dict.fromkeys(MAPPED_FRONT_MATTER_NAMES - {"strata-band-a", "strata-band-a-dark"}, "illustration"),
}

# Front-matter color uses by exact component, field and reference. This is not
# D2 button/mirror parity and does not infer uses in Swift or CSS.
# Each entry is (classification, token, optional counterpart fills).
COMPONENT_USES = {
    "button-primary": {"backgroundColor": ("text-fill", "graphite"), "textColor": ("text", "on-graphite")},
    "button-primary-hover": {"backgroundColor": ("text-fill", "graphite-hover")},
    "button-primary-pressed": {"backgroundColor": ("text-fill", "graphite-pressed")},
    "button-primary-disabled": {"backgroundColor": ("text-fill", "sunken"), "textColor": ("text", "ink-3")},
    "button-secondary": {
        "backgroundColor": ("text-fill", "surface"), "textColor": ("text", "ink"),
        "borderColor": ("nontext", "border", "surface"),
    },
    "button-secondary-hover": {"backgroundColor": ("text-fill", "sunken")},
    "button-secondary-pressed": {"backgroundColor": ("text-fill", "control-pressed"), "textColor": ("text", "ink")},
    "button-destructive": {
        "backgroundColor": ("text-fill", "surface"), "textColor": ("text", "error"),
        "borderColor": ("nontext", "border", "surface"),
    },
    "button-destructive-hover": {"backgroundColor": ("text-fill", "sunken"), "textColor": ("text", "error")},
    "button-destructive-pressed": {"backgroundColor": ("text-fill", "control-pressed"), "textColor": ("text", "error")},
    "focus-ring": {"borderColor": ("nontext", "graphite", *GENERAL_FILLS[:3])},
    "input": {
        "backgroundColor": ("text-fill", "surface"), "textColor": ("text", "ink"),
        "placeholderColor": ("text", "ink-3"), "borderColor": ("nontext", "border", "surface"),
    },
    "input-focus": {"borderColor": ("nontext", "graphite", "surface")},
    "input-error": {"borderColor": ("nontext", "error", "surface"), "messageColor": ("text", "error", "surface")},
    "toggle-on": {"backgroundColor": ("nontext", "graphite", *GENERAL_FILLS[:3])},
    "toggle-off": {"backgroundColor": ("nontext", "sunken"), "borderColor": ("nontext", "border", "sunken")},
    "sidebar": {
        "backgroundColor": ("text-fill", "sunken"), "textColor": ("text", "ink"),
        "secondaryTextColor": ("text", "ink-2"),
    },
    "sidebar-row-selected": {
        "backgroundColor": ("text-fill", "sidebar-selection"), "textColor": ("text", "ink"),
        "secondaryTextColor": ("text", "ink-2"),
    },
    "list-row": {"dividerColor": ("decorative", "rule")},
    "list-row-selected": {
        "backgroundColor": ("text-fill", "selection"), "textColor": ("text", "ink"),
        "secondaryTextColor": ("text", "ink-2"), "tertiaryTextColor": ("text", "ink-3"),
    },
    "list-row-selected-focused": {
        "backgroundColor": ("text-fill", "graphite"), "textColor": ("text", "on-graphite"),
        "secondaryTextColor": ("text", "on-graphite"), "tertiaryTextColor": ("text", "on-graphite"),
        "glyphColor": ("nontext", "on-graphite", "graphite"),
    },
    "floating-bar": {"backgroundColor": ("text-fill", "bar-tint")},
    "floating-bar-hover": {"backgroundColor": ("text-fill", "bar-tint-hover")},
    "floating-bar-label": {"textColor": ("text", "ink", "bar-tint")},
    "floating-bar-notice": {"backgroundColor": ("text-fill", "bar-tint")},
    "floating-bar-well": {"backgroundColor": ("nontext", "surface")},
    "floating-bar-well-badge-error": {
        "backgroundColor": ("nontext", "error"), "glyphColor": ("nontext", "on-error", "error"),
    },
    "floating-bar-mark-live": {
        "fillTop": ("nontext", "mark-light", "surface"), "fillBottom": ("nontext", "mark-shadow", "surface"),
    },
    "floating-bar-mark-idle": {"textColor": ("nontext", "ink-3", "surface")},
    "recording-dot": {"backgroundColor": ("nontext", "gold-ink")},
    "hallmark": {"textColor": ("text", "gold-ink"), "backgroundColor": ("text-fill", "sunken")},
    "hallmark-leaves-mac": {
        "textColor": ("text", "warning"), "borderColor": ("nontext", "warning", "surface"),
        "backgroundColor": ("text-fill", "surface"),
    },
    "citation-anchor": {"textColor": ("text", "gold-ink", "ground", "surface")},
    "cited-span": {
        "backgroundColor": ("text-fill", "gold-wash"), "textColor": ("text", "ink"),
        "secondaryTextColor": ("text", "ink-2"),
    },
    "transcript-timestamp": {"textColor": ("text", "ink-3", "surface")},
    "transcript-speaker": {"textColor": ("text", "ink-2", "surface")},
    # Ask (add-ask D41): fills carry every shape, with no edge at rest. Ask's Increase Contrast edges read `border`,
    # drawn at its HC value. The hover fill is `sidebar-selection` at 60 percent, checked at full strength.
    "chat-composer": {
        "backgroundColor": ("text-fill", "selection"), "placeholderColor": ("text", "ink-2"),
        "increaseContrastBorderColor": ("nontext", "border", "ground", "surface"),
    },
    "composer-control": {"textColor": ("text", "ink-2", "selection")},
    "composer-control-hover": {
        "backgroundColor": ("text-fill", "sidebar-selection"), "textColor": ("text", "ink"),
    },
    "composer-control-pressed": {
        "backgroundColor": ("text-fill", "sidebar-selection"), "textColor": ("text", "ink"),
    },
    "composer-control-disabled": {"textColor": ("text", "ink-3", "selection")},
    "composer-send": {"backgroundColor": ("text-fill", "graphite"), "textColor": ("text", "on-graphite")},
    "composer-send-hover": {"backgroundColor": ("text-fill", "graphite-hover")},
    "composer-send-pressed": {"backgroundColor": ("text-fill", "graphite-pressed")},
    "composer-send-disabled": {"backgroundColor": ("text-fill", "sunken"), "textColor": ("text", "ink-3")},
    "composer-mic-live": {
        "backgroundColor": ("nontext", "sunken"),
        "fillTop": ("nontext", "mark-light", "sunken"), "fillBottom": ("nontext", "mark-shadow", "sunken"),
    },
    "composer-notice": {"textColor": ("text", "ink", "selection")},
    "quick-ask-panel": {"backgroundColor": ("text-fill", "surface")},
    "chat-bubble": {
        "backgroundColor": ("text-fill", "sunken"), "textColor": ("text", "ink"),
        "increaseContrastBorderColor": ("nontext", "border", "sunken"),
    },
    "chat-bubble-focused": {
        "backgroundColor": ("text-fill", "sidebar-selection"), "textColor": ("text", "ink"),
    },
    "message-meta": {
        "textColor": ("text", "ink-3", "ground", "surface"), "hallmarkColor": ("text", "gold-ink", "ground", "surface"),
    },
    "preview-card": {
        "backgroundColor": ("text-fill", "surface"), "panelBackgroundColor": ("text-fill", "sunken"),
        "increaseContrastBorderColor": ("nontext", "border", "surface", "sunken"),
    },
    "preview-card-hover": {
        "backgroundColor": ("text-fill", "sunken"), "panelBackgroundColor": ("text-fill", "surface"),
    },
    # Ask's cards (add-agent-tools D14; preview and cite cards take the same): `surface` on ground; on the Quick Ask
    # panel, `sunken` with no edge at rest (the fill step carries the shape; Increase Contrast's `border` edge is the
    # only edge, 2 pt with keyboard focus), stepping back to `surface` on hover.
    "ask-card": {
        "backgroundColor": ("text-fill", "surface"), "panelBackgroundColor": ("text-fill", "sunken"),
        "increaseContrastBorderColor": ("nontext", "border", "surface", "sunken"),
    },
    "cite-card": {
        "backgroundColor": ("text-fill", "surface"), "panelBackgroundColor": ("text-fill", "sunken"),
        "panelHoverBackgroundColor": ("text-fill", "surface"),
        "increaseContrastBorderColor": ("nontext", "border", "surface", "sunken"),
        "numberColor": ("text", "gold-ink", "surface", "sunken"), "timeColor": ("text", "ink-3", "surface", "sunken"),
    },
    # A sheet over a page (the Speakers sheet): raised fill, a decorative hairline, and the Increase Contrast edge
    # measured against the sheet and the page around it.
    "sheet": {
        "backgroundColor": ("text-fill", "surface"), "borderColor": ("decorative", "rule"),
        "increaseContrastBorderColor": ("nontext", "border", "surface", "ground"),
    },
    "island-ask-ring": {"color": ("nontext", "ink-2", "island-hull"), "countColor": ("text", "ink-2", "island-hull")},
    # The notch membrane's Increase Contrast lower edge (add-notch-membrane M11), measured in the darkHC slot.
    "island-membrane-edge": {"color": ("nontext", "border", "island-hull")},
    "graph-node": {"backgroundColor": ("nontext", "surface"), "borderColor": ("nontext", "ink-3", "ground", "strata-band-b")},
    "graph-node-selected": {
        "backgroundColor": ("nontext", "surface"), "borderColor": ("nontext", "ink", "ground", "strata-band-b"),
    },
    "graph-edge": {"color": ("decorative", "rule")},
    "graph-edge-hover": {"color": ("nontext", "border", "ground", "strata-band-b")},
    "graph-edge-selected": {"color": ("nontext", "ink", "ground", "strata-band-b")},
    "graph-time-strip": {"backgroundColor": ("text-fill", "sunken")},
    "graph-time-strip-brush": {"backgroundColor": ("nontext", "graphite", "sunken")},
    "strata-band-a": {"backgroundColor": ("text-fill", "strata-band-a")},
    "strata-band-b": {"backgroundColor": ("text-fill", "strata-band-b")},
    # The note's block + (add-notes-live-editing D16): ink-3 at rest on ground, ink-2 on its sunken hover fill.
    "note-block-plus": {"color": ("nontext", "ink-3", "ground")},
    "note-block-plus-hover": {"backgroundColor": ("nontext", "sunken"), "color": ("nontext", "ink-2", "sunken")},
    "progress-track": {"backgroundColor": ("nontext", "sunken")},
    "progress-fill": {"backgroundColor": ("nontext", "graphite", "sunken")},
}
TEXT_FIELDS = {"textColor", "secondaryTextColor", "tertiaryTextColor", "placeholderColor", "messageColor"}
IDLE_GLYPH = ("floating-bar-mark-idle", "textColor")
INHERITED_TEXT = {
    "button-primary-hover": "button-primary",
    "button-primary-pressed": "button-primary",
    "button-secondary-hover": "button-secondary",
    "composer-send-hover": "composer-send",
    "composer-send-pressed": "composer-send",
}
STRATA_TEXT = ("ink", "ink-2", "ink-3")
# Fills whose foregrounds are not in the component itself (D3; O3 and composer defaults in design.md).
FILL_TEXT = {
    "strata-band-a": STRATA_TEXT,
    "strata-band-b": STRATA_TEXT,
    "floating-bar": RESTRICTED_TEXT["bar-tint"],
    "floating-bar-hover": RESTRICTED_TEXT["bar-tint-hover"],
    "floating-bar-notice": RESTRICTED_TEXT["bar-tint"],
    "chat-composer": ("ink", "ink-2", "ink-3"),
    "quick-ask-panel": ("ink", "ink-2", "ink-3"),
    "preview-card": ("ink", "ink-2", "ink-3"),
    "preview-card-hover": ("ink", "ink-2", "ink-3"),
    "ask-card": ("ink", "ink-2", "ink-3"),
    "cite-card": ("ink", "ink-3", "gold-ink"),
    "sheet": ("ink", "ink-2", "ink-3", "warning"),
    "graph-time-strip": ("ink", "ink-2", "ink-3"),
}
COVERAGE_ALIASES = {"strata-band-a": "ground"}


def text_policy_issue(key, path):
    fg, bg = key.foreground, key.background
    if key.role != "text":
        return None
    allowed = TEXT_POLICY.get(bg)
    if (allowed is not None and fg not in allowed) or (fg == "on-graphite" and bg not in GRAPHITE_FILLS):
        return Diagnostic("restricted-fill", path, f"{key.describe()}: forbidden text pairing", 1)
    return None


class CoverageAudit:
    def __init__(self, tokens):
        self.declared = {}
        self.required = set()
        self.findings = []
        for name, group in tokens.groups.items():
            for fg, bg in group.pairs():
                key = CoverageKey(group.role, fg, bg, group.appearance_policy, group.floor)
                identity = key[:-1]
                self.declared[identity] = max(key.floor, self.declared.get(identity, 0))
                self.policy(key, f"contrastTests.{name}")
        for bg, allowed in RESTRICTED_TEXT.items():
            declared = set(tokens.allowed_text.get(bg, ()))
            missing, extra = set(allowed) - declared, declared - set(allowed)
            if missing or extra:
                self.findings.append(Diagnostic(
                    "restricted-fill", f"color.{bg}.allowedText",
                    f"expected {', '.join(allowed)}; missing {', '.join(sorted(missing)) or 'none'}; "
                    f"forbidden {', '.join(sorted(extra)) or 'none'}", 1,
                ))
        for bg, foregrounds in tokens.allowed_text.items():
            if bg not in RESTRICTED_TEXT:
                for fg in foregrounds:
                    self.policy(CoverageKey("text", fg, bg, "ordinary", 4.5), f"color.{bg}.allowedText")
        for key in required_coverage():
            self.require(key, "declared pairs")

    def policy(self, key, path):
        issue = text_policy_issue(key, path)
        if issue:
            self.findings.append(issue)

    def require(self, key, path):
        self.required.add(key)
        observed = self.declared.get(key[:-1])
        if observed is None or observed < key.floor:
            weaker = f"; highest declared floor {observed:g}:1" if observed is not None else ""
            self.findings.append(Diagnostic("missing-coverage", path, f"{key.describe()}{weaker}", 1))

    def component_pair(self, role, fg, bg, path):
        bg = COVERAGE_ALIASES.get(bg, bg)
        floor = 4.5 if role == "text" else 3
        # The island hull is dark in both appearances, so its pairs are measured fixed-dark.
        policy = "fixed-dark" if bg == "island-hull" else "ordinary"
        key = CoverageKey(role, fg, bg, policy, floor)
        self.policy(key, path)
        self.require(key, path)

    def classify_components(self, design):
        components = {}
        for path, scalar_value in design.component_colors.items():
            _, component, field_name = path.split(".")
            ref = COLOR_REF.fullmatch(scalar_value)
            components.setdefault(component, {})[field_name] = ref[1] if ref else scalar_value

        for component, fields in components.items():
            background = fields.get("backgroundColor")
            inventory = COMPONENT_USES.get(component, {})
            for name, value in fields.items():
                path = f"components.{component}.{name}"
                entry = inventory.get(name)
                if entry is None or value != entry[1]:
                    self.findings.append(Diagnostic("unclassified-use", path, f"no classification for {value}", 1))
                if (name in TEXT_FIELDS or (entry and entry[0] == "text")) and (component, name) != IDLE_GLYPH:
                    fills = (background,) if background is not None else (entry[2:] if entry else ())
                    if not fills:
                        self.findings.append(Diagnostic("unresolved-text-fill", path, f"no fill for text {value}", 1))
                    for fill in fills:
                        self.component_pair("text", value, fill, path)
                elif entry and entry[0] == "nontext":
                    for fill in entry[2:]:
                        self.component_pair("nontext", value, fill, path)

            if background is None:
                continue
            fill_path = f"components.{component}.backgroundColor"
            if component in FILL_TEXT:
                for fg in FILL_TEXT[component]:
                    self.component_pair("text", fg, background, fill_path)
                continue
            parent = INHERITED_TEXT.get(component)
            fill_entry = inventory.get("backgroundColor")
            if parent and "textColor" not in fields:
                path = f"components.{component}.textColor"
                fg = components.get(parent, {}).get("textColor")
                if fg is None:
                    self.findings.append(Diagnostic("unresolved-text-fill", path,
                                                    f"missing inherited components.{parent}.textColor", 1))
                else:
                    self.component_pair("text", fg, background, path)
            elif (fill_entry and fill_entry[0] == "text-fill"
                  and TEXT_FIELDS.isdisjoint(fields)):
                self.findings.append(Diagnostic("unresolved-text-fill", fill_path,
                                                f"no text foreground for {background}", 1))


def audit_coverage(design, tokens):
    audit = CoverageAudit(tokens)
    for token in sorted(tokens.colors.keys() - COLOR_CLASSIFICATIONS.keys()):
        audit.findings.append(Diagnostic("unclassified-color", f"color.{token}", "no palette classification", 1))
    if design is not None:
        audit.classify_components(design)
    return audit


# D3 floors and swatches are contract constants, not values read from the declarations.
GOLD_BOUNDS = {"light": "#815923", "dark": "#cfb077"}
NEUTRAL_CAP = 0.010
WARNING_MIN_DE76 = 40
DIAL_MIN_STEP = 1.25
DIAL_PAIR = ("sidebar-selection", "sunken")
HULL = "island-hull"
BLACK = "#000000"
RIBBON_MODEL = "token model, not renderer evidence"
RIBBON_ENDPOINTS = (
    ("ghost light", "mark-light", "ghostOpacity", 3),
    ("ghost shadow", "mark-shadow", "ghostOpacity", 1.75),
)
NEUTRALS = (*GENERAL_FILLS, "rule", "border", "ink", "ink-2", "ink-3", "sidebar-selection", "dial-hover",
            "control-pressed", *GRAPHITE_FILLS, "on-graphite", "bar-tint", "bar-tint-hover", "strata-band-b", "island-hull")
# Strata band A uses ground (D3's coverage alias), with no second JSON swatch.


def audit_declarations(tokens, tokens_path):
    declarations = tokens.declarations

    def compare(key, expected, observed):
        if expected != observed:
            return Diagnostic("declaration-drift", f"{tokens_path}:contrastTests.{key}",
                              f"expected {expected}; observed {observed}", 1)
        return None

    checks = []
    if "goldTextBounds" in declarations:
        checks.extend((f"goldTextBounds.{slot}", expected, declarations["goldTextBounds"][slot])
                      for slot, expected in GOLD_BOUNDS.items())
    for name, expected in (("neutralChromaMax", NEUTRAL_CAP), ("warningVsGoldInkMinDE76", WARNING_MIN_DE76)):
        if name in declarations:
            checks.append((name, expected, declarations[name]))
    if "appearances" in declarations:
        for slot in SLOTS:
            if slot not in declarations["appearances"]:
                checks.append(("appearances", slot, "missing"))
    if DIAL_STEP in declarations:
        checks.append((f"{DIAL_STEP}.pair", DIAL_PAIR, declarations[DIAL_STEP][0]))
        checks.append((f"{DIAL_STEP}.minStep", DIAL_MIN_STEP, declarations[DIAL_STEP][1]))
    elif not any(issue.key.startswith(f"contrastTests.{DIAL_STEP}") and issue.status == 2
                 for issue in tokens.diagnostics):
        checks.append((f"{DIAL_STEP}.minStep", DIAL_MIN_STEP, "missing"))
    return [issue for key, expected, observed in checks if (issue := compare(key, expected, observed)) is not None]


def srgb_bytes(color):
    return tuple(int(color[i:i + 2], 16) for i in (1, 3, 5))


def alpha_over(source, backdrop, opacity):
    """Composite encoded sRGB and quantize each channel half up to a byte."""
    # Use the decimal spelling of the opacity so half-byte ties stay exact.
    alpha = Fraction(str(opacity))
    channels = (math.floor(alpha * front + (1 - alpha) * back + Fraction(1, 2))
                for front, back in zip(srgb_bytes(source), srgb_bytes(backdrop)))
    return "#" + "".join(f"{channel:02x}" for channel in channels)


def linear_srgb(color):
    def linearize(c):
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

    return tuple(linearize(byte / 255) for byte in srgb_bytes(color))


def luminance(color):
    r, g, b = linear_srgb(color)
    return math.fsum((0.2126 * r, 0.7152 * g, 0.0722 * b))


def contrast_ratio(foreground, background):
    dark, light = sorted((luminance(foreground), luminance(background)))
    return (light + 0.05) / (dark + 0.05)


def oklch_chroma(color):
    # Same linear sRGB -> OKLab transform as Design/Brand/source/lint_colors.py.
    r, g, b = linear_srgb(color)
    l = (0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b) ** (1 / 3)
    m = (0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b) ** (1 / 3)
    s = (0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b) ** (1 / 3)
    return math.hypot(1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                      0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)


def cielab(color):
    r, g, b = linear_srgb(color)
    # sRGB to XYZ under D65, normalized by the D65 reference white.
    x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
    y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
    z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
    delta = 6 / 29

    def f(t):
        return t ** (1 / 3) if t > delta ** 3 else t / (3 * delta ** 2) + 4 / 29

    fx, fy, fz = f(x), f(y), f(z)
    return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))


def delta_e76(first, second):
    return math.dist(cielab(first), cielab(second))


def threshold_value(value, threshold, places=2):
    """Do not print a rounded value on the wrong side of a threshold."""
    text = f"{value:.{places}f}"
    rounded = float(text)
    if (value < threshold <= rounded) or (rounded <= threshold < value):
        return repr(value)
    return text


@dataclass
class Measurements:
    passed: int = 0
    failed: int = 0
    incomplete: int = 0
    findings: list = field(default_factory=list)
    advisory: list = field(default_factory=list)
    observations: list = field(default_factory=list)

    def record(self, passed, rule, key, message):
        if passed:
            self.passed += 1
        else:
            self.failed += 1
            self.findings.append(Diagnostic(rule, key, message, 1))

    def unavailable(self, key, message):
        self.incomplete += 1
        self.findings.append(Diagnostic("measurement-incomplete", key, message, 1))

    def missing(self, key, context, *inputs):
        self.unavailable(key, f"{context}: missing {', '.join(dict.fromkeys(inputs))}")

    def report(self, label):
        measured = self.passed + self.failed
        expected = measured + self.incomplete
        print(f"{label}: expected={expected} measured={measured} passed={self.passed} failed={self.failed} "
              f"incomplete={self.incomplete} advisory={len(self.advisory)}")
        for message in sorted(self.advisory):
            print(f"Advisory: {message}")
        for message in self.observations:
            print(message)


def fixed_dark_slot(appearance):
    return "darkHC" if appearance in HC_BASE else "dark"


def appearance_label(appearance, effective):
    return f"{appearance} (effective {effective})" if effective != appearance else appearance


def audit_hull(tokens, tokens_path):
    audit = Measurements()
    for appearance in SLOTS:
        key = f"{tokens_path}:color.{HULL}.{appearance}"
        color = tokens.effective_color(HULL, appearance)
        if color is None:
            audit.missing(key, "opaque hull", "swatch")
        else:
            audit.record(color == BLACK, "hull-not-black", key, f"expected opaque {BLACK}; observed {color}")
    return audit


def measure_declared_pairs(tokens, tokens_path):
    audit = Measurements()
    for name, group in tokens.groups.items():
        key = f"{tokens_path}:contrastTests.{name}"
        for foreground, background in group.pairs():
            for appearance in SLOTS:
                effective = appearance
                if group.appearance_policy == "fixed-dark":
                    effective = fixed_dark_slot(appearance)
                slots = [tokens.effective_color(token, effective) for token in (foreground, background)]
                missing = [f"color.{token}.{effective}" for token, color in zip((foreground, background), slots)
                           if color is None]
                context = (f"{foreground} on {background}, {appearance_label(appearance, effective)}, "
                           f"floor {group.floor:g}:1")
                if missing:
                    audit.missing(key, context, *missing)
                else:
                    ratio = contrast_ratio(*slots)
                    # Opaque pairs use the actual hull even when its independent invariant fails.
                    if background == HULL and slots[1] != BLACK:
                        context += f" (observed hull {slots[1]})"
                    audit.record(ratio >= group.floor, "contrast-ratio", key,
                                 f"{context}; ratio {threshold_value(ratio, group.floor)}:1")
    return audit


def measure_dial_step(tokens, tokens_path):
    audit = Measurements()
    key = f"{tokens_path}:contrastTests.{DIAL_STEP}"
    foreground, background = DIAL_PAIR
    for appearance in SLOTS:
        effective = fixed_dark_slot(appearance)
        context = (f"{foreground} on {background}, {appearance_label(appearance, effective)}, "
                   f"floor {DIAL_MIN_STEP:g}:1")
        colors = [tokens.effective_color(token, effective) for token in DIAL_PAIR]
        missing = [f"color.{token}.{effective}" for token, color in zip(DIAL_PAIR, colors) if color is None]
        if missing:
            audit.missing(key, context, *missing)
        else:
            ratio = contrast_ratio(*colors)
            audit.record(ratio >= DIAL_MIN_STEP, "dial-step", key,
                         f"{context}; ratio {threshold_value(ratio, DIAL_MIN_STEP)}:1")
    return audit


def measure_ribbon(tokens, tokens_path):
    audit = Measurements()
    key = f"{tokens_path}:contrastTests.{RIBBON}"
    # The two effective slots cover both system themes. The declaration's ratios are historical.
    for effective in ("dark", "darkHC"):
        hull = tokens.effective_color(HULL, effective)
        for endpoint, token, opacity_key, floor in RIBBON_ENDPOINTS:
            context = f"{endpoint}: {token} on {HULL}, {effective}, floor {floor:g}:1"
            color = tokens.effective_color(token, effective)
            opacity = tokens.island_opacities.get(opacity_key)
            inputs = {f"color.{HULL}.{effective}": hull, f"color.{token}.{effective}": color,
                      f"island.{opacity_key}": opacity}
            missing = [name for name, value in inputs.items() if value is None]
            if missing:
                audit.missing(key, f"{context}; {RIBBON_MODEL}", *missing)
            elif hull != BLACK:
                audit.unavailable(key, f"{context}; requires opaque {BLACK}; observed {hull}; {RIBBON_MODEL}")
            else:
                blended = alpha_over(color, BLACK, opacity)
                ratio = contrast_ratio(blended, BLACK)
                passed = ratio >= floor
                message = (f"{context}; island.{opacity_key}={opacity:g}, blended {blended}, "
                           f"ratio {threshold_value(ratio, floor)}:1; {RIBBON_MODEL}")
                audit.record(passed, "ribbon-contrast", key, message)
                if passed:
                    audit.observations.append(f"Ribbon model: {message}; pass")
    return audit


def measure_color_limits(tokens, tokens_path):
    audit = Measurements()
    for appearance in SLOTS:
        for token in NEUTRALS:
            key = f"{tokens_path}:color.{token}.{appearance}"
            color = tokens.effective_color(token, appearance)
            if color is None:
                audit.missing(key, "neutral chroma (cap 0.010)", "swatch")
                continue
            chroma = oklch_chroma(color)
            audit.record(chroma <= NEUTRAL_CAP, "neutral-chroma", key,
                         f"{color}: chroma {threshold_value(chroma, NEUTRAL_CAP, 4)}; cap 0.010")

        gold = tokens.effective_color("gold-ink", appearance)
        base = HC_BASE.get(appearance, appearance)
        bound = GOLD_BOUNDS[base]
        key = f"{tokens_path}:color.gold-ink.{appearance}"
        direction = "no lighter" if base == "light" else "no darker"
        if gold is None:
            audit.missing(key, f"gold luminance ({direction} than {bound})", "swatch")
        else:
            observed, limit = luminance(gold), luminance(bound)
            passes = observed <= limit if base == "light" else observed >= limit
            audit.record(passes, "gold-luminance", key,
                         f"{gold} luminance {threshold_value(observed, limit, 6)}; expected {direction} "
                         f"than {bound} (luminance {limit:.6f})")

        warning = tokens.effective_color("warning", appearance)
        key = f"{tokens_path}:color.warning.{appearance}"
        context = f"warning on gold-ink, {appearance}, CIE76"
        if appearance in HC_BASE:
            if warning is None or gold is None:
                audit.advisory.append(f"{context}: incomplete (missing swatch); no hard floor")
            else:
                audit.advisory.append(f"{context}: distance {delta_e76(warning, gold):.2f}; no hard floor")
        elif warning is None or gold is None:
            missing = [name for name, color in (("warning", warning), ("gold-ink", gold)) if color is None]
            audit.missing(key, f"{context}, floor 40", *missing)
        else:
            distance = delta_e76(warning, gold)
            audit.record(distance >= WARNING_MIN_DE76, "warning-separation", key,
                         f"{context}: distance {threshold_value(distance, WARNING_MIN_DE76)}; floor 40")
    return audit


def bar_proxy_swatches(tokens):
    """O3 default: the alpha-over proxy is advisory; opaque tint is the hard check (text_on_bar_tint)."""
    bar, opacity = tokens.bar_device, tokens.tint_opacity
    if bar is None or opacity is None:
        return
    for appearance in SLOTS:
        tint = tokens.effective_color(bar.tint, appearance)
        for backdrop in bar.static_backdrops:
            if tint is None:
                yield (f"Bar proxy (advisory): {bar.tint}, {appearance}, opacity {opacity:g}, "
                       f"backdrop {backdrop}, missing tint swatch")
                continue
            blend = alpha_over(tint, backdrop, opacity)
            ratios = ", ".join(
                f"{fg} {contrast_ratio(color, blend):.2f}:1" if (color := tokens.effective_color(fg, appearance))
                else f"{fg} missing" for fg in bar.foregrounds)
            yield (f"Bar proxy (advisory): {bar.tint}, {appearance}, opacity {opacity:g}, "
                   f"backdrop {backdrop}, blended {blend}; {ratios}; floor {bar.floor:g}:1, not rendered evidence")
    yield (f"Device-only: {', '.join(bar.foregrounds)} on {bar.tint} glass and opaque paths over "
           f"{', '.join(bar.device_backdrops)}, both themes, each Reduce Transparency and Increase Contrast "
           f"combination; not measured here")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--design", type=Path, default=ROOT / "DESIGN.md")
    parser.add_argument("--tokens", type=Path, default=ROOT / "Design/System/tokens.json")
    args = parser.parse_args(argv)
    diagnostics = []
    design = read_input(args.design, parse_design, diagnostics)
    tokens = read_input(args.tokens, parse_tokens, diagnostics)
    if tokens is not None:
        comparable = design is not None and tokens.colors is not None
        # Slot comparison can give missing-base findings with both source paths and values.
        diagnostics.extend(issue._replace(key=f"{args.tokens}:{issue.key}") for issue in tokens.diagnostics
                           if not comparable or issue.rule != "missing-base-slot")
        if comparable:
            findings, matched, incomplete = compare_slots(design, tokens, args.design, args.tokens)
            diagnostics.extend(findings)
            print(f"Slot parity: checked={matched + len(findings)} matched={matched} "
                  f"failed={len(findings)} incomplete={incomplete}")
            findings, matched = compare_mapped(design, tokens, args.design, args.tokens)
            diagnostics.extend(findings)
            print(f"Mapped parity: checked={matched + len(findings)} matched={matched} failed={len(findings)}")
            if any(key.startswith("button.") for key in tokens.mirrors):
                print(f"Unmapped for parity (no named front-matter component): {', '.join(UNMAPPED_BUTTONS)}")
        if tokens.colors is not None:
            audit = audit_coverage(design, tokens)
            diagnostics.extend(issue._replace(
                key=f"{args.design if issue.key.startswith('components.') else args.tokens}:{issue.key}"
            ) for issue in audit.findings)
            missing = {key for key in audit.required if audit.declared.get(key[:-1], 0) < key.floor}
            print(f"Coverage: required={len(audit.required)} declared={len(audit.required) - len(missing)} "
                  f"missing={len(missing)} findings={len(audit.findings)}")
            for label, measurements in (("Opaque hull slots", audit_hull(tokens, args.tokens)),
                                        ("Declared pair measurements", measure_declared_pairs(tokens, args.tokens)),
                                        ("Dial step", measure_dial_step(tokens, args.tokens)),
                                        ("Ribbon checks", measure_ribbon(tokens, args.tokens)),
                                        ("Color limits", measure_color_limits(tokens, args.tokens))):
                diagnostics.extend(measurements.findings)
                measurements.report(label)
            for swatch in bar_proxy_swatches(tokens):
                print(swatch)
        diagnostics.extend(audit_declarations(tokens, args.tokens))
    status = max((issue.status for issue in diagnostics), default=0)
    if status != 2:
        print(f"Inputs read: {len(design.component_colors)} component color fields, "
              f"{sum(len(group.foregrounds) * len(group.backgrounds) for group in tokens.groups.values())} declared pairs, "
              f"{int(tokens.bar_device is not None)} bar device declarations.")
    for issue in sorted(set(diagnostics)):
        print(issue, file=sys.stderr)
    return status


if __name__ == "__main__":
    sys.exit(main())
