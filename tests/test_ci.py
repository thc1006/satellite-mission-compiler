"""Tests for CI/CD configuration existence and structure.

Verifies .github/workflows/ci.yml exists and contains expected jobs,
and that documentation stays in sync with source code.
"""

from pathlib import Path
import re

import pytest
import yaml


def test_ci_workflow_exists():
    """GitHub Actions CI workflow must exist."""
    path = Path(".github/workflows/ci.yml")
    assert path.exists(), ".github/workflows/ci.yml must exist"


def test_ci_workflow_has_verify_job():
    """CI workflow must have a verify job."""
    path = Path(".github/workflows/ci.yml")
    data = yaml.safe_load(path.read_text(encoding="utf-8"))
    jobs = data.get("jobs", {})
    assert "verify" in jobs, "CI must have a 'verify' job"


def test_ci_workflow_triggers_on_pr():
    """CI must trigger on pull_request events."""
    path = Path(".github/workflows/ci.yml")
    data = yaml.safe_load(path.read_text(encoding="utf-8"))
    # PyYAML parses quoted "on" as string key
    on_config = data.get("on", {})
    assert "pull_request" in on_config, "CI must trigger on pull_request"


def test_ci_workflow_has_mypy_step():
    """CI verify job must include a step that runs mypy."""
    path = Path(".github/workflows/ci.yml")
    data = yaml.safe_load(path.read_text(encoding="utf-8"))
    steps = data.get("jobs", {}).get("verify", {}).get("steps", [])
    has_mypy_step = any(
        isinstance(step, dict)
        and isinstance(step.get("run"), str)
        and "mypy" in step["run"]
        for step in steps
    )
    assert has_mypy_step, "CI verify job must include a step that runs mypy"


def test_docs_mcp_tool_count_matches_source():
    """docs/04_architecture.md MCP tool count must match server.py @server.tool count."""
    server_path = Path("src/orbital_mission_compiler/mcp/server.py")
    actual_count = server_path.read_text(encoding="utf-8").count("@server.tool")

    doc_path = Path("docs/04_architecture.md")
    doc_text = doc_path.read_text(encoding="utf-8")
    match = re.search(r"(\d+)\s+MCP\s+tools", doc_text)
    assert match, "docs/04_architecture.md must mention MCP tool count"
    doc_count = int(match.group(1))
    assert doc_count == actual_count, (
        f"docs/04_architecture.md says {doc_count} MCP tools "
        f"but server.py has {actual_count} @server.tool decorators"
    )


def test_rego_rules_no_demo_language():
    """Rego policy rules should not contain environment-specific language."""
    rego_path = Path("configs/policies/mission_plan.rego")
    content = rego_path.read_text(encoding="utf-8")
    assert "local demo" not in content.lower(), (
        "Rego rules should not reference 'local demo' — "
        "policy messages must be environment-neutral"
    )


_CI = Path(".github/workflows/ci.yml")


def _verify_steps() -> list[dict]:
    return yaml.safe_load(_CI.read_text(encoding="utf-8"))["jobs"]["verify"]["steps"]


def _step_text(step: dict) -> str:
    """The step's action, commands and env, without shell comments."""
    run = "\n".join(re.sub(r"(^|\s)#.*", "", line) for line in step.get("run", "").splitlines())
    return f"{step.get('uses', '')}\n{run}\n{step.get('env', '')}"


# Each check the verify job must keep, by a command only that check runs.
_KEPT_CHECKS = {
    "file structure": "scripts/verify.py",
    "golden evals": "orbital_mission_compiler.eval_runner",
    "coverage gate": "--cov-fail-under=70",
    "tests on the newest Python": ".venv-3.15/bin/python -m pytest",
    "wheel ships the Rego bundle": "orbital_mission_compiler/policies/mission_plan.rego",
    "wheel resolves the bundle outside the checkout": "/tmp/wheel-venv/bin/python -m orbital_mission_compiler.cli compile",
    "OPA smoke": "bash scripts/opa_smoke.sh",
    "Argo smoke": "bash scripts/argo_smoke.sh",
    "DRA multi-document bundle is linted": 'argo lint --offline "$dra_out"',
    "lint gate refuses and leaves output alone": "simulated lint rejection",
    "deny fixture produces no artifact": "render-argo refuses the deny fixture",
    "MCP tests on both engines": "for engine in baseline opa",
    "an MCP skip is a failure": "[0-9]+ (skipped|xfailed)",
    "installed-wheel MCP smoke": 'pip install "$(echo dist/*.whl)[mcp]"',
    "lint": "python3 -m ruff check",
    "type check": "python3 -m mypy",
    "Rego unit tests": "opa test --fail-on-empty",
    "Rego check": "opa check --strict",
    "Rego format": "opa fmt --diff --fail",
    "manifest schemas": '"$TMP_DIR/kubeconform"',
    "workflow lint": '"$TMP_DIR/actionlint"',
    "workflow security lint": 'uvx "zizmor@',
}


@pytest.mark.parametrize("needle", _KEPT_CHECKS.values(), ids=_KEPT_CHECKS.keys())
def test_ci_keeps_check(needle):
    steps = [s for s in _verify_steps() if needle in _step_text(s)]
    assert steps, needle
    for step in steps:
        assert "if" not in step and "continue-on-error" not in step, step.get("name")
        for line in _step_text(step).splitlines():
            if needle in line:
                assert "|| true" not in line and "--exit-zero" not in line, line


def test_argo_smoke_fails_without_argo_lint():
    step = next(s for s in _verify_steps() if "bash scripts/argo_smoke.sh" in _step_text(s))
    assert step.get("env", {}).get("REQUIRE_ARGO_LINT") == "1"


def test_ci_installs_opa_and_argo_before_the_tests():
    """The real-CLI tests decide whether to run when they are imported."""
    steps = [_step_text(s) for s in _verify_steps()]
    first_test = next(i for i, s in enumerate(steps) if "-m pytest" in s)
    for action in ("./.github/actions/setup-opa", "./.github/actions/setup-argo"):
        assert next(i for i, s in enumerate(steps) if action in s) < first_test, action


@pytest.mark.parametrize("workflow", sorted(Path(".github/workflows").glob("*.y*ml")), ids=str)
def test_ci_token_is_read_only_and_not_persisted(workflow):
    data = yaml.safe_load(workflow.read_text(encoding="utf-8"))
    assert data["permissions"] == {"contents": "read"}
    for name, job in data["jobs"].items():
        assert "permissions" not in job, name
        assert "timeout-minutes" in job, name
        checkouts = [s for s in job["steps"] if s.get("uses", "").startswith("actions/checkout@")]
        assert checkouts and all(s["with"]["persist-credentials"] is False for s in checkouts), name


def test_every_remote_action_is_pinned_to_a_commit():
    files = [*Path(".github/workflows").glob("*.y*ml"), *Path(".github/actions").glob("*/action.y*ml")]
    for path in files:
        for ref in re.findall(r"^\s*(?:-\s+)?uses:\s*(\S+)", path.read_text(encoding="utf-8"), re.M):
            if ref.startswith("./"):
                continue
            assert re.fullmatch(r"[\w.-]+/[\w./-]+@[0-9a-f]{40}", ref), f"{path}: {ref}"
