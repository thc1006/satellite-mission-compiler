"""scripts/kueue_demo_apply.sh writes to the cluster, so it must refuse arguments."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

_REPO_ROOT = Path(__file__).resolve().parent.parent


@pytest.mark.parametrize("arg", ["--help", "-h", "extra"])
def test_kueue_demo_apply_refuses_arguments(tmp_path, arg):
    """An argument stops the script before kubectl runs, so --help applies nothing."""
    calls = tmp_path / "kubectl-calls"
    stub = tmp_path / "kubectl"
    stub.write_text(f'#!/bin/sh\necho "$@" >> "{calls}"\nexit 1\n', encoding="utf-8")
    stub.chmod(0o755)
    env = {**os.environ, "PATH": f"{tmp_path}{os.pathsep}{os.environ['PATH']}"}
    proc = subprocess.run(
        ["bash", "scripts/kueue_demo_apply.sh", arg],
        cwd=_REPO_ROOT, env=env, capture_output=True, text=True, timeout=30,
    )
    assert proc.returncode == 2
    assert "usage:" in proc.stderr
    assert proc.stdout == ""
    assert not calls.exists()
