"""Checks how the bindings reference check names the first difference between two trees."""

import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location("bindings_reference", Path(__file__).parent / "bindings_reference.py")
assert SPEC and SPEC.loader
reference = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(reference)


class FirstDifferenceTests(unittest.TestCase):
    def test_equal_trees_have_no_difference(self):
        tree = {"README.md": "# Bindings\n", "desktop/grab.md": "# desktop/grab\n"}
        self.assertIsNone(reference.first_difference(tree, dict(tree)))
        self.assertIsNone(reference.first_difference({}, {}))

    def test_a_file_only_checked_in_is_named(self):
        difference = reference.first_difference({"a.md": "x\n", "b.md": "y\n"}, {"b.md": "y\n"})
        self.assertEqual(difference, "a.md is checked in but not generated")

    def test_a_file_only_generated_is_named(self):
        difference = reference.first_difference({"b.md": "y\n"}, {"a.md": "x\n", "b.md": "y\n"})
        self.assertEqual(difference, "a.md is generated but not checked in")

    def test_the_first_differing_file_in_path_order_is_named(self):
        expected = {"a.md": "same\n", "b/c.md": "one\n", "d.md": "two\n"}
        actual = {"a.md": "same\n", "b/c.md": "uno\n", "d.md": "dos\n"}
        difference = reference.first_difference(expected, actual)
        self.assertTrue(difference.startswith("b/c.md:1 differs"), difference)

    def test_the_first_differing_line_is_named_with_both_lines(self):
        expected = {"a.md": "one\ntwo\nthree\n"}
        actual = {"a.md": "one\n2\nthree\n"}
        difference = reference.first_difference(expected, actual)
        self.assertEqual(
            difference,
            "a.md:2 differs from the generated reference\n  checked in: 'two\\n'\n  generated:  '2\\n'",
        )

    def test_a_shorter_file_differs_at_its_end(self):
        difference = reference.first_difference({"a.md": "one\n"}, {"a.md": "one\ntwo\n"})
        self.assertIn("a.md:2 differs", difference)
        self.assertIn("checked in: the end of the file", difference)

    def test_a_missing_final_newline_is_a_difference(self):
        difference = reference.first_difference({"a.md": "one"}, {"a.md": "one\n"})
        self.assertIn("a.md:1 differs", difference)

    def test_carriage_returns_are_compared_exactly(self):
        difference = reference.first_difference({"a.md": "one\r\n"}, {"a.md": "one\n"})
        self.assertIn("a.md:1 differs", difference)


if __name__ == "__main__":
    unittest.main()
