"""Tests for CLI subcommands.

Covers: compile, render-argo, render-kueue, inspect, policy.
Goal: increase cli.py coverage.
"""

import json
import os
import subprocess
import sys

import pytest


def _run_cli(*args: str) -> subprocess.CompletedProcess:
    """Run CLI as subprocess with PYTHONPATH set, inheriting real environment."""
    env = os.environ.copy()
    env["PYTHONPATH"] = os.pathsep.join(["src", "."])
    return subprocess.run(
        [sys.executable, "-m", "orbital_mission_compiler.cli", *args],
        capture_output=True,
        text=True,
        env=env,
        check=False,
    )


# ── compile ───────────────────────────────────────────────────────────


def test_cli_compile(tmp_path):
    out = tmp_path / "output.yaml"
    result = _run_cli("compile", "--input", "configs/mission_plans/sample_maritime_surveillance.yaml", "--output", str(out))
    assert result.returncode == 0
    data = json.loads(result.stdout)
    assert data["status"] == "ok"
    assert data["workflows"] >= 1
    assert out.exists()


# ── render-argo ───────────────────────────────────────────────────────


def test_cli_render_argo(tmp_path):
    result = _run_cli("render-argo", "--input", "configs/mission_plans/sample_maritime_surveillance.yaml", "--output-dir", str(tmp_path))
    assert result.returncode == 0
    data = json.loads(result.stdout)
    assert data["status"] == "ok"
    assert len(data["files"]) >= 1


# ── render-kueue ──────────────────────────────────────────────────────



@pytest.mark.parametrize("command", ["render-argo", "render-kueue"])
def test_a_file_the_render_does_not_own_is_exit_2_with_json(tmp_path, command):
    """Exit 1 means a policy denial, so an unowned file is exit 2 with a reason."""
    args = (command, "--input", "configs/mission_plans/sample_maritime_surveillance.yaml",
            "--output-dir", str(tmp_path), "--policy-engine", "baseline")
    assert _run_cli(*args).returncode == 0
    foreign = "apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: not-ours\n"
    for path in tmp_path.glob("*.yaml"):
        path.write_text(foreign, encoding="utf-8")

    result = _run_cli(*args)

    assert result.returncode == 2, result.stderr
    assert json.loads(result.stdout)["reason"] == "not-owned"
    assert "Traceback" not in result.stderr
    assert all(p.read_text(encoding="utf-8") == foreign for p in tmp_path.glob("*.yaml"))

def test_cli_render_kueue(tmp_path):
    result = _run_cli("render-kueue", "--input", "configs/mission_plans/sample_gpu_cpu_fallback.yaml", "--output-dir", str(tmp_path))
    assert result.returncode == 0
    data = json.loads(result.stdout)
    # This plan's service has three steps and a Kueue Job carries one container,
    # so the render is a projection and says so rather than reporting "ok".
    assert data["status"] == "projected"
    assert data["complete_service"] is False


# ── inspect ───────────────────────────────────────────────────────────


def test_cli_inspect():
    result = _run_cli("inspect", "--input", "configs/mission_plans/sample_maritime_surveillance.yaml")
    assert result.returncode == 0
    data = json.loads(result.stdout)
    assert isinstance(data, list)
    assert len(data) >= 1
    assert "mission_id" in data[0]


# ── policy ────────────────────────────────────────────────────────────


def test_cli_policy():
    result = _run_cli("policy", "--input", "configs/mission_plans/sample_gpu_cpu_fallback.yaml")
    # rc=0 if OPA available and plan valid, rc=2 if OPA not installed
    assert result.returncode in (0, 2)


# ── error cases ───────────────────────────────────────────────────────


def test_cli_missing_input(tmp_path):
    out = tmp_path / "out.yaml"
    result = _run_cli("compile", "--input", "nonexistent.yaml", "--output", str(out))
    assert result.returncode != 0


def test_cli_no_command():
    result = _run_cli()
    assert result.returncode != 0


@pytest.mark.parametrize(
    "flags",
    [
        ("render-kueue", "--namespace", "Bad.NS"),
        ("render-kueue", "--queue", "Bad_Queue"),
        ("render-kueue", "--priority-class", "--priority-class-prefix", "Bad_"),
        ("render-argo", "--namespace", "Bad_NS"),
        ("render-argo", "--service-account", "Bad_SA"),
        ("render-argo", "--argo-lint", "--service-account", "Bad_SA"),
    ],
    ids=["kueue-namespace", "kueue-queue", "kueue-prefix", "argo-namespace",
         "argo-service-account", "argo-lint-service-account"],
)
def test_a_bad_name_flag_is_exit_2_with_json_before_anything_is_written(tmp_path, flags):
    """Exit 1 means a policy denial, so a bad flag is exit 2 with a reason."""
    out = tmp_path / "out"
    result = _run_cli(*flags, "--input", "configs/mission_plans/sample_gpu_cpu_fallback.yaml",
                      "--output-dir", str(out), "--policy-engine", "baseline")

    assert result.returncode == 2, result.stderr
    assert json.loads(result.stderr)["reason"] == "argument_invalid"
    assert not out.exists()


def test_an_unused_priority_class_prefix_is_not_checked(tmp_path):
    """The prefix names classes only with --priority-class or --emit-priority-classes."""
    result = _run_cli("render-kueue", "--input", "configs/mission_plans/sample_gpu_cpu_fallback.yaml",
                      "--output-dir", str(tmp_path), "--policy-engine", "baseline",
                      "--priority-class-prefix", "Bad_")
    assert result.returncode == 0, result.stderr
