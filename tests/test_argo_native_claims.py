"""`render-argo --dra-fallback --argo-resource-claims`: the claim in the template's
own `resourceClaims` field (Argo v4.1.0+) instead of `podSpecPatch`."""

import copy
import json
import re
import shutil
import subprocess
import sys

import pytest
import yaml

from orbital_mission_compiler.cli import build_parser, cmd_render_argo, main
from orbital_mission_compiler.compiler import (
    _rct_name_for_intent,
    compile_plan_to_intents,
    load_mission_plan,
    render_argo_workflow,
    render_workflows_for_file,
    write_individual_workflows,
)

GPU_FALLBACK = "configs/mission_plans/sample_gpu_cpu_fallback.yaml"
FALLBACK_STEP = "step-1-detect-wildfire"


def _intent():
    return compile_plan_to_intents(load_mission_plan(GPU_FALLBACK))[0]


def _template(wf: dict, name: str = FALLBACK_STEP) -> dict:
    return next(t for t in wf["spec"]["templates"] if t["name"] == name)


def test_both_shapes_against_golden_values():
    intent = _intent()
    rct = "mission-beta-wildfire-detection-2026-04-16t09-15-00z-99e5c7fd"
    assert _rct_name_for_intent(intent, "accel") == rct

    patched = _template(render_argo_workflow(intent, dra_fallback=True))
    assert patched["podSpecPatch"] == (
        f"resourceClaims:\n- name: compute\n  resourceClaimTemplateName: {rct}\n"
    )
    assert "resourceClaims" not in patched

    native = _template(
        render_argo_workflow(intent, dra_fallback=True, native_resource_claims=True)
    )
    assert native["resourceClaims"] == [{"name": "compute", "resourceClaimTemplateName": rct}]
    assert "podSpecPatch" not in native

    for t in (patched, native):
        assert t["container"]["resources"] == {"claims": [{"name": "compute"}]}


def test_the_shapes_differ_only_in_where_the_claim_goes():
    intent = _intent()
    patched = render_argo_workflow(intent, dra_fallback=True, namespace="ns")
    native = render_argo_workflow(
        intent, dra_fallback=True, native_resource_claims=True, namespace="ns"
    )
    expected = copy.deepcopy(patched)
    step = _template(expected)
    del step["podSpecPatch"]
    step["resourceClaims"] = _template(native)["resourceClaims"]
    assert native == expected


def test_default_render_is_unchanged():
    intent = _intent()
    assert render_argo_workflow(intent, dra_fallback=True) == render_argo_workflow(
        intent, dra_fallback=True, native_resource_claims=False
    )
    # Without dra_fallback no step is wired, so the option has nothing to move.
    assert render_argo_workflow(intent) == render_argo_workflow(
        intent, native_resource_claims=True
    )


def test_bundle_template_resolves_the_native_reference(tmp_path):
    written = write_individual_workflows(
        GPU_FALLBACK, tmp_path, enforce_policy=False,
        dra_fallback=True, native_resource_claims=True,
    )
    docs = [d for d in yaml.safe_load_all(written[0].read_text()) if d]
    rct, wf = docs
    assert rct["kind"] == "ResourceClaimTemplate" and wf["kind"] == "Workflow"
    ref = _template(wf)["resourceClaims"][0]["resourceClaimTemplateName"]
    assert ref == rct["metadata"]["name"]
    assert rct["metadata"]["namespace"] == wf["metadata"]["namespace"]


def test_render_workflows_for_file_passes_the_option_through():
    objs = render_workflows_for_file(
        GPU_FALLBACK, enforce_policy=False, dra_fallback=True, native_resource_claims=True
    )
    wf = next(o for o in objs if o["kind"] == "Workflow")
    assert "resourceClaims" in _template(wf) and "podSpecPatch" not in _template(wf)


def test_cli_flag_renders_the_native_shape(tmp_path, capsys):
    args = build_parser().parse_args([
        "render-argo", "--input", GPU_FALLBACK, "--output-dir", str(tmp_path),
        "--dra-fallback", "--argo-resource-claims", "--policy-engine", "baseline",
    ])
    cmd_render_argo(args)
    files = json.loads(capsys.readouterr().out)["files"]
    wf = [d for d in yaml.safe_load_all(open(files[0], encoding="utf-8")) if d][-1]
    assert "resourceClaims" in _template(wf) and "podSpecPatch" not in _template(wf)


def test_cli_flag_without_dra_fallback_is_a_usage_error(tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(sys, "argv", [
        "orbital-mission-compiler", "render-argo", "--input", GPU_FALLBACK,
        "--output-dir", str(tmp_path / "out"), "--argo-resource-claims",
    ])
    with pytest.raises(SystemExit) as exc:
        main()
    assert exc.value.code == 2
    assert "--argo-resource-claims needs --dra-fallback" in capsys.readouterr().err
    assert not (tmp_path / "out").exists()


def _argo_minor() -> tuple[int, int] | None:
    if shutil.which("argo") is None:
        return None
    out = subprocess.run(["argo", "version", "--short"], capture_output=True, text=True).stdout
    m = re.search(r"v(\d+)\.(\d+)\.", out)
    return (int(m.group(1)), int(m.group(2))) if m else None


@pytest.mark.skipif(
    (_argo_minor() or (0, 0)) < (4, 1), reason="needs an argo CLI v4.1.0 or later on PATH"
)
def test_argo_lint_accepts_the_native_shape(tmp_path):
    wf = render_argo_workflow(_intent(), dra_fallback=True, native_resource_claims=True)
    f = tmp_path / "wf.yaml"
    f.write_text(yaml.safe_dump(wf, sort_keys=False), encoding="utf-8")
    r = subprocess.run(["argo", "lint", "--offline", str(f)], capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr
