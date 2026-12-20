#!/usr/bin/env python3
"""Generates the bindings reference from a headless lunette run, or checks a checked-in reference against one.

The run's configuration is the development plugin dev/plugins/bindings-reference with the shipped conf.luau copied
beside it. The run writes the reference into its save directory under a temporary XDG_DATA_HOME and quits.
docs/development/build-and-development.md#bindings-reference describes the generation.
"""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PLUGIN = ROOT / "dev" / "plugins" / "bindings-reference"
SHIPPED_CONF = ROOT / "etc" / "xdg" / "lunette" / "conf.luau"
# The identity that the plugin's conf.luau sets, and the directory of its save directory that the plugin writes.
OUTPUT = Path("LOVR") / "lunette-bindings-reference" / "bindings-reference"
# A run boots in about a second. The bound applies only to a run that never quits.
TIMEOUT = 120


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("write", "check"))
    parser.add_argument("reference", type=Path, help="the checked-in reference directory")
    parser.add_argument("--lunette", type=Path, required=True, help="the lunette binary to run")
    arguments = parser.parse_args(argv)

    with tempfile.TemporaryDirectory(prefix="lunette-bindings-") as temporary:
        try:
            generated = run(arguments.lunette, Path(temporary))
        except RunError as error:
            print(f"bindings reference: {error}", file=sys.stderr)
            return 1
        if arguments.mode == "write":
            if arguments.reference.exists():
                shutil.rmtree(arguments.reference)
            shutil.copytree(generated, arguments.reference)
            return 0
        difference = first_difference(read_tree(arguments.reference), read_tree(generated))
        if difference:
            print(f"bindings reference: {arguments.reference}/{difference}; run make bindings", file=sys.stderr)
            return 1
        return 0


class RunError(Exception):
    pass


def run(lunette, temporary):
    """Runs lunette on the reference configuration and answers the directory it wrote the reference to."""
    configuration = temporary / "configuration"
    shutil.copytree(PLUGIN, configuration, ignore=shutil.ignore_patterns("tests"))
    shutil.copyfile(SHIPPED_CONF, configuration / "shipped-conf.luau")
    data = temporary / "data"
    runtime = temporary / "runtime"
    for directory in (data, runtime, temporary / "state", temporary / "config"):
        directory.mkdir()
    # lunette verifies the mode that the XDG specification requires of the runtime directory.
    runtime.chmod(0o700)

    environment = {
        key: value
        for key, value in os.environ.items()
        if key not in ("HOME", "DISPLAY", "WAYLAND_DISPLAY", "LUNETTE_CONFIG_PATH")
    }
    environment.update(
        XDG_DATA_HOME=str(data),
        XDG_RUNTIME_DIR=str(runtime),
        XDG_STATE_HOME=str(temporary / "state"),
        XDG_CONFIG_HOME=str(temporary / "config"),
        LUNETTE_STDLIB_PATH=str(ROOT / "lua"),
    )
    command = [str(lunette), "--config-path", str(configuration)]
    try:
        completed = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired as error:
        raise RunError(f"the run did not quit within {TIMEOUT} seconds; stderr was:\n{error.stderr or ''}") from error
    except OSError as error:
        raise RunError(f"{lunette} could not be run: {error}") from error
    if completed.returncode != 0:
        raise RunError(f"the run exited {completed.returncode}; stderr was:\n{completed.stderr}")
    output = data / OUTPUT
    if not (output / "README.md").is_file():
        raise RunError(f"the run exited 0 but wrote no index to {OUTPUT}; stderr was:\n{completed.stderr}")
    return output


def read_tree(directory):
    """Answers each file below the directory by its relative path, with `/` between components."""
    if not directory.is_dir():
        return {}
    return {
        path.relative_to(directory).as_posix(): path.read_text(encoding="utf-8", newline="")
        for path in directory.rglob("*")
        if path.is_file()
    }


def first_difference(expected, actual):
    """Names the first file, in path order, that differs between two trees, and the first line where it differs."""
    for path in sorted(expected.keys() | actual.keys()):
        if path not in actual:
            return f"{path} is checked in but not generated"
        if path not in expected:
            return f"{path} is generated but not checked in"
        if expected[path] == actual[path]:
            continue
        expected_lines = expected[path].splitlines(keepends=True)
        actual_lines = actual[path].splitlines(keepends=True)
        for number in range(max(len(expected_lines), len(actual_lines))):
            checked_in = expected_lines[number] if number < len(expected_lines) else None
            generated = actual_lines[number] if number < len(actual_lines) else None
            if checked_in != generated:
                return (
                    f"{path}:{number + 1} differs from the generated reference\n"
                    f"  checked in: {describe(checked_in)}\n"
                    f"  generated:  {describe(generated)}"
                )
    return None


def describe(line):
    return "the end of the file" if line is None else repr(line)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
