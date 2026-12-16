import importlib.util
import os
import stat
from pathlib import Path

import pytest

from orbital_mission_compiler import provenance

REPO = Path(__file__).resolve().parent.parent


def _fake_opa(directory: Path, body: str) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    exe = directory / "opa"
    exe.write_text(f"#!/bin/sh\n{body}\n")
    exe.chmod(exe.stat().st_mode | stat.S_IXUSR)
    return exe


def test_gives_the_version_and_the_resolved_binary(tmp_path, monkeypatch):
    real = _fake_opa(tmp_path / "real", 'echo "Version: 1.15.1"; echo "Build Commit: x"')
    (tmp_path / "bin").mkdir()
    (tmp_path / "bin" / "opa").symlink_to(real)
    monkeypatch.setenv("PATH", str(tmp_path / "bin"))
    assert provenance.opa_version() == f"1.15.1 ({real})"


def test_says_why_there_is_no_version(tmp_path, monkeypatch):
    monkeypatch.setenv("PATH", str(tmp_path))
    assert provenance.opa_version() == "not on PATH"
    broken = _fake_opa(tmp_path, "exit 1")
    assert provenance.opa_version() == f"unknown (opa version exited 1) ({broken})"
    _fake_opa(tmp_path, 'echo "Build Commit: x"')
    assert provenance.opa_version() == f"unknown (no Version line) ({broken})"


def test_experiment_env_keeps_the_same_answer(tmp_path, monkeypatch):
    spec = importlib.util.spec_from_file_location("env", REPO / "scripts" / "experiment_env.py")
    env = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(env)
    for body in ('echo "Version: 1.15.1"', "exit 1", 'echo "nothing"'):
        _fake_opa(tmp_path, body)
        monkeypatch.setenv("PATH", str(tmp_path))
        assert env.opa_version() == provenance.opa_version()


def test_the_scaling_transcript_names_the_opa_build(tmp_path, monkeypatch, capsys):
    _fake_opa(tmp_path, 'echo "Version: 9.9.9"')
    monkeypatch.setenv("PATH", f"{tmp_path}{os.pathsep}{os.environ['PATH']}")
    path = REPO / "scripts" / "benchmark_scaling.py"
    spec = importlib.util.spec_from_file_location("scaling", path)
    scaling = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(scaling)
    scaling.print_provenance()
    out = capsys.readouterr().out.splitlines()
    opa = [line for line in out if line.split(":")[0].strip() == "opa"]
    assert opa == [f"  {'opa':<15}: 9.9.9 ({tmp_path / 'opa'})"]


@pytest.mark.parametrize(
    "script", ["benchmark_policy_engines.py", "ablation_study.py", "mcp_agent_demo.py"],
)
def test_the_other_scripts_use_the_shared_reader(script):
    spec = importlib.util.spec_from_file_location(script[:-3], REPO / "scripts" / script)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    assert module.opa_version is provenance.opa_version
    assert '("opa", opa_version())' in (REPO / "scripts" / script).read_text(encoding="utf-8")


@pytest.mark.parametrize("reader", ["provenance", "experiment_env"])
def test_an_opa_that_cannot_run_is_reported_with_its_path(reader, tmp_path, monkeypatch):
    exe = _fake_opa(tmp_path, "true")
    exe.write_bytes(b"\x7fELF not a binary")
    monkeypatch.setenv("PATH", str(tmp_path))
    if reader == "provenance":
        got = provenance.opa_version()
    else:
        spec = importlib.util.spec_from_file_location("env", REPO / "scripts" / "experiment_env.py")
        env = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(env)
        got = env.opa_version()
    assert got.startswith("unknown (") and got.endswith(f") ({exe})"), got
