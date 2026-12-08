"""Offline fixture tests for the design-contrast checker."""

import json
from pathlib import Path
import runpy
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest


CHECKER = Path(__file__).resolve().with_name("check.py")
ROOT = CHECKER.parents[2]
BAR_DESCRIPTOR = "bar-tint composited over white, black, #7d7f80 photo, video"
DESIGN = '''---
# gstack: design-md-format=spec
name: Halo fixture
colors: # committed-style comment
  ink: "#101010" # not part of the color
  ink-dark: '#EEEEEE'
  ink-2: "#202020"
  ink-2-dark: "#DDDDDD"
  ground: "#EEEEEE"
  ground-dark: "#101010"
  bar-tint: "#FFFFFF"
  bar-tint-dark: "#000000"
components:
  floating-bar:
    backgroundColor: "{colors.bar-tint}"
    tintOpacity: 0.92 # model input
  label:
    textColor: '{colors.ink}'
    rounded: "{rounded.xl}"
---
colors:
  ink: "not a color; prose is ignored"
'''


def fixture_tokens():
    return {
        "color": {
            "ink": {"light": "#101010", "dark": "#eeeeee"},
            "ink-2": {"light": "#202020", "dark": "#dddddd"},
            "ground": {"light": "#eeeeee", "dark": "#101010"},
            "bar-tint": {"light": "#ffffff", "dark": "#000000"},
        },
        "floatingBar": {"tintOpacity": 0.92},
        "island": {
            "ghostOpacity": 0.45,
            "processingRibbonMarkLight": 0.6,
            "processingRibbonMarkShadow": 0.72,
        },
        "contrastTests": {
            "text_4.5": {"fg": ["ink", "ink-2"], "bg": ["ground", "bar-tint"]},
            "bar_labels_4.5_device": {"fg": ["ink", "ink-2"], "bg": [BAR_DESCRIPTOR]},
            "goldTextBounds": {"light": "#815923 or darker", "dark": "#cfb077 or lighter"},
            "neutralChromaMax": 0.01,
            "warningVsGoldInkMinDE76": 40,
            "appearances": ["light", "dark", "lightHC", "darkHC"],
        },
    }


class FixtureTests(unittest.TestCase):
    def run_checker(self, *args, cwd=None):
        result = subprocess.run(
            ["/usr/bin/python3", "-I", "-S", str(CHECKER), *map(str, args)],
            cwd=cwd, capture_output=True, text=True, timeout=10,
        )
        self.assertNotIn("Traceback", result.stderr)
        return result

    def run_fixture(self, *, design=DESIGN, tokens=None, raw_tokens=None):
        # Fixtures live under the approved tooling path and are removed even on failure.
        with tempfile.TemporaryDirectory(dir=CHECKER.parent) as directory:
            directory = Path(directory)
            design_path, tokens_path = directory / "DESIGN.md", directory / "tokens.json"
            if design is not None:
                design_path.write_text(design, encoding="utf-8")
            tokens_path.write_text(
                raw_tokens if raw_tokens is not None else json.dumps(
                    fixture_tokens() if tokens is None else tokens
                ), encoding="utf-8",
            )
            return self.run_checker("--design", design_path, "--tokens", tokens_path, cwd=directory)


class InputTests(FixtureTests):
    def assert_invalid(self, result, diagnostic, key):
        self.assertEqual(result.returncode, 2, (result.stdout, result.stderr))
        self.assertIn(diagnostic, result.stderr)
        self.assertIn(key, result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def reader(self):
        self.assertTrue(CHECKER.is_file(), "the input reader has not been implemented")
        return runpy.run_path(str(CHECKER))

    def test_committed_comment_and_quote_syntax(self):
        result = self.run_fixture()
        # Task 2.1 must not report a passing contrast check before measurement exists.
        self.assertEqual(result.returncode, 1, (result.stdout, result.stderr))
        self.assertIn("checks-pending", result.stderr)
        self.assertIn("4 declared pairs", result.stdout)
        self.assertIn("1 bar device declaration", result.stdout)
        design = self.reader()["parse_design"](DESIGN)
        self.assertEqual(design.colors["ink-dark"], "#eeeeee")
        self.assertEqual(design.tint_opacity, 0.92)
        self.assertEqual(design.component_colors["components.label.textColor"], "{colors.ink}")
        self.assertNotIn("components.label.rounded", design.component_colors)

    def test_accepts_committed_sources_from_another_working_directory(self):
        result = self.run_checker(cwd=CHECKER.parent)
        self.assertEqual(result.returncode, 1, (result.stdout, result.stderr))
        self.assertIn("checks-pending", result.stderr)
        self.assertNotIn("invalid-", result.stderr)
        self.assertIn("1 bar device declaration", result.stdout)

    def test_ordinary_cartesian_group_exposes_all_pairs(self):
        tokens = self.reader()["parse_tokens"](json.dumps(fixture_tokens()))
        group = tokens.groups["text_4.5"]
        self.assertEqual(group.floor, 4.5)
        self.assertEqual(list(group.pairs()), [
            ("ink", "ground"), ("ink", "bar-tint"),
            ("ink-2", "ground"), ("ink-2", "bar-tint"),
        ])

    def test_bar_device_descriptor_decodes_to_model_inputs(self):
        tokens = self.reader()["parse_tokens"]((ROOT / "Design/System/tokens.json").read_text())
        self.assertNotIn("bar_labels_4.5_device", tokens.groups)
        self.assertEqual(tokens.bar_device.foregrounds, ("ink", "ink-2"))
        self.assertEqual(tokens.bar_device.tint, "bar-tint")
        self.assertEqual(tokens.bar_device.static_backdrops, ("#ffffff", "#000000", "#7d7f80"))
        self.assertEqual(tokens.bar_device.device_backdrops, ("white", "black", "photo", "video"))
        self.assertEqual(tokens.bar_device.floor, 4.5)

    def test_discovers_unknown_component_fields_before_inventory_lookup(self):
        design = DESIGN.replace("  label:\n", '''  label:
    unexpectedAccent: "{colors.ink}"
    unexpectedLiteral: '#ABCDEF'
''')
        fields = self.reader()["parse_design"](design).component_colors
        self.assertEqual(fields["components.label.unexpectedAccent"], "{colors.ink}")
        self.assertEqual(fields["components.label.unexpectedLiteral"], "#abcdef")

    def test_missing_or_unterminated_front_matter(self):
        for design in ("# heading\n" + DESIGN, DESIGN.rsplit("---", 1)[0]):
            with self.subTest(design=design[:25]):
                self.assert_invalid(self.run_fixture(design=design), "invalid-front-matter", "DESIGN.md")

    def test_missing_or_empty_consumed_sections(self):
        for design, key in ((DESIGN.replace("colors: #", "palette: #"), "colors"),
                            (DESIGN.split("components:")[0] + "components:\n---\n", "components")):
            with self.subTest(key=key):
                self.assert_invalid(self.run_fixture(design=design), "invalid-shape", key)

    def test_malformed_bar_descriptor(self):
        for bad in (["bar-tint"], [BAR_DESCRIPTOR + " "], [BAR_DESCRIPTOR, "ground"]):
            with self.subTest(bg=bad):
                tokens = fixture_tokens()
                tokens["contrastTests"]["bar_labels_4.5_device"]["bg"] = bad
                self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-bar-descriptor",
                                    "contrastTests.bar_labels_4.5_device.bg")

    def test_unknown_token_in_ordinary_group(self):
        for bad in ("not-a-token", BAR_DESCRIPTOR):
            with self.subTest(token=bad):
                tokens = fixture_tokens()
                tokens["contrastTests"]["text_4.5"]["bg"] = [bad]
                self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-reference",
                                    "contrastTests.text_4.5.bg[0]")

    def test_bar_foregrounds_are_still_token_references(self):
        tokens = fixture_tokens()
        tokens["contrastTests"]["bar_labels_4.5_device"]["fg"] = ["absent"]
        self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-reference",
                            "contrastTests.bar_labels_4.5_device.fg[0]")

    def test_missing_referenced_json_token_preserves_parity_finding(self):
        tokens = fixture_tokens()
        del tokens["color"]["ink"]
        result = self.run_fixture(tokens=tokens)
        self.assert_invalid(result, "invalid-reference", "contrastTests.text_4.5.fg[0]")
        self.assertIn("missing-counterpart", result.stderr)
        self.assertIn("colors.ink", result.stderr)
        self.assertIn("color.ink", result.stderr)

    def test_nonfinite_opacity_does_not_hide_independent_findings(self):
        tokens = fixture_tokens()
        del tokens["color"]["ink"]
        tokens["floatingBar"]["tintOpacity"] = float("inf")
        result = self.run_fixture(tokens=tokens)
        self.assert_invalid(result, "invalid-number", "floatingBar.tintOpacity")
        self.assertIn("invalid-reference", result.stderr)
        self.assertIn("missing-counterpart", result.stderr)

    def test_malformed_hex_in_each_consumed_source(self):
        for bad in ("#GG0000", "#123", "#12345678"):
            with self.subTest(value=bad):
                self.assert_invalid(self.run_fixture(design=DESIGN.replace('"#101010"', f'"{bad}"', 1)),
                                    "invalid-hex", "colors.ink")
                tokens = fixture_tokens()
                tokens["color"]["ink"]["light"] = bad
                self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-hex", "color.ink.light")

    def test_unsupported_component_color_syntax(self):
        design = DESIGN.replace("'{colors.ink}'", '"blend({colors.ink}, #ffffff)"')
        self.assert_invalid(self.run_fixture(design=design), "invalid-color-syntax",
                            "components.label.textColor")

    def test_duplicate_front_matter_keys(self):
        for line, key in (("colors: # committed-style comment", "colors"),
                          ('  ink: "#101010" # not part of the color', "colors.ink"),
                          ("  label:", "components.label"),
                          ("    textColor: '{colors.ink}'", "components.label.textColor")):
            with self.subTest(key=key):
                self.assert_invalid(self.run_fixture(design=DESIGN.replace(line, line + "\n" + line)),
                                    "duplicate-key", key)

    def test_duplicate_json_keys(self):
        raw = json.dumps(fixture_tokens()).replace('"ink": {', '"ink": {}, "ink": {', 1)
        self.assert_invalid(self.run_fixture(raw_tokens=raw), "duplicate-key", "color.ink")

    def test_unreadable_input(self):
        self.assert_invalid(self.run_fixture(design=None), "invalid-file", "DESIGN.md")
        self.assert_invalid(self.run_checker("--tokens", CHECKER), "invalid-json", "check.py")
        with tempfile.TemporaryDirectory(dir=CHECKER.parent) as directory:
            self.assert_invalid(self.run_checker("--tokens", Path(directory) / "absent.json"),
                                "invalid-file", "absent.json")

    def test_unknown_slot_name(self):
        tokens = fixture_tokens()
        tokens["color"]["ink"]["darkHc"] = "#ffffff"
        self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-slot", "color.ink.darkHc")

    def test_ambiguous_front_matter_slot_mapping(self):
        tokens = fixture_tokens()
        tokens["color"]["ink-dark"] = tokens["color"]["ink"].copy()
        self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-slot", "colors.ink-dark")

    def test_weaker_floor_does_not_change_group_role(self):
        tokens = fixture_tokens()
        groups = tokens["contrastTests"]
        groups["text_3"] = groups.pop("text_4.5")
        result = self.run_fixture(tokens=tokens)
        self.assertEqual(result.returncode, 1, (result.stdout, result.stderr))
        self.assertIn("checks-pending", result.stderr)
        group = self.reader()["parse_tokens"](json.dumps(tokens)).groups["text_3"]
        self.assertEqual((group.role, group.appearance_policy, group.floor), ("text", "ordinary", 3))

    def test_invalid_opacities(self):
        for value in (True, "0.92", float("nan"), float("inf"), 1.1, -0.1):
            with self.subTest(value=value):
                tokens = fixture_tokens()
                tokens["floatingBar"]["tintOpacity"] = value
                self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-number",
                                    "floatingBar.tintOpacity")
        for value in ("true", '"0.92"', ".inf", "1.1"):
            with self.subTest(design_value=value):
                self.assert_invalid(self.run_fixture(design=DESIGN.replace("0.92", value)),
                                    "invalid-number", "components.floating-bar.tintOpacity")

    def test_invalid_threshold_and_appearance(self):
        tokens = fixture_tokens()
        tokens["contrastTests"]["neutralChromaMax"] = True
        self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-number",
                            "contrastTests.neutralChromaMax")
        tokens = fixture_tokens()
        tokens["contrastTests"]["appearances"][-1] = "darkHc"
        self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-slot", "contrastTests.appearances[3]")

    def test_empty_duplicate_and_unsupported_pair_shapes(self):
        for bad in ([], ["ink", "ink"], "ink"):
            with self.subTest(fg=bad):
                tokens = fixture_tokens()
                tokens["contrastTests"]["text_4.5"]["fg"] = bad
                self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-shape", "contrastTests.text_4.5.fg")
        tokens = fixture_tokens()
        tokens["contrastTests"]["text_4.5"]["pairs"] = [["ink", "ground"]]
        self.assert_invalid(self.run_fixture(tokens=tokens), "invalid-shape", "contrastTests.text_4.5.pairs")

    def test_missing_dark_slot_remains_resolvable_but_has_no_fallback(self):
        tokens = fixture_tokens()
        del tokens["color"]["ink"]["dark"]
        parsed = self.reader()["parse_tokens"](json.dumps(tokens))
        self.assertEqual(parsed.effective_color("ink", "lightHC"), "#101010")
        self.assertIsNone(parsed.effective_color("ink", "darkHC"))
        result = self.run_fixture(tokens=tokens)
        self.assertEqual(result.returncode, 1, (result.stdout, result.stderr))
        self.assertIn("missing-base-slot", result.stderr)
        self.assertIn("color.ink.dark", result.stderr)
        self.assertNotIn("invalid-reference", result.stderr)

    def test_invalid_arguments(self):
        result = self.run_checker("--design")
        self.assertEqual(result.returncode, 2)
        self.assertIn("--design", result.stderr)


class ParityTests(FixtureTests):
    """Basic slot checks only; non-isomorphic mappings await O2."""

    def assert_no_drift(self, result):
        self.assertEqual(result.returncode, 1, (result.stdout, result.stderr))
        self.assertIn("checks-pending", result.stderr)
        # This small parity fixture deliberately does not declare the D3 inventory.
        parity_rules = ("missing-base-slot:", "missing-counterpart:", "slot-mismatch:", "invalid-")
        self.assertFalse(any(line.startswith(parity_rules) for line in result.stderr.splitlines()), result.stderr)
        self.assertIn("Slot parity: checked=16 matched=16 failed=0 incomplete=0", result.stdout)

    def assert_finding(self, result, *parts):
        self.assertEqual(result.returncode, 1, (result.stdout, result.stderr))
        for line in result.stderr.splitlines():
            if all(part in line for part in parts):
                return
        self.fail(f"no finding with {parts!r} in:\n{result.stderr}")

    def test_case_only_colors_match(self):
        self.assert_no_drift(self.run_fixture())

    def test_explicit_override_equal_to_same_theme_fallback(self):
        tokens = fixture_tokens()
        tokens["color"]["ink"]["darkHC"] = "#EEEEEE"
        self.assert_no_drift(self.run_fixture(tokens=tokens))
        design = DESIGN.replace("  ink-2:", '  ink-hc-dark: "#eeeeee"\n  ink-2:')
        self.assert_no_drift(self.run_fixture(design=design))

    def test_hc_only_drift_reports_both_source_values(self):
        for slot, suffix, value in (("lightHC", "-hc", "#101010"), ("darkHC", "-hc-dark", "#eeeeee")):
            with self.subTest(slot=slot):
                tokens = fixture_tokens()
                tokens["color"]["ink"][slot] = "#abcdef"
                self.assert_finding(self.run_fixture(tokens=tokens), "slot-mismatch:",
                                    f"tokens.json:color.ink.{slot}",
                                    f"DESIGN.md:colors.ink{suffix}", value, "#abcdef")

    def test_missing_dark_prevents_only_dependent_declared_measurements(self):
        tokens = fixture_tokens()
        del tokens["color"]["ink"]["dark"]
        groups = tokens["contrastTests"]
        groups["dial_hover_ink_on_sidebar_selection_4.5"] = {"fg": ["ink"], "bg": ["ground"]}
        result = self.run_fixture(tokens=tokens)
        self.assert_finding(result, "missing-base-slot:", "tokens.json:color.ink.dark",
                            "DESIGN.md:colors.ink-dark", "#eeeeee", "absent")
        messages = [line for line in result.stderr.splitlines()
                    if line.startswith("measurement-incomplete:")
                    and (":contrastTests.text_4.5:" in line
                         or ":contrastTests.dial_hover_ink_on_sidebar_selection_4.5:" in line)]
        self.assertEqual(len(messages), 8, messages)
        self.assert_finding(result, "measurement-incomplete:", "text_4.5", "ink on ground", "darkHC", "4.5:1")
        self.assert_finding(result, "measurement-incomplete:", "dial_hover_ink_on_sidebar_selection_4.5",
                            "ink on ground", "lightHC", "effective darkHC")
        self.assertIn("Declared pair measurements: expected=20 measured=12 passed=12 failed=0 incomplete=8 pending=0",
                      result.stdout)
        self.assertNotIn("invalid-reference", result.stderr)

    def test_missing_front_matter_base_slot(self):
        design = DESIGN.replace("  ink-dark: '#EEEEEE'\n", "")
        self.assert_finding(self.run_fixture(design=design), "missing-counterpart:",
                            "DESIGN.md:colors.ink-dark", "tokens.json:color.ink.dark", "#eeeeee", "absent")

    def test_missing_unreferenced_json_counterpart(self):
        design = DESIGN.replace("  ground:", '  extra: "#112233"\n  extra-dark: "#445566"\n  ground:')
        result = self.run_fixture(design=design)
        self.assert_finding(result, "missing-counterpart:", "tokens.json:color.extra", "DESIGN.md:colors.extra")
        self.assertNotIn("invalid-reference", result.stderr)

    def test_hull_mentioned_only_in_prose_is_missing(self):
        tokens = fixture_tokens()
        tokens["color"]["island-hull"] = {"light": "#000000", "dark": "#000000"}
        design = DESIGN + '\nisland-hull: "#000000"\nisland-hull-dark: "#000000"\n'
        self.assert_finding(self.run_fixture(design=design, tokens=tokens), "missing-counterpart:",
                            "DESIGN.md:colors.island-hull", "tokens.json:color.island-hull.light")


def coverage_fixture(color_overrides=None):
    """Synthetic slots with the declared non-bar coverage contract."""
    tokens = fixture_tokens()
    groups = tokens["contrastTests"]
    declarations = {
        "text_4.5": ("ink ink-2 ink-3 gold-ink success warning error info", "ground surface sunken selection"),
        "text_on_gold_wash_4.5": ("ink ink-2", "gold-wash"),
        "text_on_sidebar_selection_4.5": ("ink ink-2", "sidebar-selection"),
        "text_on_control_pressed_4.5": ("ink ink-2 error", "control-pressed"),
        "text_on_strata_band_b_4.5": ("ink ink-2 ink-3", "strata-band-b"),
        "text_on_graphite_4.5": ("on-graphite", "graphite graphite-hover graphite-pressed"),
        "nontext_3": ("border mark-light mark-shadow graphite", "ground surface sunken"),
        "strata_nontext_3": ("border ink-3", "strata-band-b"),
        "nontext_3.0": ("ink-3", "sunken"),  # Idle-mark glyph in the opaque well.
        "error_badge_glyph_3": ("on-error", "error"),
        "graphite_pressed_3": ("graphite-pressed", "ground surface"),
        "text_on_island_hull_4.5": ("ink ink-2 ink-3 gold-ink warning error info", "island-hull"),
        "nontext_on_island_hull_3": ("mark-light mark-shadow border graphite", "island-hull"),
        "dial_hover_ink_on_sidebar_selection_4.5": ("ink", "sidebar-selection"),
    }
    for name, (fg, bg) in declarations.items():
        groups[name] = {"fg": fg.split(), "bg": bg.split()}
        for foreground in fg.split():
            tokens["color"].setdefault(foreground, {"light": "#000000", "dark": "#ffffff"})
        for background in bg.split():
            tokens["color"].setdefault(background, {"light": "#ffffff", "dark": "#000000"})
    groups["dial_hover_step_sidebar_vs_sunken"] = {
        "pair": ["sidebar-selection", "sunken"], "minStep": 1.25,
    }
    for fill, group in (
        ("gold-wash", "text_on_gold_wash_4.5"), ("sidebar-selection", "text_on_sidebar_selection_4.5"),
        ("control-pressed", "text_on_control_pressed_4.5"), ("strata-band-b", "text_on_strata_band_b_4.5"),
    ):
        tokens["color"][fill]["allowedText"] = groups[group]["fg"].copy()
    components = {
        "floating-bar": {"backgroundColor": "bar-tint"},
        "floating-bar-mark-idle": {"textColor": "ink-3"},
        "strata-band-a": {"backgroundColor": "strata-band-a"},
        "strata-band-b": {"backgroundColor": "strata-band-b"},
        "button-primary": {"backgroundColor": "graphite", "textColor": "on-graphite"},
        "button-primary-hover": {"backgroundColor": "graphite-hover"},
        "button-primary-pressed": {"backgroundColor": "graphite-pressed"},
        "button-secondary": {"backgroundColor": "surface", "textColor": "ink"},
        "button-secondary-hover": {"backgroundColor": "sunken"},
        "hallmark": {"backgroundColor": "sunken", "textColor": "gold-ink"},
    }
    for name, slots in (color_overrides or {}).items():
        tokens["color"].setdefault(name, {}).update(slots)
    lines = ["---", "colors:"]
    for name, slots in [*tokens["color"].items(), ("strata-band-a", tokens["color"]["ground"])]:
        lines.extend((f'  {name}: "{slots["light"]}"', f'  {name}-dark: "{slots["dark"]}"'))
        for slot, suffix in (("lightHC", "-hc"), ("darkHC", "-hc-dark")):
            if slot in slots:
                lines.append(f'  {name}{suffix}: "{slots[slot]}"')
    lines.append("components:")
    for name, fields in components.items():
        lines.append(f"  {name}:")
        lines.extend(f'    {field}: "{{colors.{color}}}"' for field, color in fields.items())
        if name == "floating-bar":
            lines.append("    tintOpacity: 0.92")
    return "\n".join([*lines, "---", ""]), tokens


class CoverageTests(FixtureTests):
    """Decision-independent D3 cases; composer and bar text are not accepted here."""

    def assert_findings(self, result, *findings):
        self.assertEqual(result.returncode, 1, (result.stdout, result.stderr))
        self.assertIn("Coverage: ", result.stdout)
        # Measure coverage independently of arithmetic on these synthetic swatches.
        rules = ("missing-coverage:", "restricted-fill:", "unclassified-", "unresolved-text-fill:")
        lines = [line for line in result.stderr.splitlines() if line.startswith(rules)]
        self.assertTrue(lines or not findings, result.stderr)
        for fragments in findings:
            self.assertTrue(any(all(part in line for part in fragments) for line in lines),
                            f"no finding with {fragments!r} in:\n{result.stderr}")
        if not findings:
            self.assertEqual(lines, [], result.stderr)

    def test_complete_independent_fixture_has_no_coverage_findings(self):
        design, tokens = coverage_fixture()
        self.assert_findings(self.run_fixture(design=design, tokens=tokens))

    def test_removed_pair(self):
        design, tokens = coverage_fixture()
        tokens["contrastTests"]["text_4.5"]["fg"].remove("info")
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("missing-coverage:", "info on selection", "ordinary", "lightHC", "4.5:1"))

    def test_renamed_text_floor(self):
        design, tokens = coverage_fixture()
        groups = tokens["contrastTests"]
        groups["text_3"] = groups.pop("text_4.5")
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("missing-coverage:", "ink on ground", "text", "ordinary", "darkHC", "4.5:1"))

    def test_band_b_outline_does_not_cover_label(self):
        design, tokens = coverage_fixture()
        tokens["contrastTests"]["text_on_strata_band_b_4.5"]["fg"].remove("ink-3")
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("missing-coverage:", "ink-3 on strata-band-b", "text", "ordinary", "4.5:1"))

    def test_fixed_dark_dial_does_not_cover_sidebar_label(self):
        design, tokens = coverage_fixture()
        tokens["contrastTests"]["text_on_sidebar_selection_4.5"]["fg"].remove("ink")
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("missing-coverage:", "ink on sidebar-selection", "ordinary", "light", "4.5:1"))

    def test_raising_a_floor_preserves_coverage(self):
        design, tokens = coverage_fixture()
        groups = tokens["contrastTests"]
        groups["text_5"] = groups.pop("text_4.5")
        self.assert_findings(self.run_fixture(design=design, tokens=tokens))

    def test_gold_wash_policy_is_not_editable_by_widening_both_declarations(self):
        design, tokens = coverage_fixture()
        tokens["color"]["gold-wash"]["allowedText"].append("gold-ink")
        tokens["contrastTests"]["text_on_gold_wash_4.5"]["fg"].append("gold-ink")
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("restricted-fill:", "color.gold-wash.allowedText", "gold-ink"),
                             ("restricted-fill:", "text_on_gold_wash_4.5", "gold-ink on gold-wash", "4.5:1"))

    def test_graphite_label_cannot_be_declared_on_ground(self):
        design, tokens = coverage_fixture()
        tokens["contrastTests"]["text_on_graphite_4.5"]["bg"].append("ground")
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("restricted-fill:", "on-graphite on ground", "ordinary", "4.5:1"))

    def test_rule_is_not_a_text_fill(self):
        design, tokens = coverage_fixture()
        tokens["color"]["rule"] = tokens["color"]["ground"].copy()
        design = design.replace("colors:\n", 'colors:\n  rule: "#eeeeee"\n  rule-dark: "#101010"\n')
        tokens["contrastTests"]["text_4.5"]["bg"].append("rule")
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("restricted-fill:", "ink on rule", "ordinary", "4.5:1"))

    def test_new_shared_color_without_classification(self):
        design, tokens = coverage_fixture()
        tokens["color"]["new-paint"] = {"light": "#112233", "dark": "#445566"}
        design = design.replace("colors:\n", 'colors:\n  new-paint: "#112233"\n  new-paint-dark: "#445566"\n')
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("unclassified-color:", "color.new-paint"))

    def test_unclassified_new_fill_uses_existing_palette_color(self):
        design, tokens = coverage_fixture()
        design = design.replace("components:\n", 'components:\n  new-panel:\n    backgroundColor: "{colors.surface}"\n')
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("unclassified-use:", "components.new-panel.backgroundColor", "surface"))

    def test_previously_unknown_field_is_not_filtered_out(self):
        design, tokens = coverage_fixture()
        design = design.replace("  hallmark:\n", '  hallmark:\n    customAccent: "{colors.ink}"\n')
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("unclassified-use:", "components.hallmark.customAccent", "ink"))

    def test_literal_equal_to_token_is_not_an_alias(self):
        design, tokens = coverage_fixture()
        design = design.replace('"{colors.strata-band-a}"', '"#EEEEEE"')
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("unclassified-use:", "components.strata-band-a.backgroundColor", "#eeeeee"))

    def test_idle_glyph_exception_does_not_apply_to_semantic_text(self):
        design, tokens = coverage_fixture()
        self.assert_findings(self.run_fixture(design=design, tokens=tokens))
        design = design.replace("  hallmark:\n", '  hallmark:\n    tertiaryTextColor: "{colors.on-error}"\n')
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("missing-coverage:", "components.hallmark.tertiaryTextColor", "on-error on sunken", "4.5:1"),
                             ("unclassified-use:", "components.hallmark.tertiaryTextColor"))

    def test_band_a_uses_ground_not_an_equal_hex_fill(self):
        design, tokens = coverage_fixture()
        tokens["contrastTests"]["text_4.5"]["bg"].remove("ground")
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("missing-coverage:", "components.strata-band-a.backgroundColor", "ink-3 on ground", "4.5:1"))

    def test_inherited_button_text_uses_each_state_fill(self):
        design, tokens = coverage_fixture()
        tokens["contrastTests"]["text_on_graphite_4.5"]["bg"].remove("graphite-hover")
        tokens["contrastTests"]["text_on_graphite_4.5"]["bg"].remove("graphite-pressed")
        tokens["contrastTests"]["text_4.5"]["bg"].remove("sunken")
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("missing-coverage:", "components.button-primary-hover.textColor", "on-graphite on graphite-hover"),
                             ("missing-coverage:", "components.button-primary-pressed.textColor", "on-graphite on graphite-pressed"),
                             ("missing-coverage:", "components.button-secondary-hover.textColor", "ink on sunken"))

    def test_known_text_fill_without_foreground_is_unresolved(self):
        design, tokens = coverage_fixture()
        design = design.replace('    textColor: "{colors.gold-ink}"\n', '')
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("unresolved-text-fill:", "components.hallmark.backgroundColor", "sunken"))

    def test_text_declaration_does_not_cover_idle_glyph(self):
        design, tokens = coverage_fixture()
        del tokens["contrastTests"]["nontext_3.0"]
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("missing-coverage:", "components.floating-bar-mark-idle.textColor",
                              "ink-3 on sunken", "nontext", "3:1"))

    def test_graphite_fill_rejects_another_component_foreground(self):
        design, tokens = coverage_fixture()
        design = design.replace('    textColor: "{colors.on-graphite}"', '    textColor: "{colors.ink}"')
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("restricted-fill:", "components.button-primary.textColor", "ink on graphite", "4.5:1"))

    def test_restricted_fill_policy_applies_to_actual_component(self):
        design, tokens = coverage_fixture()
        design = design.replace('backgroundColor: "{colors.graphite-hover}"', 'backgroundColor: "{colors.surface}"')
        self.assert_findings(self.run_fixture(design=design, tokens=tokens),
                             ("restricted-fill:", "components.button-primary-hover.textColor", "on-graphite on surface", "4.5:1"))


def contrast_fixture(overrides=None):
    colors = {
        "ink": {"light": "#000000", "dark": "#ffffff"},
        "ground": {"light": "#ffffff", "dark": "#000000"},
        "rule": {"light": "#eeeeee", "dark": "#222222"},
        "gold-ink": {"light": "#815923", "dark": "#cfb077"},
        "warning": {"light": "#af3400", "dark": "#f7803f"},
        "graphite": {"light": "#000000", "dark": "#777777"},
        "graphite-hover": {"light": "#000000", "dark": "#777777"},
        "graphite-pressed": {"light": "#1d2321", "dark": "#777777"},
        "island-hull": {"light": "#000000", "dark": "#000000"},
        "sidebar-selection": {"dark": "#303030"},
        "mark-shadow": {"dark": "#999999"},
        "on-graphite": {"light": "#ffffff", "dark": "#000000"},
        "on-error": {"light": "#ffffff", "dark": "#000000"},
    }
    for name, slots in (overrides or {}).items():
        colors.setdefault(name, {}).update(slots)
    return coverage_fixture(colors)


class ContrastTests(FixtureTests):
    def result(self, overrides=None, edit=None):
        design, tokens = contrast_fixture(overrides)
        if edit:
            edit(tokens["contrastTests"])
        return self.run_fixture(design=design, tokens=tokens)

    def assert_finding(self, result, *parts, status=1):
        self.assertEqual(result.returncode, status, (result.stdout, result.stderr))
        self.assertTrue(any(all(part in line for part in parts) for line in result.stderr.splitlines()),
                        f"no finding with {parts!r} in:\n{result.stderr}")
        self.assertNotIn("slot-mismatch:", result.stderr)

    def assert_no_hard_findings(self, result):
        # Pending owner gates still prevent global acceptance.
        self.assertEqual(result.returncode, 1)
        self.assertEqual([line for line in result.stderr.splitlines() if not line.startswith("checks-pending:")], [])
        self.assertRegex(result.stdout, r"Declared pair measurements: expected=\d+ measured=[1-9]\d* passed=[1-9]\d* failed=0")
        self.assertRegex(result.stdout, r"Color limits: expected=\d+ measured=[1-9]\d* passed=[1-9]\d* failed=0")

    def test_matched_fixture_at_gold_bounds_and_below_chroma_cap(self):
        self.assert_no_hard_findings(self.result({"graphite-pressed": {"light": "#1d2321"}}))

    def test_black_on_white_and_equal_color_pass_inclusive_floors(self):
        def add_groups(groups):
            groups["text_21"] = {"fg": ["ink"], "bg": ["ground"]}
            groups["nontext_1"] = {"fg": ["ground"], "bg": ["ground"]}
        self.assert_no_hard_findings(self.result(edit=add_groups))

    def test_srgb_reference_ratios(self):
        ratio = runpy.run_path(str(CHECKER))["contrast_ratio"]
        self.assertEqual(ratio("#000000", "#ffffff"), 21)
        self.assertEqual(ratio("#923456", "#923456"), 1)
        self.assertAlmostEqual(ratio("#00000a", "#000000"), 1.004382929642445, places=12)

    def test_equal_color_measures_one_to_one(self):
        def add_group(groups):
            groups["nontext_3.00"] = {"fg": ["ground"], "bg": ["ground"]}
        result = self.result(edit=add_group)
        self.assert_finding(result, "contrast-ratio:", "nontext_3.00", "ground on ground", "light",
                            "ratio 1.00:1", "floor 3:1")

    def test_rounded_up_ratio_remains_a_failure(self):
        def add_group(groups):
            groups["nontext_4.69"] = {"fg": ["ink"], "bg": ["rule"]}
        result = self.result({"rule": {"light": "#777777"}}, add_group)
        self.assert_finding(result, "contrast-ratio:", "nontext_4.69", "ink on rule", "light", "floor 4.69:1")
        self.assertRegex(result.stderr, r"ratio 4\.689\d*:1")
        self.assertNotIn("ratio 4.69:1", result.stderr)

    def test_only_dark_hc_fails_with_matched_sources(self):
        result = self.result({"ink": {"darkHC": "#000000"}})
        self.assert_finding(result, "contrast-ratio:", "text_4.5", "ink on ground", "darkHC", "floor 4.5:1")
        findings = [line for line in result.stderr.splitlines() if line.startswith("contrast-ratio:")]
        self.assertTrue(all("darkHC" in line for line in findings), findings)

    def test_neutral_above_chroma_cap_fails_even_when_contrast_passes(self):
        result = self.result({"graphite-pressed": {"lightHC": "#1d2320"}})
        self.assert_finding(result, "neutral-chroma:", "color.graphite-pressed.lightHC", "0.0104", "cap 0.010")
        self.assertNotIn("contrast-ratio:", result.stderr)

    def test_gold_bound_checked_in_both_theme_families(self):
        for slot, color, bound, direction in (
            ("lightHC", "#825923", "#815923", "no lighter"),
            ("dark", "#ceb077", "#cfb077", "no darker"),
        ):
            with self.subTest(slot=slot):
                result = self.result({"gold-ink": {slot: color}})
                self.assert_finding(result, "gold-luminance:", f"color.gold-ink.{slot}", color, bound, direction)

    def test_warning_separation_is_cie76_and_base_only_for_hard_floor(self):
        result = self.result({"warning": {"dark": "#cfb077"}})
        self.assert_finding(result, "warning-separation:", "warning on gold-ink", "dark", "0.00", "floor 40")
        result = self.result({"warning": {"darkHC": "#cfb077"}})
        self.assert_no_hard_findings(result)
        self.assertRegex(result.stdout, r"Advisory: .*warning.*gold-ink.*darkHC.*0\.00")

    def test_cie76_d65_reference(self):
        distance = runpy.run_path(str(CHECKER)).get("delta_e76")
        self.assertTrue(callable(distance), "expected CIE76 math")
        if distance is None:
            return
        self.assertAlmostEqual(distance("#ff0000", "#0000ff"), 176.314, places=3)

    def test_declaration_only_drift(self):
        dial = "dial_hover_step_sidebar_vs_sunken"
        for key, value, path, expected, observed in (
            ("goldTextBounds", {"light": "#825923 or darker", "dark": "#cfb077 or lighter"},
             "goldTextBounds.light", "#815923", "#825923"),
            ("neutralChromaMax", 0.011, "neutralChromaMax", "0.01", "0.011"),
            ("warningVsGoldInkMinDE76", 39, "warningVsGoldInkMinDE76", "40", "39"),
            ("appearances", ["light", "dark", "lightHC"], "appearances", "darkHC", "missing"),
            (dial, {"pair": ["sidebar-selection", "sunken"], "minStep": 1}, f"{dial}.minStep", "1.25", "1"),
        ):
            with self.subTest(key=key):
                result = self.result(edit=lambda groups: groups.update({key: value}))
                self.assert_finding(result, "declaration-drift:", f"contrastTests.{path}", expected, observed)
                self.assertNotIn("contrast-ratio:", result.stderr)

    def test_reordering_appearances_does_not_change_membership(self):
        self.assert_no_hard_findings(self.result(edit=lambda groups: groups["appearances"].reverse()))

    def test_missing_dial_step_declaration_is_not_a_pass(self):
        dial = "dial_hover_step_sidebar_vs_sunken"
        result = self.result(edit=lambda groups: groups.pop(dial))
        self.assert_finding(result, "declaration-drift:", f"contrastTests.{dial}.minStep", "1.25", "missing")

    def test_missing_required_pair_is_still_a_coverage_failure(self):
        result = self.result(edit=lambda groups: groups["text_4.5"]["fg"].remove("success"))
        self.assert_finding(result, "missing-coverage:", "success on ground", "ordinary", "darkHC", "4.5:1")

    def test_invalid_numeric_type_or_range_exits_two(self):
        dial = "dial_hover_step_sidebar_vs_sunken"
        for field, values in (("neutralChromaMax", (True, 1.01)), ("warningVsGoldInkMinDE76", ("40", -1)),
                              (f"{dial}.minStep", (True, 0.99, 21.01))):
            for value in values:
                with self.subTest(field=field, value=value):
                    def edit(groups):
                        target = groups[dial] if field.startswith(dial) else groups
                        target[field.split(".")[-1]] = value
                    self.assert_finding(self.result(edit=edit), "invalid-number:", f"contrastTests.{field}", status=2)


class ContextTests(FixtureTests):
    """Decision-independent D4 checks; O3 bar inventory and verdict are pending."""

    def result(self, overrides=None, edit=None):
        design, tokens = contrast_fixture(overrides)
        if edit:
            edit(tokens)
        result = self.run_fixture(design=design, tokens=tokens)
        self.assertEqual(result.returncode, 1, (result.stdout, result.stderr))
        self.assertNotIn("slot-mismatch:", result.stderr)
        return result

    def finding(self, result, *parts):
        self.assertTrue(any(all(part in line for part in parts) for line in result.stderr.splitlines()),
                        f"no finding with {parts!r} in:\n{result.stderr}")

    def test_fixed_dark_groups_measure_dark_in_both_system_themes(self):
        result = self.result({"ink": {"lightHC": "#000000", "darkHC": "#101010"}})
        for group, fill in (("text_on_island_hull_4.5", "island-hull"),
                            ("dial_hover_ink_on_sidebar_selection_4.5", "sidebar-selection")):
            with self.subTest(group=group):
                rows = [line for line in result.stderr.splitlines() if line.startswith("contrast-ratio:")
                        and group in line and f"ink on {fill}," in line]
                self.assertEqual(len(rows), 2, rows)
                self.finding(result, "contrast-ratio:", group, f"ink on {fill}, lightHC (effective darkHC)",
                             "floor 4.5:1", "ratio")
                self.finding(result, "contrast-ratio:", group, f"ink on {fill}, darkHC", "floor 4.5:1", "ratio")
        self.assertRegex(result.stdout, r"Declared pair measurements: .*incomplete=0 pending=0")

    def test_fixed_dark_opaque_graphic_floor(self):
        result = self.result({"border": {"dark": "#303030", "darkHC": "#ffffff"}})
        for appearance in ("light (effective dark)", "dark"):
            self.finding(result, "contrast-ratio:", "nontext_on_island_hull_3",
                         f"border on island-hull, {appearance}, floor 3:1", "ratio 1.59:1")

    def test_hull_must_be_black_in_every_effective_slot(self):
        for slot, affected in (("dark", ("dark", "darkHC")), ("light", ("light", "lightHC")),
                               ("lightHC", ("lightHC",)), ("darkHC", ("darkHC",))):
            with self.subTest(slot=slot):
                result = self.result({"island-hull": {slot: "#000001"}})
                rows = [line for line in result.stderr.splitlines() if line.startswith("hull-not-black:")]
                self.assertEqual(len(rows), len(affected), rows)
                for appearance in affected:
                    self.finding(result, f"color.island-hull.{appearance}:", "expected opaque #000000",
                                 "observed #000001")

    def test_dial_step_uses_fixed_dark_hc_and_the_pinned_floor(self):
        def weaken(tokens):
            tokens["contrastTests"]["dial_hover_step_sidebar_vs_sunken"]["minStep"] = 1

        result = self.result({"sidebar-selection": {"lightHC": "#ffffff", "darkHC": "#101010"}}, weaken)
        rows = [line for line in result.stderr.splitlines() if line.startswith("dial-step:")]
        self.assertEqual(len(rows), 2, rows)
        for appearance in ("lightHC (effective darkHC)", "darkHC"):
            self.finding(result, "dial-step:", "dial_hover_step_sidebar_vs_sunken",
                         f"sidebar-selection on sunken, {appearance}, floor 1.25:1", "ratio 1.10:1")

    def test_decoy_dial_pair_cannot_hide_the_required_step(self):
        def swap(tokens):
            tokens["contrastTests"]["dial_hover_step_sidebar_vs_sunken"]["pair"] = ["ink", "sunken"]

        result = self.result({"sidebar-selection": {"dark": "#101010"}}, swap)
        self.finding(result, "declaration-drift:", "dial_hover_step_sidebar_vs_sunken.pair",
                     "expected", "sidebar-selection", "observed", "ink")
        self.finding(result, "dial-step:", "sidebar-selection on sunken, light (effective dark)",
                     "floor 1.25:1")

    def test_ribbon_hc_endpoints_use_dark_override_and_same_theme_fallback(self):
        result = self.result({"mark-light": {"darkHC": "#eeeeee"}}, self.add_history)
        rows = [line for line in result.stdout.splitlines() if line.startswith("Ribbon model:")]
        self.assertEqual(len(rows), 8, rows)
        for effective, contrast in (("dark", "4.43"), ("darkHC", "3.94")):
            self.assertTrue(any(f"ghost light: mark-light on island-hull, {effective}, floor 3:1" in row
                                and f"ratio {contrast}:1" in row and "pass" in row for row in rows), rows)
        self.assertTrue(all("token model, not renderer evidence" in row for row in rows), rows)
        self.assertTrue(all("pass" in row for row in rows), rows)
        self.assertTrue(any("ghost shadow: mark-shadow on island-hull, darkHC, floor 1.75:1" in row
                            and "ratio 2.19:1" in row for row in rows), rows)

    @staticmethod
    def add_history(tokens):
        # These historical values deliberately do not match the current opacity or ratio.
        tokens["contrastTests"]["island_ghost_and_processing"] = {
            "bg": ["island-hull"], "renditions": {"ghost45": {"opacity": 0, "stops": {"mark-shadow": 21}}},
        }

    def test_ghost_light_has_its_own_three_to_one_floor(self):
        result = self.result({"mark-light": {"darkHC": "#999999"}}, self.add_history)
        self.assert_ribbon_failure(result, "ghost light", "mark-light", "darkHC", 3)

    def test_ghost_shadow_below_its_floor_fails(self):
        def lower(tokens):
            self.add_history(tokens)
            tokens["island"]["ghostOpacity"] = 0.355

        self.assert_ribbon_failure(self.result(edit=lower), "ghost shadow", "mark-shadow", "dark", 1.75,
                                   both=True)

    def test_processing_light_below_three_fails(self):
        def lower(tokens):
            self.add_history(tokens)
            tokens["island"]["processingRibbonMarkLight"] = 0.30

        self.assert_ribbon_failure(self.result(edit=lower), "processing light", "mark-light", "dark", 3,
                                   both=True)

    def test_processing_shadow_below_three_fails(self):
        def lower(tokens):
            self.add_history(tokens)
            tokens["island"]["processingRibbonMarkShadow"] = 0.45

        self.assert_ribbon_failure(self.result(edit=lower), "processing shadow", "mark-shadow", "dark", 3,
                                   both=True)

    def assert_ribbon_failure(self, result, endpoint, stop, effective, floor, *, both=False):
        rows = [line for line in result.stderr.splitlines() if line.startswith("ribbon-contrast:")]
        self.assertEqual(len(rows), 2 if both else 1, rows)
        self.finding(result, "ribbon-contrast:", "island_ghost_and_processing",
                     f"{endpoint}: {stop} on island-hull, {effective}, floor {floor}:1",
                     "ratio", "token model, not renderer evidence")

    def test_nonblack_dark_hull_does_not_yield_an_over_black_ribbon_verdict(self):
        result = self.result({"island-hull": {"darkHC": "#000001"}}, self.add_history)
        self.assertRegex(result.stdout, r"Ribbon checks: expected=8 measured=4 passed=4 failed=0 incomplete=4")
        self.finding(result, "measurement-incomplete:", "ghost shadow: mark-shadow on island-hull, darkHC",
                     "requires opaque #000000; observed #000001", "token model, not renderer evidence")

    def test_bar_proxy_composites_encoded_channels_before_contrast(self):
        checker = runpy.run_path(str(CHECKER))
        alpha_over = checker.get("alpha_over")
        if not callable(alpha_over):
            self.fail("expected quantized alpha-over")
        for backdrop, expected in (("#000000", "#01027f"), ("#ffffff", "#8081ff"), ("#7d7f80", "#3f41bf")):
            with self.subTest(backdrop=backdrop):
                self.assertEqual(alpha_over("#0103fe", backdrop, 0.5), expected)
                self.assertEqual(alpha_over("#0103fe", backdrop, 0), backdrop)
                self.assertEqual(alpha_over("#0103fe", backdrop, 1), "#0103fe")
        # Decimal 45 * 0.7 is 31.5, even when the binary product lies below it.
        self.assertEqual(alpha_over("#2d2d2d", "#000000", 0.7), "#202020")

    def test_bar_proxy_uses_decoded_backdrops_without_a_label_verdict(self):
        result = self.result({"bar-tint": {"lightHC": "#c0c0c0"}})
        rows = [line for line in result.stdout.splitlines() if line.startswith("Bar proxy arithmetic:")]
        self.assertEqual(len(rows), 12, rows)
        self.assertIn("Bar proxy arithmetic: bar-tint, light, opacity 0.92, backdrop #000000, blended #ebebeb",
                      rows)
        self.assertIn("Bar proxy arithmetic: bar-tint, darkHC, opacity 0.92, backdrop #ffffff, blended #141414",
                      rows)
        self.assertTrue(any("lightHC" in row and "backdrop #7d7f80" in row for row in rows), rows)
        self.assertIn("O3 bar inventory and verdict pending", result.stderr)


class CLITests(unittest.TestCase):
    """Run the documented checker in an isolated, observable fixture tree."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(dir=CHECKER.parent)
        self.addCleanup(temporary.cleanup)
        self.boundary = Path(temporary.name)
        self.repo = self.boundary / "fixture repo"
        self.cwd = self.boundary / "output"
        self.checker = self.repo / "Scripts/design-contrast/check.py"
        self.default_design = self.repo / "DESIGN.md"
        self.default_tokens = self.repo / "Design/System/tokens.json"
        self.override_design = self.cwd / "fixtures/alternate-design.md"
        self.override_tokens = self.cwd / "fixtures/alternate-tokens.json"
        # Keep one known parity finding in every valid invocation, regardless of
        # whether the other checks are pending or eventually pass.
        design = DESIGN.replace('ground: "#EEEEEE"', 'ground: "#EFEFEF"')
        tokens = fixture_tokens()
        alternate_tokens = fixture_tokens()
        alternate_tokens["color"]["ink-2"]["light"] = "#212121"
        for path, data in (
            (self.checker, CHECKER.read_bytes()),
            (self.default_design, design.encode("utf-8")),
            (self.default_tokens, json.dumps(tokens).encode("utf-8")),
            (self.override_design, design.replace('#101010" # not', '#111111" # not').encode("utf-8")),
            (self.override_tokens, json.dumps(alternate_tokens).encode("utf-8")),
            # A mistaken cwd-relative default must fail, not coincidentally pass.
            (self.cwd / "DESIGN.md", b"not front matter\n"),
            (self.cwd / "Design/System/tokens.json", b"not JSON\n"),
        ):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)

    def snapshot(self):
        entries = {}
        for path in sorted(self.boundary.rglob("*")):
            info = path.lstat()
            if stat.S_ISLNK(info.st_mode):
                data = path.readlink()
            elif stat.S_ISREG(info.st_mode):
                data = path.read_bytes()
            else:
                data = None
            entries[path.relative_to(self.boundary)] = (info.st_mode, info.st_mtime_ns, data)
        return entries

    def repeat(self, command, expected_status):
        before = self.snapshot()
        observations = []
        for _ in range(2):
            result = subprocess.run(command, cwd=self.cwd, capture_output=True, timeout=10)
            self.assertEqual(result.returncode, expected_status, (result.stdout, result.stderr))
            self.assertNotIn(b"Traceback", result.stderr)
            self.assertEqual(self.snapshot(), before)
            observations.append((result.returncode, result.stdout, result.stderr))
        self.assertEqual(*observations)
        return observations[0][1:]

    def test_readme_examples_resolve_defaults_and_independent_overrides(self):
        readme = CHECKER.with_name("README.md")
        self.assertTrue(readme.is_file(), "the checker needs runnable README examples")
        command_prefix = ["/usr/bin/python3", "-I", "-S", "$HALO_REPO/Scripts/design-contrast/check.py"]
        design_flag = ("--design", "fixtures/alternate-design.md")
        tokens_flag = ("--tokens", "fixtures/alternate-tokens.json")
        cases = {
            (): (self.default_design, self.default_tokens, False, False),
            design_flag: (self.override_design, self.default_tokens, True, False),
            tokens_flag: (self.default_design, self.override_tokens, False, True),
            design_flag + tokens_flag: (self.override_design, self.override_tokens, True, True),
        }
        seen = []
        for line in readme.read_text(encoding="utf-8").splitlines():
            if not line.startswith("/usr/bin/python3 "):
                continue
            with self.subTest(example=line):
                words = shlex.split(line)
                self.assertEqual(words[:4], command_prefix)
                args = tuple(words[4:])
                self.assertIn(args, cases)
                seen.append(args)
                design, tokens, changed_design, changed_tokens = cases[args]
                stdout, stderr = self.repeat([*words[:3], str(self.checker), *args], 1)
                # The checker prints supplied relative paths as supplied.
                design = design.relative_to(self.cwd) if changed_design else design
                tokens = tokens.relative_to(self.cwd) if changed_tokens else tokens
                self.assertIn(f"slot-mismatch: {tokens}:color.ground.light".encode(), stderr)
                self.assertIn(f"expected {design}:colors.ground=#efefef; observed #eeeeee".encode(), stderr)
                self.assertEqual(b"colors.ink=#111111; observed #101010" in stderr, changed_design)
                self.assertEqual(b"colors.ink-2=#202020; observed #212121" in stderr, changed_tokens)
                self.assertIn(b"Slot parity: ", stdout)
                self.assertNotIn(b"invalid-", stderr)
        self.assertCountEqual(seen, cases.keys())

    def test_invalid_input_is_repeatable_and_preserves_the_fixture(self):
        stdout, stderr = self.repeat(
            ["/usr/bin/python3", "-I", "-S", str(self.checker), "--tokens", "Design/System/tokens.json"], 2,
        )
        self.assertNotIn(b"Slot parity: ", stdout)
        self.assertIn(b"Design/System/tokens.json:", stderr)
        self.assertIn(b"invalid-json:", stderr)


class LiveEvidenceTests(FixtureTests):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        directory = Path(temporary.name)
        self.packet = directory / "packet"
        self.repo = directory / "fixture repo"
        self.checker = self.repo / "Scripts/design-contrast/check.py"
        self.harness = self.checker.with_name("test_check.py")
        self.checker.parent.mkdir(parents=True)
        for path in (CHECKER, Path(__file__).resolve(), CHECKER.with_name("live_evidence.py")):
            shutil.copyfile(path, self.checker.with_name(path.name))
        self.design = self.repo / "DESIGN.md"
        self.tokens = self.repo / "Design/System/tokens.json"
        self.tokens.parent.mkdir(parents=True)
        self.design.write_text(DESIGN, encoding="utf-8")
        self.tokens.write_text(json.dumps(fixture_tokens()), encoding="utf-8")
        self.git("init", "--quiet")
        self.git("add", "--", "DESIGN.md", "Design/System/tokens.json")
        self.revision = self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                                 "-c", "commit.gpgsign=false", "commit-tree", self.git("write-tree"),
                                 "-m", "fixture")

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, capture_output=True,
                              text=True, check=True, timeout=15).stdout.strip()

    def mode(self, flag, path_flag, revision=None):
        return subprocess.run(
            ["/usr/bin/python3", "-I", "-S", str(self.harness), flag,
             "--revision", revision or self.revision, path_flag, str(self.packet)],
            cwd=self.packet.parent, capture_output=True, text=True, timeout=30,
        )

    def capture(self):
        result = self.mode("--capture-live", "--output")
        self.assertEqual(result.returncode, 1, (result.stdout, result.stderr))
        self.assertIn("not accepted", result.stdout)
        return result

    def test_capture_preserves_pinned_inputs_identity_and_direct_checker_result(self):
        self.capture()
        direct = subprocess.run(["/usr/bin/python3", "-I", "-S", str(self.checker)],
                                cwd=self.repo, capture_output=True, timeout=15)
        record = json.loads((self.packet / "record.json").read_text(encoding="utf-8"))
        self.assertEqual(record["revision"], self.revision)
        self.assertEqual(set(record["inputs"]), {"DESIGN.md", "Design/System/tokens.json"})
        self.assertEqual(record["checker_status"], direct.returncode)
        self.assertEqual((self.packet / "stdout.txt").read_bytes(), direct.stdout)
        self.assertEqual((self.packet / "stderr.txt").read_bytes(), direct.stderr)

    def test_readback_distinguishes_reproduced_findings_from_acceptance(self):
        self.capture()
        result = self.mode("--verify-live", "--packet")
        self.assertEqual(result.returncode, 1, (result.stdout, result.stderr))
        self.assertIn("Readback matched; not accepted", result.stdout)

    def test_readback_rejects_omitted_inventory_and_changed_report(self):
        self.capture()
        report = self.packet / "stdout.txt"
        original = report.read_bytes()
        for change, expected in (
            (b"\n".join(line for line in original.split(b"\n") if not line.startswith(b"Ribbon checks:")),
             "Ribbon checks"),
            (original.replace(b"Ribbon checks: expected=8", b"Ribbon checks: expected=7"),
             "Ribbon checks inventory does not reconcile"),
            (original.replace(b"no hard floor", b"changed advisory"), "stdout.txt differs"),
        ):
            with self.subTest(expected=expected):
                self.assertNotEqual(change, original)
                report.write_bytes(change)
                result = self.mode("--verify-live", "--packet")
                self.assertEqual(result.returncode, 2, (result.stdout, result.stderr))
                self.assertIn(expected, result.stderr)

    def test_capture_rejects_local_input_drift(self):
        self.design.write_text(DESIGN + "extra prose\n", encoding="utf-8")
        result = self.mode("--capture-live", "--output")
        self.assertEqual(result.returncode, 2, (result.stdout, result.stderr))
        self.assertIn("input revision", result.stderr)
        self.assertFalse(self.packet.exists())

    def test_capture_preserves_crashes_as_rejected_evidence(self):
        self.checker.write_text('raise RuntimeError("fixture crash")\n', encoding="utf-8")
        result = self.mode("--capture-live", "--output")
        self.assertEqual(result.returncode, 2, (result.stdout, result.stderr))
        self.assertIn("traceback", result.stderr)
        self.assertIn(b"RuntimeError: fixture crash", (self.packet / "stderr.txt").read_bytes())

    def test_capture_preserves_exit_two_as_rejected_evidence(self):
        self.checker.write_text('import sys\nsys.exit(2)\n', encoding="utf-8")
        result = self.mode("--capture-live", "--output")
        self.assertEqual(result.returncode, 2, (result.stdout, result.stderr))
        self.assertIn("checker exit 2", result.stderr)
        record = json.loads((self.packet / "record.json").read_text(encoding="utf-8"))
        self.assertEqual(record["checker_status"], 2)


class PacketBoundaryTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.repo = Path(temporary.name)
        self.git("init", "--quiet")
        (self.repo / "shared.txt").write_text("baseline\n", encoding="utf-8")
        self.git("add", "--", "shared.txt")
        self.base = self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                             "-c", "commit.gpgsign=false", "commit-tree", self.git("write-tree"),
                             "-m", "baseline")
        self.git("update-ref", "--no-deref", "HEAD", self.base)
        self.harness = self.repo / "Scripts/design-contrast/test_check.py"
        self.harness.parent.mkdir(parents=True)
        for path in (Path(__file__).resolve(), CHECKER.with_name("live_evidence.py")):
            shutil.copyfile(path, self.harness.with_name(path.name))

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, capture_output=True,
                              text=True, check=True, timeout=15).stdout.strip()

    def verify(self):
        return subprocess.run(["/usr/bin/python3", "-I", "-S", str(self.harness),
                               "--verify-boundary", "--revision", self.base],
                              cwd=self.repo.parent, capture_output=True, text=True, timeout=30)

    def test_allows_only_tool_and_change_paths(self):
        change = self.repo / "openspec/changes/add-design-contrast-check"
        change.mkdir(parents=True)
        (change / "tasks.md").touch()
        self.git("add", "--", str(change.relative_to(self.repo)))
        result = self.verify()
        self.assertEqual(result.returncode, 0, (result.stdout, result.stderr))
        self.assertIn("Packet paths confined to the allowlist", result.stdout)

    def test_rejects_untracked_path_with_lookalike_prefix(self):
        lookalike = self.repo / "Scripts/design-contrast-extra"
        lookalike.mkdir()
        (lookalike / "untracked file.txt").touch()
        result = self.verify()
        self.assertEqual(result.returncode, 2, (result.stdout, result.stderr))
        self.assertIn("status path outside allowlist: 'Scripts/design-contrast-extra/untracked file.txt'",
                      result.stderr)

    def test_rejects_committed_change_even_when_no_extra_path_in_status(self):
        (self.repo / "shared.txt").write_text("changed\n", encoding="utf-8")
        self.git("add", "--", "shared.txt")
        commit = self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                          "-c", "commit.gpgsign=false", "commit-tree", self.git("write-tree"),
                          "-p", self.base, "-m", "outside packet")
        self.git("update-ref", "--no-deref", "HEAD", commit)
        result = self.verify()
        self.assertEqual(result.returncode, 2, (result.stdout, result.stderr))
        self.assertIn("diff path outside allowlist: 'shared.txt'", result.stderr)


if __name__ == "__main__":
    if {"--capture-live", "--verify-live", "--verify-boundary"} & set(sys.argv[1:]):
        evidence_main = runpy.run_path(str(CHECKER.with_name("live_evidence.py")))["main"]
        sys.exit(evidence_main(sys.argv[1:]))
    unittest.main()
