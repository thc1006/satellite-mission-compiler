"""scripts/record_offline_checks.sh on a scratch repository with skipped and xfailed tests.

They skip by mark, by pytest.skip, by xfail and at collection, one in a directory with a dot
and one with a reason on two lines.

uv, opa, argo, make and kubectl are stubs. The stub uv's environment runs this interpreter, so
the pytest run and the junit XML the script reads are real.
"""

import os
import shutil
import subprocess
import sys
import textwrap
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "record_offline_checks.sh"
TESTS = {
    "test_a.py": """
        import pytest

        def test_runs():
            pass

        @pytest.mark.skip(reason="no cluster")
        def test_plain():
            pass

        class TestGroup:
            @pytest.mark.parametrize("n", [1.5])
            def test_param(self, n):
                pytest.skip(f"n is {n}")

        @pytest.mark.xfail(reason="known")
        def test_xf():
            assert False
    """,
    "test_b.py": """
        import pytest

        pytest.skip("module skipped", allow_module_level=True)
    """,
    "pkg.v2/test_c.py": """
        import pytest

        @pytest.mark.skip(reason="line one\\nline two")
        def test_two_lines():
            pass
    """,
}
SKIPPED = [
    "  skipped: tests/pkg.v2/test_c.py::test_two_lines (line one line two)",
    "  skipped: tests/test_a.py::TestGroup::test_param[1.5] (n is 1.5)",
    "  skipped: tests/test_a.py::test_plain (no cluster)",
    "  skipped: tests/test_a.py::test_xf (xfail: known)",
    "  skipped: tests/test_b.py (module skipped)",
]


def test_each_skipped_test_is_named_with_its_reason(tmp_path):
    here = tmp_path / "repo"
    (here / "scripts").mkdir(parents=True)
    shutil.copy(SCRIPT, here / "scripts")
    (here / "tests").mkdir()
    for name, body in TESTS.items():
        (here / "tests" / name).parent.mkdir(exist_ok=True)
        (here / "tests" / name).write_text(textwrap.dedent(body), encoding="utf-8")

    venv_python = f'#!/bin/sh\\nexec "{sys.executable}" "$@"\\n'
    tools = {
        "uv": f"""case "$1" in
  python) echo "{sys.executable}" ;;
  sync) mkdir -p "$UV_PROJECT_ENVIRONMENT/bin"
        printf '{venv_python}' >"$UV_PROJECT_ENVIRONMENT/bin/python"
        chmod +x "$UV_PROJECT_ENVIRONMENT/bin/python" ;;
  *) echo "uv 0.0.0" ;;
esac""",
        "opa": "exit 1",
        "argo": "exit 1",
        "make": "exit 0",
        "kubectl": "exit 1",
    }
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name, body in tools.items():
        (bin_dir / name).write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
        (bin_dir / name).chmod(0o755)
    env = {
        "PATH": f"{bin_dir}{os.pathsep}/usr/bin{os.pathsep}/bin",
        "HOME": str(tmp_path),
        "TMPDIR": str(tmp_path),
        "GIT_CEILING_DIRECTORIES": str(tmp_path),
        "KUBECONFIG": "/nonexistent/kubeconfig",
        "PYTHON_BIN": sys.executable,
        "PYTHONS": "%d.%d" % sys.version_info[:2],
    }
    result = subprocess.run(  # noqa: S603
        ["bash", str(here / "scripts" / SCRIPT.name)],
        capture_output=True, text=True, timeout=120, env=env,
    )
    out = result.stdout

    # One listing per umask, each just before that run's verdict.
    assert [line for line in out.splitlines() if line.startswith("  skipped: ")] == SKIPPED * 2, out
    lines = out.splitlines()
    verdicts = [line for line in lines if ": pytest exit " in line]
    assert len(verdicts) == 2, out
    for verdict in verdicts:
        assert verdict.startswith("PASS: ") and "1 passed, 5 skipped" in verdict, verdict
        at = lines.index(verdict)
        assert lines[at - len(SKIPPED) : at] == SKIPPED, out
