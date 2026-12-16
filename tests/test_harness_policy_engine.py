"""Every cluster harness names the policy engine it renders with, and records the opa build."""

import importlib.util
import re
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
_spec = importlib.util.spec_from_file_location("_runner_pe", REPO / "scripts" / "run_experiments.py")
runner = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = runner
_spec.loader.exec_module(runner)

# The Kueue demo renders through this one.
CALLED = {"scripts/validate_kueue_demo.sh": "scripts/kueue_integration_smoke.sh"}


def _cli_calls(text: str) -> list[str]:
    """Each `orbital_mission_compiler.cli` invocation, joined across continuation lines."""
    joined = re.sub(r"\\\n", " ", text)
    return [line for line in joined.splitlines() if "orbital_mission_compiler.cli" in line]


def _cluster_harnesses() -> list[str]:
    scripts = {str(e.script) for e in runner.EXPERIMENTS if e.script.suffix == ".sh"}
    out = []
    for script in sorted(scripts):
        text = (REPO / script).read_text(encoding="utf-8")
        called = (REPO / CALLED[script]).read_text(encoding="utf-8") if script in CALLED else ""
        if "kube-apiserver" in text + called or "experiment_env.py" in text:
            if _cli_calls(text + "\n" + called):
                out.append(script)
    return out


@pytest.mark.parametrize("script", _cluster_harnesses())
def test_each_render_passes_the_opa_engine_explicitly(script):
    text = (REPO / script).read_text(encoding="utf-8")
    if script in CALLED:
        text += "\n" + (REPO / CALLED[script]).read_text(encoding="utf-8")
    calls = [c for c in _cli_calls(text) if not re.search(r"\.cli\s+(inspect|policy)\b", c)]
    assert calls, script
    for call in calls:
        assert "--policy-engine opa" in call, (script, call)


@pytest.mark.parametrize("script", _cluster_harnesses())
def test_each_records_the_opa_build_through_experiment_env(script):
    text = (REPO / script).read_text(encoding="utf-8")
    assert re.search(r'scripts/experiment_env\.py"( opa)?\s*($|\|)', text, re.M), script
    (exp, *_) = [e for e in runner.EXPERIMENTS if str(e.script) == script]
    assert runner.ENV_HELPER in exp.inputs, script


def test_the_list_covers_the_cluster_harnesses_that_render():
    assert set(_cluster_harnesses()) >= {
        "scripts/validate_live_cluster.sh",
        "scripts/validate_kueue_compiled_jobs.sh",
        "scripts/validate_dra_quota_cascade.sh",
        "scripts/validate_dra_drivers.sh",
        "scripts/validate_argo_dra_fallback.sh",
        "scripts/validate_server_dry_run.sh",
        "scripts/validate_dra_unified.sh",
        "scripts/validate_kueue_priority.sh",
        "scripts/validate_kueue_demo.sh",
        "scripts/validate_argo_resource_claims.sh",
    }


@pytest.mark.parametrize("script", _cluster_harnesses())
def test_each_library_policy_call_names_the_opa_engine(script):
    text = (REPO / script).read_text(encoding="utf-8")
    for call in re.findall(r"enforce_policy_or_raise\([^)]*\)", text):
        assert 'engine="opa"' in call, (script, call)


def test_the_cascade_library_path_is_covered():
    text = (REPO / "scripts/validate_dra_quota_cascade.sh").read_text(encoding="utf-8")
    assert re.findall(r"enforce_policy_or_raise\([^)]*\)", text)
