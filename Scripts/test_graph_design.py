"""Check that Graph's documented dock agrees with its machine-readable tokens."""

import json
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]


class GraphDesignTests(unittest.TestCase):
    def test_time_strip_is_a_sunken_dock_with_graphite_controls(self):
        tokens = json.loads((ROOT / "Design/System/tokens.json").read_text())
        dock = tokens["graph"].get("timeStrip")
        self.assertEqual(dock, {"height": 64, "fill": "sunken", "controls": "graphite"})

        front_matter = (ROOT / "DESIGN.md").read_text().split("---", 2)[1]
        components = dict(re.findall(r"^  ([\w-]+):\n((?:    .+\n)+)", front_matter, re.M))
        expected = {
            "graph-time-strip": {
                "backgroundColor": f'"{{colors.{dock["fill"]}}}"',
                "height": f'{dock["height"]}px',
            },
            "graph-time-strip-brush": {
                "backgroundColor": f'"{{colors.{dock["controls"]}}}"',
            },
        }
        for name, properties in expected.items():
            with self.subTest(component=name):
                self.assertIn(name, components)
                self.assertEqual(
                    dict(line.strip().split(": ", 1) for line in components[name].splitlines()),
                    properties,
                )


if __name__ == "__main__":
    unittest.main()
