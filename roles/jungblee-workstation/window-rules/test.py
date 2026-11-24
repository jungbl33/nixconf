"""Check matching semantics and reject unreviewed upstream schema changes."""

import unittest

import kdl
from lark.exceptions import UnexpectedInput

from convert import convert


class ConversionTests(unittest.TestCase):
    def test_conditions_stay_paired_and_unmodified(self):
        result = kdl.parse(
            convert(r"""
                [
                    // Regex case and anchors belong to the upstream data.
                    (appid: "Steam", titles: ["Guard", "^Login$",]),
                    (titles: ["wl-clipboard"], appid: ""),
                    (appid: "^org\\.example$", titles: ["quoted \"name\"", "한글"]),
                ]
            """)
        )
        self.assertEqual(len(result.nodes), 1)
        rule = result.nodes[0]
        self.assertEqual(rule.name, "window-rule")
        matches = [node for node in rule.nodes if node.name == "match"]
        floating = [node for node in rule.nodes if node.name == "open-floating"]
        self.assertEqual(len(rule.nodes), len(matches) + len(floating))
        self.assertCountEqual(
            [dict(node.props) for node in matches],
            [
                {"app-id": "Steam", "title": "Guard"},
                {"app-id": "Steam", "title": "^Login$"},
                {"app-id": "", "title": "wl-clipboard"},
                {"app-id": r"^org\.example$", "title": 'quoted "name"'},
                {"app-id": r"^org\.example$", "title": "한글"},
            ],
        )
        self.assertEqual([node.args for node in floating], [[True]])

    def test_schema_changes_are_not_silently_ignored(self):
        invalid = [
            "[]",
            '[(appid: "app", titles: [])]',
            '[(appid: "app")]',
            '[(appid: "app", appid: "other", titles: ["title"])]',
            '[(appid: "app", titles: ["title"], enabled: false)]',
            '[(appid: 42, titles: ["title"])]',
            '[(appid: "app", titles: ["title"])] trailing',
        ]
        for text in invalid:
            with (
                self.subTest(text=text),
                self.assertRaises((ValueError, UnexpectedInput)),
            ):
                convert(text)


if __name__ == "__main__":
    unittest.main()
