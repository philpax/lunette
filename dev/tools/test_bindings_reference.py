"""Checks the bindings reference tool: how a check names the first difference between two trees, how a run fails, and
how a write replaces the reference. The run's tests substitute subprocess.run, so they start no lunette.
"""

import contextlib
import importlib.util
import io
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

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


class DecodeTests(unittest.TestCase):
    def test_bytes_are_decoded_and_invalid_bytes_replaced(self):
        self.assertEqual(reference.decode(b"stalled\n\xff"), "stalled\n\ufffd")

    def test_text_is_answered_as_it_is(self):
        self.assertEqual(reference.decode("stalled\n"), "stalled\n")

    def test_no_output_is_empty(self):
        self.assertEqual(reference.decode(None), "")


class ExcerptTests(unittest.TestCase):
    def test_short_text_is_answered_whole(self):
        text = "".join(f"line {number}\n" for number in range(reference.EXCERPT_HEAD + reference.EXCERPT_TAIL))
        self.assertEqual(reference.excerpt(text), text)
        self.assertEqual(reference.excerpt(""), "")

    def test_long_text_keeps_its_first_and_last_lines(self):
        count = reference.EXCERPT_HEAD + reference.EXCERPT_TAIL + 7
        lines = [f"line {number}\n" for number in range(count)]
        self.assertEqual(
            reference.excerpt("".join(lines)),
            "".join(
                [*lines[: reference.EXCERPT_HEAD], "[7 lines omitted]\n", *lines[count - reference.EXCERPT_TAIL :]]
            ),
        )

    def test_a_last_line_without_a_newline_is_kept(self):
        count = reference.EXCERPT_HEAD + reference.EXCERPT_TAIL + 1
        lines = [f"line {number}\n" for number in range(count - 1)] + ["quit"]
        tail = "".join(lines[count - reference.EXCERPT_TAIL :])
        self.assertTrue(reference.excerpt("".join(lines)).endswith("[1 line omitted]\n" + tail))


class RunTests(unittest.TestCase):
    """Runs `run` against a fake subprocess.run that records each call and answers what the case sets."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="lunette-bindings-test-")
        self.addCleanup(directory.cleanup)
        self.temporary = Path(directory.name)
        self.calls = []
        self.answer = lambda environment: subprocess.CompletedProcess([], 0, "", "")
        patcher = mock.patch.object(reference.subprocess, "run", self.fake_run)
        patcher.start()
        self.addCleanup(patcher.stop)

    def fake_run(self, command, **options):
        self.calls.append((command, options))
        return self.answer(options["env"])

    def run_error(self):
        with self.assertRaises(reference.RunError) as raised:
            reference.run(Path("/opt/lunette"), self.temporary)
        return str(raised.exception)

    def test_a_timeout_reports_its_stderr_as_text(self):
        def answer(environment):
            raise subprocess.TimeoutExpired(["lunette"], reference.TIMEOUT, output=b"", stderr=b"waiting for menu\n")

        self.answer = answer
        message = self.run_error()
        self.assertEqual(
            message, f"the run did not quit within {reference.TIMEOUT} seconds; stderr was:\nwaiting for menu\n"
        )

    def test_a_timeout_without_stderr_reports_an_empty_stderr(self):
        def answer(environment):
            raise subprocess.TimeoutExpired(["lunette"], reference.TIMEOUT)

        self.answer = answer
        self.assertTrue(self.run_error().endswith("stderr was:\n"))

    def test_a_nonzero_exit_reports_the_status_and_stderr(self):
        self.answer = lambda environment: subprocess.CompletedProcess([], 1, "", "bindings reference: deadline\n")
        self.assertEqual(self.run_error(), "the run exited 1; stderr was:\nbindings reference: deadline\n")

    def test_a_long_stderr_is_quoted_as_an_excerpt(self):
        flood = "".join(f"update error {number}\n" for number in range(1000))
        self.answer = lambda environment: subprocess.CompletedProcess(
            [], 1, "", "plugin failed\n" + flood + "bindings reference: deadline\n"
        )
        message = self.run_error()
        self.assertTrue(message.startswith("the run exited 1; stderr was:\nplugin failed\n"), message[:80])
        self.assertTrue(message.endswith("bindings reference: deadline\n"))
        self.assertIn("lines omitted]\n", message)
        self.assertLess(message.count("\n"), reference.EXCERPT_HEAD + reference.EXCERPT_TAIL + 3)

    def test_a_timeout_quotes_an_excerpt_of_its_stderr(self):
        flood = "".join(f"update error {number}\n" for number in range(1000)).encode()

        def answer(environment):
            raise subprocess.TimeoutExpired(["lunette"], reference.TIMEOUT, stderr=flood)

        self.answer = answer
        self.assertIn("lines omitted]\n", self.run_error())

    def test_a_binary_that_cannot_run_is_reported(self):
        def answer(environment):
            raise FileNotFoundError(2, "No such file or directory")

        self.answer = answer
        self.assertTrue(self.run_error().startswith("/opt/lunette could not be run: "))

    def test_an_exit_without_an_index_fails(self):
        self.assertIn("the run exited 0 but wrote no index", self.run_error())

    def test_a_run_that_writes_the_index_answers_its_directory(self):
        def answer(environment):
            output = Path(environment["XDG_DATA_HOME"]) / reference.OUTPUT
            output.mkdir(parents=True)
            (output / "README.md").write_text("# Bindings\n", encoding="utf-8")
            return subprocess.CompletedProcess([], 0, "", "")

        self.answer = answer
        output = reference.run(Path("/opt/lunette"), self.temporary)
        self.assertEqual(output, self.temporary / "data" / reference.OUTPUT)
        [(command, options)] = self.calls
        configuration = self.temporary / "configuration"
        self.assertEqual(command, ["/opt/lunette", "--config-path", str(configuration)])
        self.assertTrue((configuration / "shipped-conf.luau").is_file())
        self.assertFalse((configuration / "tests").exists())
        self.assertEqual(options["timeout"], reference.TIMEOUT)

    def test_the_run_inherits_only_the_allowlisted_variables(self):
        caller = {
            "PATH": "/usr/bin",
            "LD_LIBRARY_PATH": "/opt/lib",
            "HOME": "/home/someone",
            "DISPLAY": ":0",
            "WAYLAND_DISPLAY": "wayland-0",
            "LANG": "de_DE.UTF-8",
            "XKB_DEFAULT_LAYOUT": "de",
            "XDG_CONFIG_DIRS": "/etc/elsewhere",
            "XDG_DATA_HOME": "/home/someone/.local/share",
            "LUNETTE_CONTROL": "/run/user/1000/lunette.sock",
            "LUNETTE_CONFIG_PATH": "/home/someone/lunette",
        }
        with mock.patch.dict(os.environ, caller, clear=True):
            self.run_error()
        [(_, options)] = self.calls
        self.assertEqual(
            options["env"],
            {
                "PATH": "/usr/bin",
                "LD_LIBRARY_PATH": "/opt/lib",
                "XDG_DATA_HOME": str(self.temporary / "data"),
                "XDG_RUNTIME_DIR": str(self.temporary / "runtime"),
                "XDG_STATE_HOME": str(self.temporary / "state"),
                "XDG_CONFIG_HOME": str(self.temporary / "config"),
                "LUNETTE_STDLIB_PATH": str(reference.ROOT / "lua"),
            },
        )

    def test_an_allowlisted_variable_the_caller_lacks_is_left_out(self):
        with mock.patch.dict(os.environ, {"PATH": "/usr/bin"}, clear=True):
            self.run_error()
        [(_, options)] = self.calls
        self.assertNotIn("LD_LIBRARY_PATH", options["env"])


class ReplaceTreeTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="lunette-bindings-test-")
        self.addCleanup(directory.cleanup)
        self.temporary = Path(directory.name)
        self.generated = self.temporary / "generated"
        self.parent = self.temporary / "docs"
        self.destination = self.parent / "bindings"
        write_files(self.generated, {"README.md": "new index\n", "desktop/grab.md": "new grab\n"})
        self.parent.mkdir()

    def test_a_missing_destination_is_created(self):
        reference.replace_tree(self.generated, self.destination)
        self.assertEqual(reference.read_tree(self.destination), reference.read_tree(self.generated))
        self.assertEqual(os.listdir(self.parent), ["bindings"])

    def test_an_existing_tree_is_replaced_entirely(self):
        write_files(self.destination, {"README.md": "old index\n", "laser.md": "removed entry\n"})
        reference.replace_tree(self.generated, self.destination)
        self.assertEqual(reference.read_tree(self.destination), reference.read_tree(self.generated))
        self.assertEqual(os.listdir(self.parent), ["bindings"])

    def test_a_failed_copy_leaves_the_old_tree_and_no_staging(self):
        old = {"README.md": "old index\n", "laser.md": "old laser\n"}
        write_files(self.destination, old)

        def partial_copy(source, destination, **options):
            write_files(Path(destination), {"README.md": "partial\n"})
            raise shutil.Error([(str(source), str(destination), "No space left on device")])

        with mock.patch.object(reference.shutil, "copytree", partial_copy):
            with self.assertRaises(OSError):
                reference.replace_tree(self.generated, self.destination)
        self.assertEqual(reference.read_tree(self.destination), old)
        self.assertEqual(os.listdir(self.parent), ["bindings"])

    def test_a_failed_rename_into_place_restores_the_old_tree(self):
        old = {"README.md": "old index\n"}
        write_files(self.destination, old)
        rename = Path.rename

        def failing_rename(path, target):
            if path.name == "copy" and Path(target) == self.destination:
                raise PermissionError(13, "Permission denied")
            return rename(path, target)

        with mock.patch.object(reference.Path, "rename", failing_rename):
            with self.assertRaises(PermissionError):
                reference.replace_tree(self.generated, self.destination)
        self.assertEqual(reference.read_tree(self.destination), old)
        self.assertEqual(os.listdir(self.parent), ["bindings"])


class MainTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="lunette-bindings-test-")
        self.addCleanup(directory.cleanup)
        self.temporary = Path(directory.name)
        self.destination = self.temporary / "bindings"

    def main(self, *arguments):
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            status = reference.main([*arguments, str(self.destination), "--lunette", "/opt/lunette"])
        return status, stderr.getvalue()

    def test_a_failed_run_reports_and_writes_nothing(self):
        def failing_run(lunette, temporary):
            raise reference.RunError("the run exited 1; stderr was:\nboom")

        with mock.patch.object(reference, "run", failing_run):
            status, stderr = self.main("write")
        self.assertEqual(status, 1)
        self.assertEqual(stderr, "bindings reference: the run exited 1; stderr was:\nboom\n")
        self.assertFalse(self.destination.exists())

    def test_a_failed_write_reports_and_keeps_the_old_tree(self):
        old = {"README.md": "old index\n"}
        write_files(self.destination, old)

        def generating_run(lunette, temporary):
            output = temporary / "output"
            write_files(output, {"README.md": "new index\n"})
            return output

        def failing_copy(source, destination, **options):
            raise OSError(28, "No space left on device")

        with mock.patch.object(reference, "run", generating_run):
            with mock.patch.object(reference.shutil, "copytree", failing_copy):
                status, stderr = self.main("write")
        self.assertEqual(status, 1)
        self.assertTrue(stderr.startswith(f"bindings reference: {self.destination} could not be replaced: "), stderr)
        self.assertEqual(reference.read_tree(self.destination), old)


def write_files(directory, files):
    for name, contents in files.items():
        path = directory / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents, encoding="utf-8")


if __name__ == "__main__":
    unittest.main()
